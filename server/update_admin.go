package main

import (
	"encoding/json"
	"net/http"
	"strings"
	"time"
)

func timeZero() time.Time { return time.Time{} }

// 后台「更新加速源」：管理员可以自己加 GitHub 代理，客户端优先用这些
type updateForm struct {
	Mirrors string `json:"mirrors"`
}

func (s *Server) handleAdminGetUpdate(w http.ResponseWriter, r *http.Request) {
	ok(w, map[string]interface{}{
		"mirrors": s.store.GetSetting("update_mirrors"),
		"builtin": ghMirrors,
	})
}

func (s *Server) handleAdminSetUpdate(w http.ResponseWriter, r *http.Request) {
	var f updateForm
	if err := json.NewDecoder(r.Body).Decode(&f); err != nil {
		fail(w, 400, "参数不对")
		return
	}

	var kept []string
	for _, line := range strings.Split(strings.ReplaceAll(f.Mirrors, ",", "\n"), "\n") {
		v := strings.TrimSpace(line)
		if v == "" {
			continue
		}
		if !strings.HasPrefix(v, "http://") && !strings.HasPrefix(v, "https://") {
			fail(w, 400, "必须以 http:// 或 https:// 开头："+v)
			return
		}
		kept = append(kept, v)
	}

	if err := s.store.SetSetting("update_mirrors", strings.Join(kept, "\n")); err != nil {
		fail(w, 500, "保存失败")
		return
	}
	// 清单缓存立刻作废，下一次检查就用新源
	manifestMu.Lock()
	manifestCache = nil
	manifestFetched = timeZero()
	manifestMu.Unlock()

	ok(w, map[string]interface{}{"count": len(kept)})
}
