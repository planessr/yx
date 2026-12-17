package main

import (
	"database/sql"
	"os"
	"time"
)

// ==================== 管理员账号 ====================

// 是否已经存在管理员
func (s *Store) HasAnyAdmin() bool {
	var n int
	_ = s.db.QueryRow(`SELECT COUNT(1) FROM users WHERE is_admin=1`).Scan(&n)
	return n > 0
}

// 创建管理员账号
func (s *Store) CreateAdminUser(username, hash, nickname string) (*User, error) {
	ts := nowMS()
	res, err := s.db.Exec(`INSERT INTO users(username,password_hash,nickname,created_at,last_seen,status,is_admin)
		VALUES(?,?,?,?,?,'active',1)`, username, hash, nickname, ts, ts)
	if err != nil {
		return nil, err
	}
	id, _ := res.LastInsertId()
	return &User{ID: id, Username: username, Nickname: nickname, CreatedAt: ts, LastSeen: ts,
		Status: "active", IsAdmin: true}, nil
}

// 登录校验用：带状态与管理员标记
func (s *Store) GetUserForAuth(username string) (*User, string, error) {
	var u User
	var hash, status string
	var isAdmin int
	err := s.db.QueryRow(`SELECT id,username,nickname,avatar,created_at,last_seen,password_hash,
		COALESCE(status,'active'),COALESCE(is_admin,0) FROM users WHERE username=?`, username).
		Scan(&u.ID, &u.Username, &u.Nickname, &u.Avatar, &u.CreatedAt, &u.LastSeen, &hash, &status, &isAdmin)
	if err != nil {
		return nil, "", err
	}
	u.Status = status
	u.IsAdmin = isAdmin == 1
	return &u, hash, nil
}

func (s *Store) UserStatus(id int64) string {
	var st string
	_ = s.db.QueryRow(`SELECT COALESCE(status,'active') FROM users WHERE id=?`, id).Scan(&st)
	if st == "" {
		st = "active"
	}
	return st
}

func (s *Store) SetUserStatus(id int64, status string) error {
	_, err := s.db.Exec(`UPDATE users SET status=? WHERE id=?`, status, id)
	return err
}

func (s *Store) SetUserPassword(id int64, hash string) error {
	_, err := s.db.Exec(`UPDATE users SET password_hash=? WHERE id=?`, hash, id)
	return err
}

// 删除账号：连同他的消息、会话关系一起清掉
func (s *Store) DeleteUserCascade(id int64) error {
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()

	if _, err := tx.Exec(`DELETE FROM messages WHERE sender_id=?`, id); err != nil {
		return err
	}
	if _, err := tx.Exec(`DELETE FROM chat_members WHERE user_id=?`, id); err != nil {
		return err
	}
	// 只剩一个人或没人的会话直接清掉
	orphan := `SELECT c.id FROM chats c
		LEFT JOIN chat_members cm ON cm.chat_id=c.id
		GROUP BY c.id HAVING COUNT(cm.user_id) < 2`
	if _, err := tx.Exec(`DELETE FROM messages WHERE chat_id IN (` + orphan + `)`); err != nil {
		return err
	}
	if _, err := tx.Exec(`DELETE FROM chat_members WHERE chat_id IN (` + orphan + `)`); err != nil {
		return err
	}
	if _, err := tx.Exec(`DELETE FROM chats WHERE id IN (` + orphan + `)`); err != nil {
		return err
	}
	if _, err := tx.Exec(`DELETE FROM users WHERE id=?`, id); err != nil {
		return err
	}
	return tx.Commit()
}

// ==================== 用户列表（管理用） ====================

func (s *Store) AdminListUsers(q string, offset, limit int) ([]*User, int, error) {
	where := ""
	args := []interface{}{}
	if q != "" {
		where = ` WHERE username LIKE ? OR nickname LIKE ?`
		args = append(args, "%"+q+"%", "%"+q+"%")
	}

	var total int
	if err := s.db.QueryRow(`SELECT COUNT(1) FROM users`+where, args...).Scan(&total); err != nil {
		return nil, 0, err
	}

	sqlStr := `SELECT id,username,nickname,avatar,created_at,last_seen,
		COALESCE(status,'active'),COALESCE(is_admin,0),
		COALESCE(app_version,''),COALESCE(app_os,'') FROM users` + where +
		` ORDER BY id DESC LIMIT ? OFFSET ?`
	args = append(args, limit, offset)

	rows, err := s.db.Query(sqlStr, args...)
	if err != nil {
		return nil, 0, err
	}
	defer rows.Close()

	out := []*User{}
	for rows.Next() {
		var u User
		var isAdmin int
		if err := rows.Scan(&u.ID, &u.Username, &u.Nickname, &u.Avatar,
			&u.CreatedAt, &u.LastSeen, &u.Status, &isAdmin,
			&u.AppVersion, &u.AppOS); err != nil {
			return nil, 0, err
		}
		u.IsAdmin = isAdmin == 1
		out = append(out, &u)
	}
	if err := rows.Err(); err != nil {
		return nil, 0, err
	}

	// 附带每人消息数与会话数
	for _, u := range out {
		_ = s.db.QueryRow(`SELECT COUNT(1) FROM messages WHERE sender_id=?`, u.ID).Scan(&u.MessageCount)
		_ = s.db.QueryRow(`SELECT COUNT(1) FROM chat_members WHERE user_id=?`, u.ID).Scan(&u.ChatCount)
	}
	return out, total, nil
}

