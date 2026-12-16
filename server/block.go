package main

import (
	"net/http"
	"strconv"
	"strings"
)

// ---------- 拉黑 ----------

// 任一方拉黑，两边都不能再发消息、打电话
func (s *Store) IsBlocked(a, b int64) bool {
	var n int
	_ = s.db.QueryRow(`SELECT COUNT(1) FROM blocks
		WHERE (blocker_id=? AND blocked_id=?) OR (blocker_id=? AND blocked_id=?)`,
		a, b, b, a).Scan(&n)
	return n > 0
}

// 我有没有拉黑对方（只有这种情况出现在"我的"界面上才提示已拉黑）
func (s *Store) HasBlocked(me, peer int64) bool {
	var n int
	_ = s.db.QueryRow(`SELECT COUNT(1) FROM blocks WHERE blocker_id=? AND blocked_id=?`, me, peer).Scan(&n)
	return n > 0
}

func (s *Store) Block(blocker, blocked int64) error {
	_, err := s.db.Exec(`INSERT OR REPLACE INTO blocks(blocker_id,blocked_id,created_at) VALUES(?,?,?)`,
		blocker, blocked, nowMS())
	return err
}

func (s *Store) Unblock(blocker, blocked int64) error {
	_, err := s.db.Exec(`DELETE FROM blocks WHERE blocker_id=? AND blocked_id=?`, blocker, blocked)
	return err
}

// 清空我这边的聊天记录：只动自己的视图，对方那边照旧
func (s *Store) ClearChat(chatID, userID int64) error {
	_, err := s.db.Exec(`UPDATE chat_members SET cleared_at=? WHERE chat_id=? AND user_id=?`,
		nowMS(), chatID, userID)
	return err
}

// 删除整条对话：消息清空 + 双方会话列表里都消失
func (s *Store) ClearChatForAll(chatID int64) error {
	ts := nowMS()
	_, err := s.db.Exec(`UPDATE chat_members SET cleared_at=?, hidden_at=? WHERE chat_id=?`, ts, ts, chatID)
	return err
}

// 有人再发消息时，把会话重新拉回双方的列表
func (s *Store) UnhideChat(chatID int64) error {
	_, err := s.db.Exec(`UPDATE chat_members SET hidden_at=0 WHERE chat_id=?`, chatID)
	return err
}

func (s *Store) ClearedAt(chatID, userID int64) int64 {
	var ts int64
	_ = s.db.QueryRow(`SELECT COALESCE(cleared_at,0) FROM chat_members WHERE chat_id=? AND user_id=?`,
		chatID, userID).Scan(&ts)
	return ts
}

// 老库补列，已经有就跳过
func (s *Store) blockMigrate() error {
	if _, err := s.db.Exec(`CREATE TABLE IF NOT EXISTS blocks (
		blocker_id INTEGER NOT NULL,
		blocked_id INTEGER NOT NULL,
		created_at INTEGER NOT NULL,
		PRIMARY KEY (blocker_id, blocked_id))`); err != nil {
		return err
	}
	if _, err := s.db.Exec(`ALTER TABLE chat_members ADD COLUMN cleared_at INTEGER NOT NULL DEFAULT 0`); err != nil &&
		!strings.Contains(err.Error(), "duplicate column") {
		return err
	}
	if _, err := s.db.Exec(`ALTER TABLE chat_members ADD COLUMN hidden_at INTEGER NOT NULL DEFAULT 0`); err != nil &&
		!strings.Contains(err.Error(), "duplicate column") {
		return err
	}
	return nil
}

// ---------- 接口 ----------

// 拉黑某人：同时把好友关系断掉，免得他还能继续发消息
func (s *Server) handleBlockUser(w http.ResponseWriter, r *http.Request, me int64) {
	var req struct {
		UserID int64 `json:"user_id"`
	}
	if err := decodeJSON(r, &req); err != nil || req.UserID <= 0 || req.UserID == me {
		fail(w, 400, "参数不对")
		return
	}
	if err := s.store.Block(me, req.UserID); err != nil {
		fail(w, 500, "拉黑失败")
		return
	}
	_ = s.store.RemoveFriend(me, req.UserID)
	s.notifyFriendChange(me, req.UserID)
	ok(w, map[string]interface{}{"ok": true, "blocked": true})
}

