package main

import (
	"encoding/json"
	"net/http"
	"strconv"
	"strings"
)

// 消息表情回应：长按一条消息点个小表情，贴在气泡角上。
// 同一个人对同一个表情再点一次就是取消。数据直接存在消息行的 reactions 列里，
// 形如 {"❤️":[1,2],"😂":[3]}，值是一串用户编号。两个人用，这样最省事。

func (s *Store) SetReactions(msgID int64, raw string) error {
	_, err := s.db.Exec(`UPDATE messages SET reactions=? WHERE id=?`, raw, msgID)
	return err
}

func decodeReactions(raw string) map[string][]int64 {
	out := map[string][]int64{}
	if strings.TrimSpace(raw) == "" {
		return out
	}
	if err := json.Unmarshal([]byte(raw), &out); err != nil {
		return map[string][]int64{}
	}
	return out
}

func encodeReactions(m map[string][]int64) string {
	// 全空了就存空串，别在库里留一堆 {}
	for k, v := range m {
		if len(v) == 0 {
			delete(m, k)
		}
	}
	if len(m) == 0 {
		return ""
	}
	b, err := json.Marshal(m)
	if err != nil {
		return ""
	}
	return string(b)
}

func (s *Server) handleReact(w http.ResponseWriter, r *http.Request, me int64) {
	id, _ := strconv.ParseInt(r.PathValue("id"), 10, 64)
	var req struct {
		Emoji string `json:"emoji"`
	}
	if id == 0 || decode(r, &req) != nil {
		fail(w, 400, "参数不对")
		return
	}
	emoji := strings.TrimSpace(req.Emoji)
	if emoji == "" {
		fail(w, 400, "没选表情")
		return
	}
	// 只收一两个字符的表情，防止有人往里塞长字符串
	if len([]rune(emoji)) > 8 {
		fail(w, 400, "表情不对")
		return
	}
	m, err := s.store.GetMessageByID(id)
	if err != nil || m.Deleted {
		fail(w, 404, "消息不存在")
		return
	}
	if !s.store.IsMember(m.ChatID, me) {
		fail(w, 403, "无权操作这条消息")
		return
	}

	cur := decodeReactions(m.Reactions)
	list := cur[emoji]
	hit := -1
	for i, uid := range list {
		if uid == me {
			hit = i
			break
		}
	}
	if hit >= 0 {
		cur[emoji] = append(list[:hit], list[hit+1:]...)
	} else {
		cur[emoji] = append(list, me)
	}
	raw := encodeReactions(cur)
	if err := s.store.SetReactions(id, raw); err != nil {
		fail(w, 500, "保存失败")
		return
	}
	s.hub.BroadcastChat(m.ChatID, Event{Type: "message.react", Data: map[string]interface{}{
		"id":        id,
		"chat_id":   m.ChatID,
		"reactions": raw,
	}}, 0)
	ok(w, map[string]interface{}{"id": id, "reactions": raw})
}