// ==================== 配置读写 ====================

func (s *Store) SettingGet(key, def string) string {
	var v string
	if err := s.db.QueryRow(`SELECT value FROM settings WHERE key=?`, key).Scan(&v); err != nil {
		return def
	}
	return v
}

func (s *Store) SettingSet(key, value string) error {
	_, err := s.db.Exec(`INSERT INTO settings(key,value) VALUES(?,?)
		ON CONFLICT(key) DO UPDATE SET value=excluded.value`, key, value)
	return err
}

// ==================== 统计 ====================

func (s *Store) Stats() map[string]interface{} {
	var users, banned, msgs, chats int64
	_ = s.db.QueryRow(`SELECT COUNT(1) FROM users`).Scan(&users)
	_ = s.db.QueryRow(`SELECT COUNT(1) FROM users WHERE COALESCE(status,'active')='banned'`).Scan(&banned)
	_ = s.db.QueryRow(`SELECT COUNT(1) FROM messages`).Scan(&msgs)
	_ = s.db.QueryRow(`SELECT COUNT(1) FROM chats`).Scan(&chats)

	var oldest, newest int64
	_ = s.db.QueryRow(`SELECT COALESCE(MIN(created_at),0), COALESCE(MAX(created_at),0) FROM messages`).
		Scan(&oldest, &newest)

	return map[string]interface{}{
		"users":          users,
		"banned":         banned,
		"messages":       msgs,
		"chats":          chats,
		"db_bytes":       s.DBSize(),
		"oldest_message": oldest,
		"newest_message": newest,
	}
}

func (s *Store) DBSize() int64 {
	p := s.path
	if p == "" {
		return 0
	}
	var total int64
	for _, suffix := range []string{"", "-wal", "-shm"} {
		if fi, err := os.Stat(p + suffix); err == nil {
			total += fi.Size()
		}
	}
	return total
}

// ==================== 数据清理 ====================

// 删除指定时间之前的所有消息，返回删除条数与被清空的会话数
func (s *Store) CleanupBefore(beforeTS int64) (int64, int64, error) {
	before := s.DBSize()

	res, err := s.db.Exec(`DELETE FROM messages WHERE created_at < ?`, beforeTS)
	if err != nil {
		return 0, 0, err
	}
	msgs, _ := res.RowsAffected()

	empty, err := s.DeleteEmptyChats()
	if err != nil {
		return msgs, 0, err
	}

	// 会话的"最后更新"要跟着剩余消息走，否则列表排序会错乱
	_, _ = s.db.Exec(`UPDATE chats SET updated_at = COALESCE(
		(SELECT MAX(m.created_at) FROM messages m WHERE m.chat_id = chats.id), updated_at)`)

	freed := before - s.DBSize()
	if freed < 0 {
		freed = 0
	}
	return msgs, empty, nil
}

// 删除某个用户发出的全部消息
func (s *Store) CleanupUserMessages(userID int64) (int64, int64, error) {
	before := s.DBSize()
	res, err := s.db.Exec(`DELETE FROM messages WHERE sender_id=?`, userID)
	if err != nil {
		return 0, 0, err
	}
	msgs, _ := res.RowsAffected()
	empty, _ := s.DeleteEmptyChats()
	freed := before - s.DBSize()
	if freed < 0 {
		freed = 0
	}
	return msgs, empty, nil
}

// 删除已经没有任何消息的会话
func (s *Store) DeleteEmptyChats() (int64, error) {
	// 公告频道「萤讯团队」本来就可能一条消息都没有（比如刚清过库），
	// 以前这里只按"没有消息"判断，一清消息就把频道连同成员一起删了，
	// 用户列表里直接消失，重新登录也找不回来。系统频道永不删。
	// 挂着萤火虫的私聊也不删：消息清光了但会话行留着，重新开聊还是同一个 ID，
	// 不然一发清理，萤火虫就成孤儿了
	q := `SELECT c.id FROM chats c
		WHERE c.type<>'broadcast'
		AND NOT EXISTS (SELECT 1 FROM messages m WHERE m.chat_id=c.id)
		AND NOT EXISTS (SELECT 1 FROM pets p WHERE p.chat_id=c.id)`
	rows, err := s.db.Query(q)
	if err != nil {
		return 0, err
	}
	var ids []int64
	for rows.Next() {
		var id int64
		if err := rows.Scan(&id); err != nil {
			rows.Close()
			return 0, err
		}
		ids = append(ids, id)
	}
	rows.Close()

	for _, id := range ids {
		_, _ = s.db.Exec(`DELETE FROM chat_members WHERE chat_id=?`, id)
		_, _ = s.db.Exec(`DELETE FROM chats WHERE id=?`, id)
	}
	return int64(len(ids)), nil
}

