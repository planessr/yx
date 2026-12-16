package main

import (
	"net/http"
	"strconv"
	"strings"
)

// 聊天记录：关键词搜索 + 附件清单（图片 / 视频 / 文件）。
// 消息正文在库里是密文，所以搜索只能在服务端扫出来再解密比对，
// 好处是不用额外建索引，私聊体量下（几万条）够快。

// GET /api/v1/chats/{id}/search?q=关键词&limit=50
func (s *Server) handleSearchMessages(w http.ResponseWriter, r *http.Request) {
	chatID := chatIDFromPath(r)
	me := uid(r)
	if chatID == 0 || !s.store.IsMember(chatID, me) {
		fail(w, 403, "无权访问该会话")
		return
	}
	q := strings.TrimSpace(r.URL.Query().Get("q"))
	limit := 50
	if v := r.URL.Query().Get("limit"); v != "" {
		if n, err := strconv.Atoi(v); err == nil && n > 0 && n <= 200 {
			limit = n
		}
	}
	hits := []*Message{}
	if q == "" {
		ok(w, map[string]interface{}{"messages": hits, "has_more": false, "query": q})
		return
	}
	needle := strings.ToLower(q)
	since := s.store.ClearedAt(chatID, me)

	// 一批一批往回扫，凑够 limit 条就停
	beforeID := int64(0)
	for len(hits) < limit {
		page, err := s.store.ListMessages(chatID, beforeID, 200, since)
		if err != nil {
			fail(w, 500, "搜索失败")
			return
		}
		if len(page) == 0 {
			break
		}
		for i := len(page) - 1; i >= 0 && len(hits) < limit; i-- {
			m := page[i]
			if messageMatches(m, needle) {
				hits = append(hits, m)
			}
		}
		beforeID = page[0].ID
		if len(page) < 200 {
			break
		}
	}

	ok(w, map[string]interface{}{
		"messages": hits,
		"has_more": len(hits) >= limit,
		"query":    q,
	})
}

// 正文命中，或者文件名命中（文件消息的正文常常是空的）
func messageMatches(m *Message, needle string) bool {
	if m == nil {
		return false
	}
	if m.Type == "text" && strings.Contains(strings.ToLower(m.Text), needle) {
		return true
	}
	if m.Media != nil && m.Media.Name != "" &&
		strings.Contains(strings.ToLower(m.Media.Name), needle) {
		return true
	}
	return false
}

// GET /api/v1/chats/{id}/media?kind=image|video|file&before_id=0&limit=60
func (s *Server) handleChatMedia(w http.ResponseWriter, r *http.Request) {
	chatID := chatIDFromPath(r)
	me := uid(r)
	if chatID == 0 || !s.store.IsMember(chatID, me) {
		fail(w, 403, "无权访问该会话")
		return
	}
	kind := r.URL.Query().Get("kind")
	typ := "image"
	switch kind {
	case "video":
		typ = "video"
	case "file":
		typ = "file"
	case "image", "":
		typ = "image"
	default:
		fail(w, 400, "kind 只能是 image / video / file")
		return
	}
	limit := 60
	if v := r.URL.Query().Get("limit"); v != "" {
		if n, err := strconv.Atoi(v); err == nil && n > 0 && n <= 200 {
			limit = n
		}
	}
	beforeID, _ := strconv.ParseInt(r.URL.Query().Get("before_id"), 10, 64)
	since := s.store.ClearedAt(chatID, me)

	list, err := s.store.ListChatMedia(chatID, typ, beforeID, limit+1, since)
	if err != nil {
		fail(w, 500, "读取附件失败")
		return
	}
	hasMore := false
	if len(list) > limit {
		hasMore = true
		list = list[:limit]
	}
	if list == nil {
		list = []*Message{}
	}
	ok(w, map[string]interface{}{
		"messages": list,
		"has_more": hasMore,
		"kind":     typ,
	})
}
