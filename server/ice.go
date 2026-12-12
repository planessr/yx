package main

import (
	"log"
	"net/http"
	"os"
	"strings"
)

// 给客户端下发连麦配置。
// 配了自建中转服就用它，同时兼做探测服务器；没配就退回到国内的公共地址。
func (s *Server) handleICE(w http.ResponseWriter, r *http.Request) {
	var servers []map[string]interface{}

	raw := strings.TrimSpace(os.Getenv("TURN_URL"))
	if raw != "" {
		var urls []string
		var hosts []string
		for _, u := range strings.Split(raw, ",") {
			u = strings.TrimSpace(u)
			if u == "" {
				continue
			}
			urls = append(urls, u)
			// turn:1.2.3.4:3478?transport=udp -> stun:1.2.3.4:3478
			h := strings.TrimPrefix(u, "turn:")
			h = strings.TrimPrefix(h, "turns:")
			if i := strings.IndexAny(h, "?"); i >= 0 {
				h = h[:i]
			}
			if h != "" {
				hosts = append(hosts, "stun:"+h)
			}
		}

		if len(hosts) > 0 {
			servers = append(servers, map[string]interface{}{"urls": hosts})
		}
		if len(urls) > 0 {
			turn := map[string]interface{}{"urls": urls}
			if user := os.Getenv("TURN_USER"); user != "" {
				turn["username"] = user
				turn["credential"] = os.Getenv("TURN_PASS")
			}
			servers = append(servers, turn)
		}
	} else {
		// 国内能访问到的探测地址，境外的一律不放，避免拖慢协商
		servers = append(servers, map[string]interface{}{
			"urls": []string{
				"stun:stun.miwifi.com:3478",
				"stun:stun.chat.bilibili.com:3478",
				"stun:stun.hitv.com:3478",
			},
		})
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