func (s *Server) handleUnblockUser(w http.ResponseWriter, r *http.Request, me int64) {
	var req struct {
		UserID int64 `json:"user_id"`
	}
	if err := decodeJSON(r, &req); err != nil || req.UserID <= 0 {
		fail(w, 400, "参数不对")
		return
	}
	if err := s.store.Unblock(me, req.UserID); err != nil {
		fail(w, 500, "取消拉黑失败")
		return
	}
	// 拉黑时好友关系被断掉了，解除拉黑就还回去，否则解完还是发不出消息
	_ = s.store.AddFriendPair(me, req.UserID)
	if chatID, ok2 := s.store.FindDirectChat(me, req.UserID); ok2 {
		_ = s.store.UnhideChat(chatID)
		s.hub.BroadcastChat(chatID, Event{Type: "chat_back", Data: map[string]interface{}{
			"chat_id": chatID,
		}}, 0)
	}
	s.notifyFriendChange(me, req.UserID)
	ok(w, map[string]interface{}{"ok": true, "blocked": false})
}

// 删除聊天记录：默认只清我这边，both=true 时连对方的也一起清
func (s *Server) handleClearChat(w http.ResponseWriter, r *http.Request, me int64) {
	chatID := chatIDFromPath(r)
	if chatID == 0 || !s.store.IsMember(chatID, me) {
		fail(w, 403, "无权访问该会话")
		return
	}
	// 「萤讯团队」删不了别人的：只把自己这边的入口收起来，历史一条不动
	if s.store.IsBroadcastChat(chatID) {
		if err := s.store.HideChat(chatID, me); err != nil {
			fail(w, 500, "删除失败")
			return
		}
		ok(w, map[string]interface{}{"hidden": true})
		return
	}
	var req struct {
		Both bool `json:"both"`
	}
	_ = decodeJSON(r, &req)
	if req.Both {
		// 真的删：先通知双方把界面清掉，再把消息、附件、对象存储里的对象一起删
		s.hub.BroadcastChat(chatID, Event{Type: "chat_deleted", Data: map[string]interface{}{
			"chat_id": chatID,
		}}, 0)
		msgs, files, _ := s.purgeChat(chatID)
		ok(w, map[string]interface{}{
			"ok":       true,
			"both":     true,
			"deleted":  true,
			"messages": msgs,
			"files":    files,
		})
		return
	} else {
		if err := s.store.ClearChat(chatID, me); err != nil {
			fail(w, 500, "清空失败")
			return
		}
	}
	ok(w, map[string]interface{}{
		"ok":         true,
		"both":       req.Both,
		"cleared_at": s.store.ClearedAt(chatID, me),
	})
}

// 私聊会话里对方是谁；群聊返回 false
func (s *Store) DirectPeer(chatID, me int64) (int64, bool) {
	var typ string
	if err := s.db.QueryRow(`SELECT type FROM chats WHERE id=?`, chatID).Scan(&typ); err != nil || typ != "direct" {
		return 0, false
	}
	var peer int64
	if err := s.db.QueryRow(`SELECT user_id FROM chat_members WHERE chat_id=? AND user_id<>? LIMIT 1`,
		chatID, me).Scan(&peer); err != nil {
		return 0, false
	}
	return peer, true
}

// 关系状态：界面上的按钮要按这个决定显示「拉黑」还是「解除拉黑」
func (s *Server) handleFriendRelation(w http.ResponseWriter, r *http.Request, me int64) {
	peer, _ := strconv.ParseInt(r.URL.Query().Get("user_id"), 10, 64)
	if peer <= 0 || peer == me {
		fail(w, 400, "参数不对")
		return
	}
	ok(w, map[string]interface{}{
		"friend":        s.store.IsFriend(me, peer),
		"blocked_by_me": s.store.HasBlocked(me, peer),
		"blocked_me":    s.store.HasBlocked(peer, me),
		"remark":        s.store.FriendRemark(me, peer),
	})
}
