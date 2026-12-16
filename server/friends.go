package main

import (
	"database/sql"
	"encoding/json"
	"errors"
	"net/http"
	"strings"
	"time"
)

// 好友关系：必须对方同意才算成为好友，不是好友互相发不了消息。

func (s *Store) friendMigrate() error {
	stmts := []string{
		`CREATE TABLE IF NOT EXISTS friends(
			user_id INTEGER NOT NULL,
			friend_id INTEGER NOT NULL,
			created_at INTEGER NOT NULL,
			PRIMARY KEY(user_id, friend_id)
		)`,
		`CREATE TABLE IF NOT EXISTS friend_requests(
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			from_id INTEGER NOT NULL,
			to_id INTEGER NOT NULL,
			status TEXT NOT NULL DEFAULT 'pending',
			message TEXT NOT NULL DEFAULT '',
			created_at INTEGER NOT NULL,
			updated_at INTEGER NOT NULL DEFAULT 0
		)`,
		`CREATE INDEX IF NOT EXISTS idx_fr_to ON friend_requests(to_id, status)`,
		`CREATE INDEX IF NOT EXISTS idx_fr_from ON friend_requests(from_id, status)`,
	}
	for _, q := range stmts {
		if _, err := s.db.Exec(q); err != nil {
			return err
		}
	}
	if _, err := s.db.Exec(`ALTER TABLE friends ADD COLUMN remark TEXT NOT NULL DEFAULT ''`); err != nil &&
		!strings.Contains(err.Error(), "duplicate column") {
		return err
	}
	return nil
}

// 上线时把已有会话的双方直接认成好友，免得老用户互相发不出消息
func (s *Store) migrateExistingChatsToFriends() {
	rows, err := s.db.Query(`SELECT a.user_id, b.user_id
		FROM chat_members a
		JOIN chat_members b ON a.chat_id = b.chat_id AND a.user_id < b.user_id
		JOIN chats c ON c.id = a.chat_id AND c.type = 'direct'`)
	if err != nil {
		return
	}
	type pair struct{ a, b int64 }
	var pairs []pair
	for rows.Next() {
		var p pair
		if err := rows.Scan(&p.a, &p.b); err == nil {
			pairs = append(pairs, p)
		}
	}
	rows.Close()
	for _, p := range pairs {
		_ = s.AddFriendPair(p.a, p.b)
	}
}

func (s *Store) AddFriendPair(a, b int64) error {
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	now := nowMS()
	if _, err := tx.Exec(`INSERT OR IGNORE INTO friends(user_id,friend_id,created_at) VALUES(?,?,?)`, a, b, now); err != nil {
		return err
	}
	if _, err := tx.Exec(`INSERT OR IGNORE INTO friends(user_id,friend_id,created_at) VALUES(?,?,?)`, b, a, now); err != nil {
		return err
	}
	return tx.Commit()
}

func (s *Store) IsFriend(a, b int64) bool {
	var n int
	_ = s.db.QueryRow(`SELECT COUNT(*) FROM friends WHERE user_id=? AND friend_id=?`, a, b).Scan(&n)
	return n > 0
}

func (s *Store) RemoveFriend(a, b int64) error {
	_, err := s.db.Exec(`DELETE FROM friends WHERE (user_id=? AND friend_id=?) OR (user_id=? AND friend_id=?)`, a, b, b, a)
	return err
}

func (s *Store) FriendIDs(userID int64) []int64 {
	rows, err := s.db.Query(`SELECT friend_id FROM friends WHERE user_id=? ORDER BY created_at DESC`, userID)
	if err != nil {
		return nil
	}
	defer rows.Close()
	var out []int64
	for rows.Next() {
		var id int64
		if rows.Scan(&id) == nil {
			out = append(out, id)
		}
	}
	return out
}

