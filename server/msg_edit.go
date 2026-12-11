package main

import (
	"net/http"
	"strconv"
	"strings"
)

// 改自己的文字消息
func (s *Server) handleEditMessage(w http.ResponseWriter, r *http.Request, me int64) {
	id, _ := strconv.ParseInt(r.PathValue("id"), 10, 64)
	var req struct {
		Text string `json:"text"`
	}
	if id == 0 || decode(r, &req) != nil {
		fail(w, 400, "参数不对")
		return
	}
	text := strings.TrimSpace(req.Text)
	if text == "" {
		fail(w, 400, "内容不能为空")
		return
	}
	if len([]rune(text)) > 5000 {
		fail(w, 400, "消息过长")
		return
	}
	m, err := s.store.GetMessageByID(id)
	if err != nil {
		fail(w, 404, "消息不存在")
		return
	}
	if m.SenderID != me {
		fail(w, 403, "只能改自己的消息")
		return
	}
	if m.Type != "text" {
		fail(w, 400, "只有文字消息能改")
		return
	}
	if err := s.store.EditMessage(id, text); err != nil {
		fail(w, 500, "保存失败")
		return
	}
	s.hub.BroadcastChat(m.ChatID, Event{Type: "message.edit", Data: map[string]interface{}{
		"id":        id,
		"chat_id":   m.ChatID,
		"text":      text,
		"edited_at": nowMS(),
	}}, 0)
	ok(w, map[string]interface{}{"id": id, "text": text, "edited_at": nowMS()})
}

// 删消息，双方一起消失
func (s *Server) handleDeleteMessage(w http.ResponseWriter, r *http.Request, me int64) {
	id, _ := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if id == 0 {
		fail(w, 400, "参数不对")
		return
	}
	m, err := s.store.GetMessageByID(id)
	if err != nil {
		fail(w, 404, "消息不存在")
		return
	}
	if m.SenderID != me {
		fail(w, 403, "只能删自己的消息")
		return
	}
	if err := s.store.DeleteMessage(id); err != nil {
		fail(w, 500, "删除失败")
		return
	}
	// 附件顺手清掉
	if m.Media != nil && m.Media.ID > 0 {
		if f, err := s.store.GetMediaFile(m.Media.ID); err == nil {
			s.removeMediaFile(f)
		}
	}
	s.hub.BroadcastChat(m.ChatID, Event{Type: "message.delete", Data: map[string]interface{}{
		"id":      id,
		"chat_id": m.ChatID,
	}}, 0)
	ok(w, map[string]interface{}{"id": id})
}
