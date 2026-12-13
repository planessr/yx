package main

import (
	"errors"
	"net/http"
	"strings"
)

// 置顶：只影响自己这一侧的排序，别人的列表不动
func (s *Store) pinMigrate() error {
	if _, err := s.db.Exec(`ALTER TABLE chat_members ADD COLUMN pinned_at INTEGER NOT NULL DEFAULT 0`); err != nil &&
		!isDuplicateColumn(err) {
		return err
	}
	return nil
}

func isDuplicateColumn(err error) bool {
	return err != nil && strings.Contains(err.Error(), "duplicate column")
}

func (s *Store) SetChatPinned(chatID, userID int64, pinned bool) error {
	if !s.IsMember(chatID, userID) {
		return errors.New("无权访问该会话")
	}
	ts := int64(0)
	if pinned {
		ts = nowMS()
	}
	_, err := s.db.Exec(`UPDATE chat_members SET pinned_at=? WHERE chat_id=? AND user_id=?`, ts, chatID, userID)
	return err
}

func (s *Server) handlePinChat(w http.ResponseWriter, r *http.Request, me int64) {
	chatID := chatIDFromPath(r)
	if chatID == 0 || !s.store.IsMember(chatID, me) {
		fail(w, 403, "无权访问该会话")
		return
	}
	var req struct {
		Pinned *bool `json:"pinned"`
	}
	if err := decodeJSON(r, &req); err != nil || req.Pinned == nil {
		fail(w, 400, "参数不对")
		return
	}
	if err := s.store.SetChatPinned(chatID, me, *req.Pinned); err != nil {
		fail(w, 500, "置顶失败")
		return
	}
	ok(w, map[string]interface{}{"pinned": *req.Pinned})
}