// 好友申请
type FriendRequest struct {
	ID        int64  `json:"id"`
	FromID    int64  `json:"from_id"`
	ToID      int64  `json:"to_id"`
	Status    string `json:"status"`
	Message   string `json:"message"`
	CreatedAt int64  `json:"created_at"`
	UpdatedAt int64  `json:"updated_at"`
	// 附带对方资料，前端好直接显示
	Peer *User `json:"peer,omitempty"`
}

// 发申请：如果对方已经申请过我，就直接互相成为好友
func (s *Store) CreateFriendRequest(from, to int64, msg string) (bool, error) {
	if from == to {
		return false, errors.New("不能加自己")
	}
	if s.IsFriend(from, to) {
		return false, errors.New("已经是好友了")
	}
	// 对方已经申请过我 → 直接成为好友
	var rid int64
	err := s.db.QueryRow(`SELECT id FROM friend_requests WHERE from_id=? AND to_id=? AND status='pending'`, to, from).Scan(&rid)
	if err == nil && rid > 0 {
		now := nowMS()
		_, _ = s.db.Exec(`UPDATE friend_requests SET status='accepted', updated_at=? WHERE id=?`, now, rid)
		// 我这边也留一条已同意的记录，历史里两边都能看到
		_, _ = s.db.Exec(`INSERT INTO friend_requests(from_id,to_id,status,message,created_at,updated_at) VALUES(?,?,'accepted',?,?,?)`,
			from, to, msg, now, now)
		return true, s.AddFriendPair(from, to)
	}
	// 我重复申请
	var exist int
	_ = s.db.QueryRow(`SELECT COUNT(*) FROM friend_requests WHERE from_id=? AND to_id=? AND status='pending'`, from, to).Scan(&exist)
	if exist > 0 {
		return false, errors.New("已经申请过了，等对方同意")
	}
	_, err = s.db.Exec(`INSERT INTO friend_requests(from_id,to_id,status,message,created_at) VALUES(?,?,'pending',?,?)`,
		from, to, msg, nowMS())
	return false, err
}

