package main

import (
	"context"
	"log"
	"net/http"
	"os/exec"
	"strings"
	"time"
)

// 通话中转（TURN）总开关：默认开，后台可以手动关。
// 具体连哪个中转服由 turnconf.go 解析，不再依赖环境变量里那三行。
func (s *Store) TurnEnabled() bool {
	return s.SettingGet("turn_enabled", "1") != "0"
}

func (s *Store) SetTurnEnabled(on bool) error {
	v := "0"
	if on {
		v = "1"
	}
	return s.SettingSet("turn_enabled", v)
}

// 后台查看中转状态
func (s *Server) handleAdminGetTurn(w http.ResponseWriter, r *http.Request) {
	ok(w, s.turnState())
}

// 后台改中转：
//   {"enabled": true/false}      开关
//   {"url": "...", "secret": ""} 手动填地址（填了就优先用这个，存数据库，升级不丢）
//   {"refresh": true}            重新读一遍本机 coturn 配置，顺便看它活没活
func (s *Server) handleAdminSetTurn(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Enabled *bool   `json:"enabled"`
		URL     *string `json:"url"`
		User    *string `json:"user"`
		Pass    *string `json:"pass"`
		Secret  *string `json:"secret"`
	}
	if err := decode(r, &req); err != nil {
		fail(w, 400, "参数不对")
		return
	}
	if req.URL != nil {
		v := strings.TrimSpace(*req.URL)
		if v != "" {
			if host, _ := splitTurnURL(strings.Split(v, ",")[0]); host == "" {
				fail(w, 400, "中转地址看不出主机名，格式像 turn:1.2.3.4:3478")
				return
			}
		}
		if err := s.store.SettingSet("turn_url", v); err != nil {
			fail(w, 500, "保存失败")
			return
		}
	}
	if req.User != nil {
		_ = s.store.SettingSet("turn_user", strings.TrimSpace(*req.User))
	}
	if req.Pass != nil {
		_ = s.store.SettingSet("turn_pass", strings.TrimSpace(*req.Pass))
	}
	if req.Secret != nil {
		_ = s.store.SettingSet("turn_secret", strings.TrimSpace(*req.Secret))
	}
	// 填了地址就当用户想用：顺手把开关打开（除非这次请求明确要求关闭）
	if req.URL != nil && strings.TrimSpace(*req.URL) != "" && req.Enabled == nil {
		_ = s.store.SetTurnEnabled(true)
	}
	if req.Enabled != nil {
		if *req.Enabled {
			c := s.loadTurn()
			if c == nil {
				fail(w, 400, "这台机器上读不到中转配置，点「检查并修复」看具体卡在哪")
				return
			}
			// 开关打开时顺手确认中转服活着：没活着就拉一次，别让用户以为开了
			if !c.listening() {
				if _, ok2 := restartCoturn(); ok2 {
					time.Sleep(1500 * time.Millisecond)
				}
			}
		}
		if err := s.store.SetTurnEnabled(*req.Enabled); err != nil {
			fail(w, 500, "保存失败")
			return
		}
	}
	ok(w, s.turnState())
}

// 给客户端下发连麦配置。
// 配了自建中转服就用它，同时兼做探测服务器；没配就退回到国内的公共地址。
func (s *Server) handleICE(w http.ResponseWriter, r *http.Request, userID int64) {
	var servers []map[string]interface{}

	c := s.loadTurn()
	if c == nil {
		// 国内能访问到的探测地址，境外的一律不放，避免拖慢协商
		servers = append(servers, map[string]interface{}{
			"urls": []string{
				"stun:stun.miwifi.com:3478",
				"stun:stun.chat.bilibili.com:3478",
				"stun:stun.hitv.com:3478",
			},
		})
		ok(w, map[string]interface{}{"ice_servers": servers})
		return
	}

	servers = append(servers, map[string]interface{}{"urls": []string{c.stunURL()}})

	// 后台把中转关了：只留 stun 帮客户端打洞，不给 turn 地址，电话就只能直连
	if s.store.TurnEnabled() {
		turn := map[string]interface{}{"urls": c.urls()}
		if user, cred := c.credential(userID); user != "" {
			turn["username"] = user
			turn["credential"] = cred
		}
		servers = append(servers, turn)
	}
	ok(w, map[string]interface{}{"ice_servers": servers})
}

