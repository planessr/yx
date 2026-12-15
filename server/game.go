package main

import (
	"net/http"
)

// 小游戏（跳一跳）的对局消息中转。
// 游戏本身完全在客户端跑，服务端只做一件事：把这一方的一个心跳转发给对方。
// 转发内容不落库、不进聊天记录，掉线就没了——这类数据不值得存。

func (s *Server) handleGameRelay(w http.ResponseWriter, r *http.Request) {
	chatID := chatIDFromPath(r)
	me := uid(r)
	if chatID == 0 || !s.store.IsMember(chatID, me) {
		fail(w, 403, "无权访问该会话")
		return
	}
	var req struct {
		Kind    string                 `json:"kind"`
		Payload map[string]interface{} `json:"payload"`
	}
	if err := decode(r, &req); err != nil {
		fail(w, 400, "参数不对")
		return
	}
	if req.Kind == "" {
		fail(w, 400, "缺少类型")
		return
	}
	s.hub.BroadcastChat(chatID, Event{Type: "game", Data: map[string]interface{}{
		"chat_id": chatID,
		"from":    me,
		"kind":    req.Kind,
		"payload": req.Payload,
	}}, me)
	ok(w, map[string]interface{}{"sent": true})
}
