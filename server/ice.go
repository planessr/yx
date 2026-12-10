package main

import (
	"net/http"
	"os"
	"strings"
)

// 给客户端下发连麦配置。
// 默认只给公共 STUN，跨运营商打不通时在服务端配上自建 TURN 即可，客户端不用改。
func (s *Server) handleICE(w http.ResponseWriter, r *http.Request) {
	servers := []map[string]interface{}{
		{"urls": []string{"stun:stun.l.google.com:19302", "stun:stun1.l.google.com:19302"}},
	}

	raw := strings.TrimSpace(os.Getenv("TURN_URL"))
	if raw != "" {
		var urls []string
		for _, u := range strings.Split(raw, ",") {
			if u = strings.TrimSpace(u); u != "" {
				urls = append(urls, u)
			}
		}
		if len(urls) > 0 {
			turn := map[string]interface{}{"urls": urls}
			if user := os.Getenv("TURN_USER"); user != "" {
				turn["username"] = user
				turn["credential"] = os.Getenv("TURN_PASS")
			}
			servers = append(servers, turn)
		}
	}

	ok(w, map[string]interface{}{"ice_servers": servers})
}
