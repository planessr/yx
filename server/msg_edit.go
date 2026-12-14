package main

import (
	"log"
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

// 换掉自己媒体消息里的附件：图片换图片、视频换视频、文件换文件
func (s *Server) handleReplaceMedia(w http.ResponseWriter, r *http.Request, me int64) {
	id, _ := strconv.ParseInt(r.PathValue("id"), 10, 64)
	var req struct {
		MediaID  int64  `json:"media_id"`
		Duration int    `json:"duration"`
		Width    int    `json:"width"`
		Height   int    `json:"height"`
		Name     string `json:"name"`
	}
	if id == 0 || decode(r, &req) != nil || req.MediaID <= 0 {
		fail(w, 400, "参数不对")
		return
	}
	m, err := s.store.GetMessageByID(id)
	if err != nil {
		fail(w, 404, "消息不存在")
		return
	}
	if m.SenderID != me {
		fail(w, 403, "只能换自己的消息")
		return
	}
	if m.Type != "image" && m.Type != "video" && m.Type != "file" {
		fail(w, 400, "这条消息没有附件可换")
		return
	}
	f, err := s.store.GetMediaFile(req.MediaID)
	if err != nil || f.DeletedAt != 0 {
		fail(w, 400, "附件不存在或已失效")
		return
	}
	if f.UploaderID != me {
		fail(w, 403, "附件不属于你")
		return
	}
	if f.Size > s.store.UploadLimitBytes(normKind(f.Kind)) {
		fail(w, 413, "附件过大")
		return
	}

	old := m.Media
	if err := s.store.ReplaceMessageMedia(id, req.MediaID, f.Size, req.Duration, req.Width, req.Height,
		m.Type == "image"); err != nil {
		fail(w, 500, "保存失败")
		return
	}
	if err := s.store.BindMediaFile(req.MediaID, m.ChatID, id, me); err != nil {
		log.Printf("[附件] 换附件绑定失败 #%d：%v", req.MediaID, err)
	}
	// 旧文件顺手清掉，别占地方
	if old != nil && old.ID > 0 && old.ID != req.MediaID {
		if of, e := s.store.GetMediaFile(old.ID); e == nil {
			s.removeMediaFile(of)
		}
	}

	media := map[string]interface{}{
		"id":       req.MediaID,
		"size":     f.Size,
		"duration": req.Duration,
		"width":    req.Width,
		"height":   req.Height,
		"name":     req.Name,
		"original": m.Type == "image",
	}
	ts := nowMS()
	s.hub.BroadcastChat(m.ChatID, Event{Type: "message.replace", Data: map[string]interface{}{
		"id":        id,
		"chat_id":   m.ChatID,
		"type":      m.Type,
		"media":     media,
		"edited_at": ts,
	}}, 0)
	ok(w, map[string]interface{}{"id": id, "media": media, "edited_at": ts})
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