// 通话进度上报：客户端把每一步都发过来，接不通时看服务端日志就能知道卡在哪
func (s *Server) handleCallDiag(w http.ResponseWriter, r *http.Request, userID int64) {
	var req struct {
		CallID string `json:"call_id"`
		Step   string `json:"step"`
		Detail string `json:"detail"`
	}
	if err := decode(r, &req); err != nil {
		fail(w, 400, "请求格式错误")
		return
	}
	name := ""
	if u, err := s.store.GetUserByID(userID); err == nil && u != nil {
		name = u.Nickname
	}
	log.Printf("[通话诊断] %s(%d) 通话=%s 步骤=%s %s", name, userID, req.CallID, req.Step, req.Detail)
	ok(w, map[string]interface{}{"ok": true})
}

// 跑一条命令，最多等 25 秒
func runCmd(name string, args ...string) (string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 25*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, name, args...).CombinedOutput()
	return string(out), err
}

// 把 coturn 拉起来：本身是普通用户时走安装脚本配好的 sudo 白名单
func restartCoturn() (string, bool) {
	for _, args := range [][]string{
		{"systemctl", "restart", "coturn"},
		{"sudo", "-n", "systemctl", "restart", "coturn"},
	} {
		out, err := runCmd(args[0], args[1:]...)
		if err == nil {
			return strings.TrimSpace(out), true
		}
		if strings.Contains(out, "not found") || strings.Contains(out, "No such file") {
			continue
		}
	}
	return "", false
}

// 后台「检查并修复」：读配置、看服务、该拉起来就拉起来，把每一步都说清楚
func (s *Server) handleAdminRepairTurn(w http.ResponseWriter, r *http.Request) {
	steps := []string{}
	c := s.loadTurn()
	if c == nil {
		steps = append(steps, "没读到中转配置，先试着把 coturn 拉起来看看")
		if _, ok2 := restartCoturn(); ok2 {
			steps = append(steps, "已重启 coturn")
		} else {
			steps = append(steps, "重启 coturn 失败（多半是没装，或者服务账号没有权限）")
		}
		c = s.loadTurn()
	}
	if c == nil {
		steps = append(steps, "仍然读不到配置：这台机器上没有可用的 coturn 配置，需要跑一次 turn.sh")
		ok(w, map[string]interface{}{"fixed": false, "steps": steps, "state": s.turnState()})
		return
	}
	steps = append(steps, "配置来自 "+c.Source+"，地址 "+strings.Join(c.urls(), "、"))
	if c.Secret == "" && c.User != "" {
		steps = append(steps, "用的是固定账号 "+c.User+"（老式配置，能用）")
	}
	if !c.listening() {
		steps = append(steps, "端口没通，重启 coturn")
		if _, ok2 := restartCoturn(); ok2 {
			steps = append(steps, "已重启 coturn")
		} else {
			steps = append(steps, "重启 coturn 失败，需要手动 systemctl restart coturn")
		}
		time.Sleep(1500 * time.Millisecond)
	}
	fixed := c.listening()
	if fixed {
		steps = append(steps, "端口已通，中转可用")
		if !s.store.TurnEnabled() {
			_ = s.store.SetTurnEnabled(true)
			steps = append(steps, "顺手把中转开关打开了")
		}
	} else {
		steps = append(steps, "端口仍然不通：检查云厂商安全组是否放行 TCP/UDP 3478、UDP 49152-65535")
	}
	ok(w, map[string]interface{}{"fixed": fixed, "steps": steps, "state": s.turnState()})
}

// 后台守护：开着中转、配置在、端口不通，就自己拉一次（5 分钟内只试一次）
func (s *Server) watchTurn() {
	last := time.Time{}
	for {
		time.Sleep(90 * time.Second)
		if !s.store.TurnEnabled() {
			continue
		}
		c := s.loadTurn()
		if c == nil || c.listening() || time.Since(last) < 5*time.Minute {
			continue
		}
		last = time.Now()
		if _, ok2 := restartCoturn(); ok2 {
			time.Sleep(2 * time.Second)
			if c.listening() {
				log.Printf("[中转] coturn 不在线，已自动拉起，端口 %d 通了", c.Port)
			} else {
				log.Printf("[中转] 尝试拉起 coturn 后端口 %d 仍不通", c.Port)
			}
		}
	}
}
