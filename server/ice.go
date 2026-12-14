package main

import (
	"log"
	"net/http"
	"strings"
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
		if *req.Enabled && s.loadTurn() == nil {
			fail(w, 400, "这台机器还没配中转服，先在服务器上跑一次 turn.sh")
			return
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