// 压缩数据库，把删掉的空间真正还给磁盘
func (s *Store) Vacuum() error {
	_, err := s.db.Exec(`VACUUM`)
	return err
}

// 把 WAL 日志合并回主库并清空，否则统计出来的体积不准
func (s *Store) Checkpoint() error {
	_, err := s.db.Exec(`PRAGMA wal_checkpoint(TRUNCATE)`)
	return err
}

// 压缩并同步磁盘，返回压缩后的实际占用
func (s *Store) Compact() int64 {
	_ = s.Vacuum()
	_ = s.Checkpoint()
	return s.DBSize()
}

// 清理记录
func (s *Store) AddCleanupLog(trigger, scope string, retainDays int, msgs, chats, freed int64) {
	_, _ = s.db.Exec(`INSERT INTO cleanup_log(ts,trigger_type,scope,retain_days,deleted_messages,deleted_chats,freed_bytes)
		VALUES(?,?,?,?,?,?,?)`, nowMS(), trigger, scope, retainDays, msgs, chats, freed)
}

func (s *Store) ListCleanupLog(limit int) ([]map[string]interface{}, error) {
	rows, err := s.db.Query(`SELECT id,ts,trigger_type,scope,retain_days,deleted_messages,deleted_chats,freed_bytes
		FROM cleanup_log ORDER BY id DESC LIMIT ?`, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []map[string]interface{}{}
	for rows.Next() {
		var id, ts, retain, msgs, chats, freed int64
		var trigger, scope string
		if err := rows.Scan(&id, &ts, &trigger, &scope, &retain, &msgs, &chats, &freed); err != nil {
			return nil, err
		}
		out = append(out, map[string]interface{}{
			"id": id, "ts": ts, "trigger": trigger, "scope": scope, "retain_days": retain,
			"deleted_messages": msgs, "deleted_chats": chats, "freed_bytes": freed,
		})
	}
	return out, rows.Err()
}

// 删掉一条清理记录；id<=0 表示清空全部，返回删了几条
func (s *Store) DeleteCleanupLog(id int64) (int64, error) {
	var r sql.Result
	var err error
	if id > 0 {
		r, err = s.db.Exec(`DELETE FROM cleanup_log WHERE id=?`, id)
	} else {
		r, err = s.db.Exec(`DELETE FROM cleanup_log`)
	}
	if err != nil {
		return 0, err
	}
	return r.RowsAffected()
}

// ==================== 管理员会话 ====================

func (s *Store) CreateAdminSession(token string, userID int64, ttl time.Duration) error {
	ts := nowMS()
	_, err := s.db.Exec(`INSERT INTO admin_sessions(token,user_id,created_at,expires_at) VALUES(?,?,?,?)`,
		token, userID, ts, ts+ttl.Milliseconds())
	return err
}

func (s *Store) GetAdminSession(token string) (int64, bool) {
	var userID, expires int64
	err := s.db.QueryRow(`SELECT user_id,expires_at FROM admin_sessions WHERE token=?`, token).
		Scan(&userID, &expires)
	if err != nil || expires < nowMS() {
		return 0, false
	}
	return userID, true
}

func (s *Store) DeleteAdminSession(token string) {
	_, _ = s.db.Exec(`DELETE FROM admin_sessions WHERE token=?`, token)
}

func (s *Store) PurgeExpiredSessions() {
	_, _ = s.db.Exec(`DELETE FROM admin_sessions WHERE expires_at < ?`, nowMS())
}

// 管理面板看聊天记录时用
func (s *Store) AdminChatsOf(userID int64) ([]map[string]interface{}, error) {
	rows, err := s.db.Query(`SELECT c.id, c.type, c.updated_at,
		(SELECT COUNT(1) FROM messages m WHERE m.chat_id=c.id)
		FROM chats c JOIN chat_members cm ON cm.chat_id=c.id AND cm.user_id=?
		ORDER BY c.updated_at DESC LIMIT 200`, userID)
	if err != nil {
		return nil, err
	}
	// 必须先把结果全部读出来再关掉游标，否则单连接池下会自己等自己
	type rec struct {
		id, updated, cnt int64
		typ              string
	}
	var recs []rec
	for rows.Next() {
		var r rec
		if err := rows.Scan(&r.id, &r.typ, &r.updated, &r.cnt); err != nil {
			rows.Close()
			return nil, err
		}
		recs = append(recs, r)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return nil, err
	}

	out := []map[string]interface{}{}
	for _, r := range recs {
		peerName := ""
		var peerID int64
		_ = s.db.QueryRow(`SELECT user_id FROM chat_members WHERE chat_id=? AND user_id<>? LIMIT 1`,
			r.id, userID).Scan(&peerID)
		if peerID > 0 {
			var nick, un string
			if err := s.db.QueryRow(`SELECT nickname,username FROM users WHERE id=?`, peerID).
				Scan(&nick, &un); err == nil {
				peerName = nick + "（" + un + "）"
			}
		}
		out = append(out, map[string]interface{}{
			"id": r.id, "type": r.typ, "updated_at": r.updated,
			"message_count": r.cnt, "peer": peerName,
		})
	}
	return out, nil
}

// 管理面板读某个会话的消息（含发送者名字）
func (s *Store) AdminMessages(chatID, beforeID int64, limit int) ([]map[string]interface{}, error) {
	q := `SELECT m.id,m.chat_id,m.sender_id,COALESCE(u.nickname,''),m.type,m.text,m.created_at
		FROM messages m LEFT JOIN users u ON u.id=m.sender_id WHERE m.chat_id=?`
	args := []interface{}{chatID}
	if beforeID > 0 {
		q += ` AND m.id<?`
		args = append(args, beforeID)
	}
	q += ` ORDER BY m.id DESC LIMIT ?`
	args = append(args, limit)

	rows, err := s.db.Query(q, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	// 空会话也要返回 []，返回 null 会让后台前端读 .length 报错
	out := []map[string]interface{}{}
	for rows.Next() {
		var id, chatIDv, senderID, created int64
		var nick, typ, text string
		if err := rows.Scan(&id, &chatIDv, &senderID, &nick, &typ, &text, &created); err != nil {
			return nil, err
		}
		out = append(out, map[string]interface{}{
			"id": id, "sender_id": senderID, "sender": nick,
			// 正文在库里是加密的，后台看要给人话，不是 yx1: 开头那串
			"type": typ, "text": decryptText(text), "created_at": created,
		})
	}
	for i, j := 0, len(out)-1; i < j; i, j = i+1, j-1 {
		out[i], out[j] = out[j], out[i]
	}
	return out, rows.Err()
}

// 会话成员（管理面板展示用）
func (s *Store) ChatMemberNames(chatID int64) []string {
	rows, err := s.db.Query(`SELECT u.nickname FROM chat_members cm
		JOIN users u ON u.id=cm.user_id WHERE cm.chat_id=?`, chatID)
	if err != nil {
		return nil
	}
	defer rows.Close()
	out := []string{}
	for rows.Next() {
		var n string
		if err := rows.Scan(&n); err == nil {
			out = append(out, n)
		}
	}
	return out
}

var _ = sql.ErrNoRows

// ==================== 首个账号自动成为管理员 ====================

// 当前管理员数量
func (s *Store) CountAdmins() int {
	var n int
	_ = s.db.QueryRow(`SELECT COUNT(1) FROM users WHERE is_admin=1`).Scan(&n)
	return n
}

// 如果系统里还没有任何管理员，就把这个账号提为管理员
// 用单条 SQL 判断并更新，多人同时注册也只会有一个成功
func (s *Store) PromoteIfNoAdmin(userID int64) bool {
	res, err := s.db.Exec(`UPDATE users SET is_admin=1
		WHERE id=? AND NOT EXISTS (SELECT 1 FROM users WHERE is_admin=1)`, userID)
	if err != nil {
		return false
	}
	n, _ := res.RowsAffected()
	return n > 0
}

func (s *Store) SetUserAdmin(userID int64, admin bool) error {
	v := 0
	if admin {
		v = 1
	}
	_, err := s.db.Exec(`UPDATE users SET is_admin=? WHERE id=?`, v, userID)
	return err
}

// 用户总数，判断是不是第一个人
func (s *Store) CountUsers() int {
	var n int
	_ = s.db.QueryRow(`SELECT COUNT(1) FROM users`).Scan(&n)
	return n
}

// 改登录账号（用户名唯一，调用前要自己查重）
func (s *Store) SetUsername(id int64, name string) error {
	_, err := s.db.Exec(`UPDATE users SET username=? WHERE id=?`, name, id)
	return err
}

// 保留当前这一个后台登录，其余全部作废（改密码后用）
func (s *Store) KeepOnlyAdminSession(uid int64, keep string) {
	_, _ = s.db.Exec(`DELETE FROM admin_sessions WHERE user_id=? AND token<>?`, uid, keep)
}