func (s *Store) PendingRequestsFor(userID int64) ([]*FriendRequest, error) {
	rows, err := s.db.Query(`SELECT id,from_id,to_id,status,message,created_at
		FROM friend_requests WHERE to_id=? AND status='pending' ORDER BY created_at DESC`, userID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []*FriendRequest
	for rows.Next() {
		r := &FriendRequest{}
		if err := rows.Scan(&r.ID, &r.FromID, &r.ToID, &r.Status, &r.Message, &r.CreatedAt); err == nil {
			out = append(out, r)
		}
	}
	return out, nil
}

func (s *Store) RespondRequest(id, me int64, accept bool) error {
	var r FriendRequest
	err := s.db.QueryRow(`SELECT id,from_id,to_id,status FROM friend_requests WHERE id=?`, id).
		Scan(&r.ID, &r.FromID, &r.ToID, &r.Status)
	if err != nil {
		return errors.New("申请不存在")
	}
	if r.ToID != me {
		return errors.New("无权处理")
	}
	if r.Status != "pending" {
		return errors.New("已经处理过了")
	}
	status := "rejected"
	if accept {
		status = "accepted"
	}
	if _, err := s.db.Exec(`UPDATE friend_requests SET status=?, updated_at=? WHERE id=?`, status, nowMS(), id); err != nil {
		return err
	}
	if accept {
		return s.AddFriendPair(r.FromID, r.ToID)
	}
	return nil
}

// 全部好友申请（我发出去的 + 别人发给我的），不管同意还是拒绝都留着
func (s *Store) AllRequestsFor(userID int64) ([]*FriendRequest, error) {
	rows, err := s.db.Query(`SELECT id,from_id,to_id,status,message,created_at,COALESCE(updated_at,0)
		FROM friend_requests WHERE from_id=? OR to_id=?
		ORDER BY CASE WHEN updated_at>0 THEN updated_at ELSE created_at END DESC, id DESC`, userID, userID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []*FriendRequest
	for rows.Next() {
		r := &FriendRequest{}
		if err := rows.Scan(&r.ID, &r.FromID, &r.ToID, &r.Status, &r.Message, &r.CreatedAt, &r.UpdatedAt); err == nil {
			out = append(out, r)
		}
	}
	return out, nil
}

// 我给好友设的备注
func (s *Store) FriendRemark(me, friend int64) string {
	var remark string
	_ = s.db.QueryRow(`SELECT COALESCE(remark,'') FROM friends WHERE user_id=? AND friend_id=?`, me, friend).Scan(&remark)
	return remark
}

// 备注只存在「我这一侧」，对方看不到
func (s *Store) SetFriendRemark(me, friend int64, remark string) error {
	_, err := s.db.Exec(`UPDATE friends SET remark=? WHERE user_id=? AND friend_id=?`, remark, me, friend)
	return err
}

// ---------- 接口 ----------

func (s *Server) handleFriendList(w http.ResponseWriter, r *http.Request, me int64) {
	ids := s.store.FriendIDs(me)
	users := make([]*User, 0, len(ids))
	for _, id := range ids {
		u, err := s.store.GetUserByID(id)
		if err != nil {
			continue
		}
		u.Online = s.hub.Online(id)
		u.Remark = s.store.FriendRemark(me, id)
		users = append(users, u)
	}
	ok(w, map[string]interface{}{"friends": users})
}

func (s *Server) handleFriendRequests(w http.ResponseWriter, r *http.Request, me int64) {
	list, err := s.store.PendingRequestsFor(me)
	if err != nil {
		fail(w, 500, "查询失败")
		return
	}
	for _, it := range list {
		if u, err := s.store.GetUserByID(it.FromID); err == nil {
			it.Peer = u
		}
	}
	ok(w, map[string]interface{}{"requests": list})
}

// 好友申请记录：包括历史 + 我发出去的申请
func (s *Server) handleFriendHistory(w http.ResponseWriter, r *http.Request, me int64) {
	list, err := s.store.AllRequestsFor(me)
	if err != nil {
		fail(w, 500, "查询失败")
		return
	}
	for _, it := range list {
		other := it.FromID
		if it.FromID == me {
			other = it.ToID
		}
		if u, err := s.store.GetUserByID(other); err == nil {
			u.Online = s.hub.Online(other)
			it.Peer = u
		}
	}
	ok(w, map[string]interface{}{"requests": list})
}

// 给好友设置/修改备注（传空字符串就是清掉备注）
func (s *Server) handleFriendRemark(w http.ResponseWriter, r *http.Request, me int64) {
	var req struct {
		UserID int64  `json:"user_id"`
		Remark string `json:"remark"`
	}
	if err := decodeJSON(r, &req); err != nil || req.UserID <= 0 || req.UserID == me {
		fail(w, 400, "参数不对")
		return
	}
	if !s.store.IsFriend(me, req.UserID) {
		fail(w, 400, "还不是好友")
		return
	}
	remark := strings.TrimSpace(req.Remark)
	if len([]rune(remark)) > 20 {
		remark = string([]rune(remark)[:20])
	}
	if err := s.store.SetFriendRemark(me, req.UserID, remark); err != nil {
		fail(w, 500, "保存失败")
		return
	}
	// 只通知我自己这边刷新（备注对方看不到）
	s.hub.SendTo(me, Event{Type: "friend_changed", Data: map[string]interface{}{
		"user_id": req.UserID,
	}})
	ok(w, map[string]interface{}{"ok": true, "remark": remark})
}

func (s *Server) handleFriendRequest(w http.ResponseWriter, r *http.Request, me int64) {
	var req struct {
		UserID  int64  `json:"user_id"`
		Message string `json:"message"`
	}
	if err := decodeJSON(r, &req); err != nil || req.UserID <= 0 {
		fail(w, 400, "参数不对")
		return
	}
	if _, err := s.store.GetUserByID(req.UserID); err != nil {
		fail(w, 404, "用户不存在")
		return
	}
	auto, err := s.store.CreateFriendRequest(me, req.UserID, strings.TrimSpace(req.Message))
	if err != nil {
		fail(w, 400, err.Error())
		return
	}
	if auto {
		// 对方之前申请过我，直接成为好友，通知双方
		s.notifyFriendChange(me, req.UserID)
		ok(w, map[string]interface{}{"auto_accepted": true})
		return
	}
	// 推给对方，让他在前台看到红点
	if u, err := s.store.GetUserByID(me); err == nil {
		s.hub.SendTo(req.UserID, Event{Type: "friend_request", Data: map[string]interface{}{
			"from_id":    me,
			"nickname":   u.Nickname,
			"username":   u.Username,
			"message":    req.Message,
			"created_at": time.Now().UnixMilli(),
		}})
	}
	ok(w, map[string]interface{}{"auto_accepted": false})
}

func (s *Server) handleFriendRespond(w http.ResponseWriter, r *http.Request, me int64) {
	var req struct {
		ID     int64 `json:"id"`
		Accept bool  `json:"accept"`
	}
	if err := decodeJSON(r, &req); err != nil || req.ID <= 0 {
		fail(w, 400, "参数不对")
		return
	}
	list, _ := s.store.PendingRequestsFor(me)
	var fromID int64
	for _, it := range list {
		if it.ID == req.ID {
			fromID = it.FromID
		}
	}
	if err := s.store.RespondRequest(req.ID, me, req.Accept); err != nil {
		fail(w, 400, err.Error())
		return
	}
	if req.Accept && fromID > 0 {
		s.notifyFriendChange(me, fromID)
	}
	ok(w, map[string]interface{}{"ok": true})
}

func (s *Server) handleFriendRemove(w http.ResponseWriter, r *http.Request, me int64) {
	var req struct {
		UserID int64 `json:"user_id"`
	}
	if err := decodeJSON(r, &req); err != nil || req.UserID <= 0 {
		fail(w, 400, "参数不对")
		return
	}
	if err := s.store.RemoveFriend(me, req.UserID); err != nil {
		fail(w, 500, "删除失败")
		return
	}
	// 删好友顺手把对话一起删掉，而且两边都删：
	// 只在一边留个空壳，看着像没删干净
	if chatID, ok2 := s.store.FindDirectChat(me, req.UserID); ok2 {
		_ = s.store.ClearChatForAll(chatID)
		s.hub.BroadcastChat(chatID, Event{Type: "chat_cleared", Data: map[string]interface{}{
			"chat_id": chatID,
		}}, 0)
		s.hub.BroadcastChat(chatID, Event{Type: "chat_removed", Data: map[string]interface{}{
			"chat_id":   chatID,
			"by_friend": true,
		}}, 0)
	}
	s.notifyFriendChange(me, req.UserID)
	ok(w, map[string]interface{}{"ok": true})
}

// 关系变了让双方都刷新一下通讯录
func (s *Server) notifyFriendChange(a, b int64) {
	for _, pair := range [][2]int64{{a, b}, {b, a}} {
		if u, err := s.store.GetUserByID(pair[1]); err == nil && u != nil {
			s.hub.SendTo(pair[0], Event{Type: "friend_changed", Data: map[string]interface{}{
				"user_id": pair[1],
			}})
		}
	}
}

// 发消息前检查：私聊必须是好友
func (s *Server) canMessage(me, peer int64) bool {
	if me == peer {
		return false
	}
	// 任何一方拉黑，都不再互通
	if s.store.IsBlocked(me, peer) {
		return false
	}
	return s.store.IsFriend(me, peer)
}

var errNoFriend = errors.New("还不是好友，先加个好友")

func isNoRows(err error) bool { return errors.Is(err, sql.ErrNoRows) }

// 解析请求体
func decodeJSON(r *http.Request, v interface{}) error {
	return json.NewDecoder(r.Body).Decode(v)
}
