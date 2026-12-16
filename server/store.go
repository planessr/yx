package main

import (
	"database/sql"
	"errors"
	"fmt"
	"time"

	_ "modernc.org/sqlite"
)

type Store struct {
	db   *sql.DB
	path string // 数据库文件路径，统计大小时要用
}

func nowMS() int64 { return time.Now().UnixMilli() }

func OpenStore(path string) (*Store, error) {
	dsn := fmt.Sprintf("file:%s?_pragma=journal_mode(WAL)&_pragma=busy_timeout(5000)&_pragma=foreign_keys(1)", path)
	db, err := sql.Open("sqlite", dsn)
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(1) // SQLite 单写，串行化最稳
	s := &Store{db: db, path: path}
	if err := s.migrate(); err != nil {
		return nil, err
	}
	return s, nil
}

func (s *Store) migrate() error {
	schema := `
CREATE TABLE IF NOT EXISTS users (
  id            INTEGER PRIMARY KEY AUTOINCREMENT,
  username      TEXT NOT NULL UNIQUE,
  password_hash TEXT NOT NULL,
  nickname      TEXT NOT NULL,
  avatar        TEXT NOT NULL DEFAULT '',
  age           INTEGER NOT NULL DEFAULT 0,
  region        TEXT NOT NULL DEFAULT '',
  gender        TEXT NOT NULL DEFAULT '',
  created_at    INTEGER NOT NULL,
  last_seen     INTEGER NOT NULL DEFAULT 0,
  poke_suffix   TEXT NOT NULL DEFAULT ''
);
CREATE TABLE IF NOT EXISTS chats (
  id         INTEGER PRIMARY KEY AUTOINCREMENT,
  type       TEXT NOT NULL DEFAULT 'direct',
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS chat_members (
  chat_id      INTEGER NOT NULL,
  user_id      INTEGER NOT NULL,
  last_read_id INTEGER NOT NULL DEFAULT 0,
  cleared_at   INTEGER NOT NULL DEFAULT 0,
  hidden_at    INTEGER NOT NULL DEFAULT 0,
  joined_at    INTEGER NOT NULL,
  PRIMARY KEY (chat_id, user_id)
);
CREATE TABLE IF NOT EXISTS blocks (
  blocker_id INTEGER NOT NULL,
  blocked_id INTEGER NOT NULL,
  created_at INTEGER NOT NULL,
  PRIMARY KEY (blocker_id, blocked_id)
);
CREATE TABLE IF NOT EXISTS messages (
  id            INTEGER PRIMARY KEY AUTOINCREMENT,
  chat_id       INTEGER NOT NULL,
  sender_id     INTEGER NOT NULL,
  client_msg_id TEXT NOT NULL DEFAULT '',
  type          TEXT NOT NULL DEFAULT 'text',
  text          TEXT NOT NULL DEFAULT '',
  reply_to      INTEGER NOT NULL DEFAULT 0,
  created_at    INTEGER NOT NULL,
  reactions     TEXT NOT NULL DEFAULT ''
);
CREATE INDEX IF NOT EXISTS idx_msg_chat ON messages(chat_id, id);
CREATE UNIQUE INDEX IF NOT EXISTS idx_msg_idem ON messages(sender_id, client_msg_id) WHERE client_msg_id <> '';
CREATE INDEX IF NOT EXISTS idx_member_user ON chat_members(user_id);
CREATE INDEX IF NOT EXISTS idx_msg_time ON messages(created_at);

-- 键值配置（清理策略等）
CREATE TABLE IF NOT EXISTS settings (
  key   TEXT PRIMARY KEY,
  value TEXT NOT NULL
);

-- 管理员登录会话
CREATE TABLE IF NOT EXISTS admin_sessions (
  token      TEXT PRIMARY KEY,
  user_id    INTEGER NOT NULL,
  created_at INTEGER NOT NULL,
  expires_at INTEGER NOT NULL
);

-- 清理执行记录
CREATE TABLE IF NOT EXISTS pets (
  chat_id    INTEGER PRIMARY KEY,
  name       TEXT NOT NULL DEFAULT '小萤',
  exp        INTEGER NOT NULL DEFAULT 0,
  vibe       INTEGER NOT NULL DEFAULT 72,
  day        TEXT NOT NULL DEFAULT '',
  feed_a     INTEGER NOT NULL DEFAULT 0,
  feed_b     INTEGER NOT NULL DEFAULT 0,
  play_a     INTEGER NOT NULL DEFAULT 0,
  play_b     INTEGER NOT NULL DEFAULT 0,
  day_msg    INTEGER NOT NULL DEFAULT 0,
  last_touch INTEGER NOT NULL DEFAULT 0,
  last_care  INTEGER NOT NULL DEFAULT 0,
  streak     INTEGER NOT NULL DEFAULT 1,
  last_day   TEXT NOT NULL DEFAULT '',
  created_at INTEGER NOT NULL DEFAULT 0,
  claim_state INTEGER NOT NULL DEFAULT 0,
  claim_by    INTEGER NOT NULL DEFAULT 0,
  claim_at    INTEGER NOT NULL DEFAULT 0,
  claim_hint  INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS cleanup_log (
  id               INTEGER PRIMARY KEY AUTOINCREMENT,
  ts               INTEGER NOT NULL,
  trigger_type     TEXT NOT NULL,
  scope            TEXT NOT NULL DEFAULT 'all',
  retain_days      INTEGER NOT NULL DEFAULT 0,
  deleted_messages INTEGER NOT NULL DEFAULT 0,
  deleted_chats    INTEGER NOT NULL DEFAULT 0,
  freed_bytes      INTEGER NOT NULL DEFAULT 0
);
`
	if _, err := s.db.Exec(schema); err != nil {
		return err
	}
	// 老库补列：账号状态与管理员标记
	if err := s.ensureColumn("users", "status", "TEXT NOT NULL DEFAULT 'active'"); err != nil {
		return err
	}
	if err := s.ensureColumn("users", "app_version", "TEXT NOT NULL DEFAULT ''"); err != nil {
		return err
	}
	if err := s.ensureColumn("users", "app_os", "TEXT NOT NULL DEFAULT ''"); err != nil {
		return err
	}
	if err := s.ensureColumn("users", "is_admin", "INTEGER NOT NULL DEFAULT 0"); err != nil {
		return err
	}
	// 拍一拍的自定义后缀：「拍了拍我的萤火虫翅膀」
	if err := s.ensureColumn("users", "poke_suffix", "TEXT NOT NULL DEFAULT ''"); err != nil {
		return err
	}
	// 表情回应：{"❤️":[1,2],"😂":[3]}
	if err := s.ensureColumn("messages", "reactions", "TEXT NOT NULL DEFAULT ''"); err != nil {
		return err
	}
	// 图片/视频消息的附件字段
	for _, c := range []struct{ name, def string }{
		{"media_url", "TEXT NOT NULL DEFAULT ''"},
		{"media_width", "INTEGER NOT NULL DEFAULT 0"},
		{"media_height", "INTEGER NOT NULL DEFAULT 0"},
		{"media_size", "INTEGER NOT NULL DEFAULT 0"},
		{"media_duration", "INTEGER NOT NULL DEFAULT 0"},
		{"media_original", "INTEGER NOT NULL DEFAULT 0"},
		{"media_id", "INTEGER NOT NULL DEFAULT 0"},
		{"media_thumb_id", "INTEGER NOT NULL DEFAULT 0"},
		{"media_name", "TEXT NOT NULL DEFAULT ''"},
	} {
		if err := s.ensureColumn("messages", c.name, c.def); err != nil {
			return err
		}
	}
	// 萤火虫领养：0 没申请 / 1 一方申请等对方同意 / 2 已领养
	petCols := []struct{ name, def string }{
		{"claim_state", "INTEGER NOT NULL DEFAULT 0"},
		{"claim_by", "INTEGER NOT NULL DEFAULT 0"},
		{"claim_at", "INTEGER NOT NULL DEFAULT 0"},
		{"claim_hint", "INTEGER NOT NULL DEFAULT 0"},
	}
	petClaimIsNew := !s.hasColumn("pets", "claim_state")
	for _, c := range petCols {
		if err := s.ensureColumn("pets", c.name, c.def); err != nil {
			return err
		}
	}
	// 老库升级：升级前养着的萤火虫直接算已领养，不能把大家的虫弄没了
	if petClaimIsNew {
		if _, err := s.db.Exec(`UPDATE pets SET claim_state=2, claim_at=created_at WHERE claim_state=0`); err != nil {
			return err
		}
	}
	if err := s.mediaMigrate(); err != nil {
		return err
	}
	return nil
}

// 查这张表里有没有这一列，用来区分"老库补列"和"本来就新建的表"
func (s *Store) hasColumn(table, column string) bool {
	rows, err := s.db.Query(`PRAGMA table_info(` + table + `)`)
	if err != nil {
		return false
	}
	defer rows.Close()
	for rows.Next() {
		var cid int
		var name, ctype string
		var notnull, pk int
		var dflt sql.NullString
		if err := rows.Scan(&cid, &name, &ctype, &notnull, &dflt, &pk); err != nil {
			return false
		}
		if name == column {
			return true
		}
	}
	return false
}

// SQLite 没有 ADD COLUMN IF NOT EXISTS，先查一下再补
func (s *Store) ensureColumn(table, column, def string) error {
	rows, err := s.db.Query(`PRAGMA table_info(` + table + `)`)
	if err != nil {
		return err
	}
	defer rows.Close()
	found := false
	for rows.Next() {
		var cid int
		var name, ctype string
		var notnull, pk int
		var dflt sql.NullString
		if err := rows.Scan(&cid, &name, &ctype, &notnull, &dflt, &pk); err != nil {
			return err
		}
		if name == column {
			found = true
		}
	}
	if err := rows.Err(); err != nil {
		return err
	}
	if found {
		return nil
	}
	_, err = s.db.Exec(`ALTER TABLE ` + table + ` ADD COLUMN ` + column + ` ` + def)
	return err
}

// ---------- 用户 ----------

func (s *Store) CreateUser(username, hash, nickname string) (*User, error) {
	return s.CreateUserWithEmail(username, hash, nickname, "")
}

// 新注册都带邮箱，邮箱即已验证（注册时过了验证码）
func (s *Store) CreateUserWithEmail(username, hash, nickname, email string) (*User, error) {
	ts := nowMS()
	email = normEmail(email)
	verified := 0
	if email != "" {
		verified = 1
	}
	res, err := s.db.Exec(`INSERT INTO users(username,password_hash,nickname,created_at,last_seen,email,email_verified)
		VALUES(?,?,?,?,?,?,?)`, username, hash, nickname, ts, ts, email, verified)
	if err != nil {
		return nil, err
	}
	id, _ := res.LastInsertId()
	u := &User{ID: id, Username: username, Nickname: nickname, CreatedAt: ts, LastSeen: ts,
		emailRaw: email, emailVerified: verified == 1, SecureLogin: true}
	u.fillEmail()
	return u, nil
}

// 按 id 拿密码哈希，改密码时校验旧密码用
func (s *Store) userHashByID(id int64) (string, string, error) {
	var hash string
	var email string
	err := s.db.QueryRow(`SELECT password_hash, COALESCE(email,'') FROM users WHERE id=?`, id).Scan(&hash, &email)
	return email, hash, err
}

func (s *Store) GetUserByUsername(username string) (*User, string, error) {
	var u User
	var hash string
	err := s.db.QueryRow(`SELECT id,username,nickname,avatar,created_at,last_seen,
		COALESCE(age,0),COALESCE(region,''),COALESCE(gender,''),password_hash FROM users WHERE username=?`, username).
		Scan(&u.ID, &u.Username, &u.Nickname, &u.Avatar, &u.CreatedAt, &u.LastSeen,
			&u.Age, &u.Region, &u.Gender, &hash)
	if err != nil {
		return nil, "", err
	}
	return &u, hash, nil
}

// 记下客户端当前跑的版本，运营看一眼就知道谁还没更
func (s *Store) SetAppVersion(id int64, version, osName string) error {
	_, err := s.db.Exec(`UPDATE users SET app_version=?, app_os=? WHERE id=?`, version, osName, id)
	return err
}

func (s *Store) GetUserByID(id int64) (*User, error) {
	var u User
	var isAdmin int
	err := s.db.QueryRow(`SELECT id,username,nickname,avatar,created_at,last_seen,
		COALESCE(status,'active'),COALESCE(is_admin,0),
		COALESCE(age,0),COALESCE(region,''),COALESCE(gender,''),
		COALESCE(email,''),COALESCE(email_verified,0),COALESCE(secure_login,1),
		COALESCE(poke_suffix,'') FROM users WHERE id=?`, id).
		Scan(&u.ID, &u.Username, &u.Nickname, &u.Avatar, &u.CreatedAt, &u.LastSeen, &u.Status, &isAdmin,
			&u.Age, &u.Region, &u.Gender, &u.emailRaw, &u.emailVerified, &u.SecureLogin, &u.PokeSuffix)
	if err != nil {
		return nil, err
	}
	u.IsAdmin = isAdmin == 1
	u.fillEmail()
	return &u, nil
}

// 按用户名找用户：必须完整一致才算命中，不做模糊匹配
func (s *Store) SearchUsers(q string, exclude int64, limit int) ([]*User, error) {
	if q == "" {
		return []*User{}, nil
	}
	rows, err := s.db.Query(`SELECT id,username,nickname,avatar,created_at,last_seen,
		COALESCE(age,0),COALESCE(region,''),COALESCE(gender,'') FROM users
		WHERE id<>? AND username=? ORDER BY id LIMIT ?`,
		exclude, q, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []*User{}
	for rows.Next() {
		var u User
		if err := rows.Scan(&u.ID, &u.Username, &u.Nickname, &u.Avatar, &u.CreatedAt, &u.LastSeen,
			&u.Age, &u.Region, &u.Gender); err != nil {
			return nil, err
		}
		out = append(out, &u)
	}
	return out, rows.Err()
}

func (s *Store) TouchLastSeen(userID int64) {
	_, _ = s.db.Exec(`UPDATE users SET last_seen=? WHERE id=?`, nowMS(), userID)
}

// ---------- 会话 ----------

// 拿到或创建两人私聊
func (s *Store) GetOrCreateDirectChat(a, b int64) (int64, error) {
	var chatID int64
	err := s.db.QueryRow(`SELECT cm1.chat_id FROM chat_members cm1
		JOIN chat_members cm2 ON cm2.chat_id=cm1.chat_id
		JOIN chats c ON c.id=cm1.chat_id
		WHERE cm1.user_id=? AND cm2.user_id=? AND c.type='direct' LIMIT 1`, a, b).Scan(&chatID)
	if err == nil {
		return chatID, nil
	}
	if !errors.Is(err, sql.ErrNoRows) {
		return 0, err
	}
	ts := nowMS()
	tx, err := s.db.Begin()
	if err != nil {
		return 0, err
	}
	res, err := tx.Exec(`INSERT INTO chats(type,created_at,updated_at) VALUES('direct',?,?)`, ts, ts)
	if err != nil {
		tx.Rollback()
		return 0, err
	}
	chatID, _ = res.LastInsertId()
	if _, err = tx.Exec(`INSERT INTO chat_members(chat_id,user_id,joined_at) VALUES(?,?,?)`, chatID, a, ts); err != nil {
		tx.Rollback()
		return 0, err
	}
	if _, err = tx.Exec(`INSERT INTO chat_members(chat_id,user_id,joined_at) VALUES(?,?,?)`, chatID, b, ts); err != nil {
		tx.Rollback()
		return 0, err
	}
	return chatID, tx.Commit()
}

// 已存在的私聊，查不到就返回 false（不新建会话）
func (s *Store) FindDirectChat(a, b int64) (int64, bool) {
	var chatID int64
	err := s.db.QueryRow(`SELECT cm1.chat_id FROM chat_members cm1
		JOIN chat_members cm2 ON cm2.chat_id=cm1.chat_id
		JOIN chats c ON c.id=cm1.chat_id
		WHERE cm1.user_id=? AND cm2.user_id=? AND c.type='direct' LIMIT 1`, a, b).Scan(&chatID)
	if err != nil {
		return 0, false
	}
	return chatID, true
}

func (s *Store) IsMember(chatID, userID int64) bool {
	var n int
	_ = s.db.QueryRow(`SELECT COUNT(1) FROM chat_members WHERE chat_id=? AND user_id=?`, chatID, userID).Scan(&n)
	return n > 0
}

func (s *Store) ChatMembers(chatID int64) ([]int64, error) {
	rows, err := s.db.Query(`SELECT user_id FROM chat_members WHERE chat_id=?`, chatID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []int64
	for rows.Next() {
		var id int64
		if err := rows.Scan(&id); err != nil {
			return nil, err
		}
		out = append(out, id)
	}
	return out, rows.Err()
}

// 该用户所有聊天对象（用于在线状态定向广播）
func (s *Store) PeersOf(userID int64) ([]int64, error) {
	rows, err := s.db.Query(`SELECT DISTINCT cm2.user_id FROM chat_members cm1
		JOIN chat_members cm2 ON cm2.chat_id=cm1.chat_id
		WHERE cm1.user_id=? AND cm2.user_id<>?`, userID, userID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []int64
	for rows.Next() {
		var id int64
		if err := rows.Scan(&id); err != nil {
			return nil, err
		}
		out = append(out, id)
	}
	return out, rows.Err()
}

func (s *Store) ListChats(userID int64) ([]*Chat, error) {
	rows, err := s.db.Query(`
		SELECT c.id, c.type, c.updated_at, my.last_read_id, COALESCE(my.pinned_at,0)
		FROM chats c
		JOIN chat_members my ON my.chat_id=c.id AND my.user_id=?
		WHERE COALESCE(my.hidden_at,0)=0
		ORDER BY (COALESCE(my.pinned_at,0)>0) DESC, c.updated_at DESC`, userID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	type row struct {
		id, updated, lastRead, pinned int64
		typ                           string
	}
	var rowsData []row
	for rows.Next() {
		var r row
		if err := rows.Scan(&r.id, &r.typ, &r.updated, &r.lastRead, &r.pinned); err != nil {
			return nil, err
		}
		rowsData = append(rowsData, r)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}

	out := make([]*Chat, 0, len(rowsData))
	for _, r := range rowsData {
		ch := &Chat{ID: r.id, Type: r.typ, UpdatedAt: r.updated, Pinned: r.pinned > 0}
		if r.typ == "broadcast" {
			ch.Title = broadcastTitle
		}
		// 对方
		if r.typ == "direct" {
			var peerID int64
			_ = s.db.QueryRow(`SELECT user_id FROM chat_members WHERE chat_id=? AND user_id<>? LIMIT 1`, r.id, userID).Scan(&peerID)
			if peerID > 0 {
				if u, err := s.GetUserByID(peerID); err == nil {
					u.Remark = s.FriendRemark(userID, peerID)
					ch.Peer = u
					ch.Title = u.Nickname
					if u.Remark != "" {
						ch.Title = u.Remark
					}
				}
			}
		}
		// 最后一条消息
		if lm, err := s.lastMessageOf(r.id); err == nil {
			ch.LastMessage = lm
		}
		// 未读数
		_ = s.db.QueryRow(`SELECT COUNT(1) FROM messages WHERE chat_id=? AND id>? AND sender_id<>? AND type<>'call'`,
			r.id, r.lastRead, userID).Scan(&ch.UnreadCount)
		out = append(out, ch)
	}
	return out, nil
}

// 读取单个会话（校验成员身份）
func (s *Store) GetChat(userID, chatID int64) (*Chat, error) {
	var typ string
	var updated, lastRead, pinned int64
	err := s.db.QueryRow(`SELECT c.type,c.updated_at,cm.last_read_id,COALESCE(cm.pinned_at,0) FROM chats c
		JOIN chat_members cm ON cm.chat_id=c.id AND cm.user_id=? WHERE c.id=?`, userID, chatID).
		Scan(&typ, &updated, &lastRead, &pinned)
	if err != nil {
		return nil, err
	}
	ch := &Chat{ID: chatID, Type: typ, UpdatedAt: updated, Pinned: pinned > 0}
	if typ == "broadcast" {
		ch.Title = broadcastTitle
	}
	if typ == "direct" {
		var peerID int64
		_ = s.db.QueryRow(`SELECT user_id FROM chat_members WHERE chat_id=? AND user_id<>? LIMIT 1`, chatID, userID).Scan(&peerID)
		if peerID > 0 {
			if u, err := s.GetUserByID(peerID); err == nil {
				u.Remark = s.FriendRemark(userID, peerID)
				ch.Peer = u
				ch.Title = u.Nickname
				if u.Remark != "" {
					ch.Title = u.Remark
				}
			}
		}
	}
	if lm, e := s.lastMessageOf(chatID); e == nil {
		ch.LastMessage = lm
	}
	_ = s.db.QueryRow(`SELECT COUNT(1) FROM messages WHERE chat_id=? AND id>? AND sender_id<>?`,
		chatID, lastRead, userID).Scan(&ch.UnreadCount)
	return ch, nil
}

// ---------- 消息 ----------

// 消息查询统一用这套列，顺序必须和 scanMessage 对应
const msgCols = `id,chat_id,sender_id,client_msg_id,type,text,reply_to,created_at,
	COALESCE(media_url,''),COALESCE(media_width,0),COALESCE(media_height,0),
	COALESCE(media_size,0),COALESCE(media_duration,0),COALESCE(media_original,0),
	COALESCE(media_id,0),COALESCE(media_thumb_id,0),COALESCE(media_name,''),
	COALESCE(edited_at,0),COALESCE(deleted,0),COALESCE(reactions,'')`

type rowScanner interface {
	Scan(dest ...interface{}) error
}

func scanMessage(sc rowScanner) (*Message, error) {
	var m Message
	var url string
	var w, h, dur, orig int
	var size int64
	var mid, mthumb int64
	var mname string
	var edited, deleted int64
	if err := sc.Scan(&m.ID, &m.ChatID, &m.SenderID, &m.ClientMsgID, &m.Type, &m.Text,
		&m.ReplyTo, &m.CreatedAt, &url, &w, &h, &size, &dur, &orig, &mid, &mthumb, &mname,
		&edited, &deleted, &m.Reactions); err != nil {
		return nil, err
	}
	// 库里存的是密文，往外一律给明文
	m.Text = decryptText(m.Text)
	if url != "" || mid != 0 {
		m.Media = &Media{ID: mid, URL: url, Width: w, Height: h, Size: size, Duration: dur,
			ThumbID: mthumb, Original: orig == 1, Name: mname}
	}
	m.EditedAt = edited
	m.Deleted = deleted == 1
	return &m, nil
}

// 会话列表只需要最后一条，单独抽出来
func (s *Store) lastMessageOf(chatID int64) (*Message, error) {
	row := s.db.QueryRow(`SELECT `+msgCols+` FROM messages WHERE chat_id=? AND COALESCE(deleted,0)=0 ORDER BY id DESC LIMIT 1`, chatID)
	return scanMessage(row)
}

func (s *Store) InsertMessage(chatID, senderID int64, clientMsgID, typ, text string, replyTo int64, media *Media) (*Message, error) {
	ts := nowMS()
	var murl string
	var mw, mh, mdur, morig int
	var msize, mid, mthumb int64
	var mname string
	if media != nil {
		murl, mw, mh, msize, mdur, mid = media.URL, media.Width, media.Height, media.Size, media.Duration, media.ID
		mthumb = media.ThumbID
		mname = media.Name
		if media.Original {
			morig = 1
		}
	}

	res, err := s.db.Exec(`INSERT INTO messages(chat_id,sender_id,client_msg_id,type,text,reply_to,created_at,
		media_url,media_width,media_height,media_size,media_duration,media_original,media_id,media_thumb_id,media_name)
		VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)`,
		chatID, senderID, clientMsgID, typ, encryptText(text), replyTo, ts,
		murl, mw, mh, msize, mdur, morig, mid, mthumb, mname)
	if err != nil {
		// 幂等：重复的 client_msg_id 直接返回已有那条
		row := s.db.QueryRow(`SELECT `+msgCols+` FROM messages WHERE sender_id=? AND client_msg_id=?`,
			senderID, clientMsgID)
		if m, e2 := scanMessage(row); e2 == nil {
			return m, nil
		}
		return nil, err
	}
	id, _ := res.LastInsertId()
	_, _ = s.db.Exec(`UPDATE chats SET updated_at=? WHERE id=?`, ts, chatID)

	m := &Message{ID: id, ChatID: chatID, SenderID: senderID, ClientMsgID: clientMsgID,
		Type: typ, Text: text, ReplyTo: replyTo, CreatedAt: ts}
	if media != nil {
		m.Media = &Media{ID: mid, URL: murl, Width: mw, Height: mh, Size: msize, Duration: mdur,
			ThumbID: mthumb, Original: morig == 1, Name: mname}
	}
	return m, nil
}

func (s *Store) GetMessageByID(id int64) (*Message, error) {
	row := s.db.QueryRow(`SELECT `+msgCols+` FROM messages WHERE id=?`, id)
	m, err := scanMessage(row)
	if err != nil {
		return nil, err
	}
	return m, nil
}

func (s *Store) EditMessage(id int64, text string) error {
	_, err := s.db.Exec(`UPDATE messages SET text=?, edited_at=? WHERE id=?`, encryptText(text), nowMS(), id)
	return err
}

// 换掉媒体消息里的附件（就地替换，不新建消息）
func (s *Store) ReplaceMessageMedia(id, mediaID, size int64, duration, width, height int, original bool) error {
	morig := 0
	if original {
		morig = 1
	}
	_, err := s.db.Exec(`UPDATE messages SET media_id=?, media_url='', media_size=?,
		media_duration=?, media_width=?, media_height=?, media_original=?, edited_at=? WHERE id=?`,
		mediaID, size, duration, width, height, morig, nowMS(), id)
	return err
}

func (s *Store) DeleteMessage(id int64) error {
	_, err := s.db.Exec(`UPDATE messages SET deleted=1, text='', media_id=0, media_url='' WHERE id=?`, id)
	return err
}

// 拉比 afterID 更新的消息，用于客户端增量同步
func (s *Store) ListMessagesAfter(chatID, afterID int64, limit int, since int64) ([]*Message, error) {
	rows, err := s.db.Query(`SELECT `+msgCols+` FROM messages
		WHERE chat_id=? AND id>? AND created_at>? AND COALESCE(deleted,0)=0 ORDER BY id ASC LIMIT ?`,
		chatID, afterID, since, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []*Message
	for rows.Next() {
		if m, e := scanMessage(rows); e == nil {
			out = append(out, m)
		}
	}
	return out, rows.Err()
}

func (s *Store) ListMessages(chatID, beforeID int64, limit int, since int64) ([]*Message, error) {
	q := `SELECT ` + msgCols + ` FROM messages WHERE chat_id=? AND created_at>? AND COALESCE(deleted,0)=0`
	args := []interface{}{chatID, since}
	if beforeID > 0 {
		q += ` AND id<?`
		args = append(args, beforeID)
	}
	q += ` ORDER BY id DESC LIMIT ?`
	args = append(args, limit)

	rows, err := s.db.Query(q, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []*Message
	for rows.Next() {
		m, err := scanMessage(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, m)
	}
	// 返回时按时间正序
	for i, j := 0, len(out)-1; i < j; i, j = i+1, j-1 {
		out[i], out[j] = out[j], out[i]
	}
	return out, rows.Err()
}

// 会话里的附件清单：只挑带附件的消息，按时间倒序
func (s *Store) ListChatMedia(chatID int64, typ string, beforeID int64, limit int, since int64) ([]*Message, error) {
	q := `SELECT ` + msgCols + ` FROM messages
		WHERE chat_id=? AND created_at>? AND COALESCE(deleted,0)=0 AND type=?`
	args := []interface{}{chatID, since, typ}
	if beforeID > 0 {
		q += ` AND id<?`
		args = append(args, beforeID)
	}
	q += ` ORDER BY id DESC LIMIT ?`
	args = append(args, limit)

	rows, err := s.db.Query(q, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []*Message
	for rows.Next() {
		m, err := scanMessage(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, m)
	}
	return out, rows.Err()
}

func (s *Store) SetLastRead(chatID, userID, msgID int64) error {
	_, err := s.db.Exec(`UPDATE chat_members SET last_read_id=MAX(last_read_id,?) WHERE chat_id=? AND user_id=?`,
		msgID, chatID, userID)
	return err
}

func (s *Store) LastReadOf(chatID, userID int64) int64 {
	var v int64
	_ = s.db.QueryRow(`SELECT last_read_id FROM chat_members WHERE chat_id=? AND user_id=?`, chatID, userID).Scan(&v)
	return v
}

// 会话内其他人（对方）的最大已读位置，用于展示"已读"
func (s *Store) PeerLastRead(chatID, me int64) int64 {
	var v int64
	_ = s.db.QueryRow(`SELECT COALESCE(MAX(last_read_id),0) FROM chat_members WHERE chat_id=? AND user_id<>?`,
		chatID, me).Scan(&v)
	return v
}

func (s *Store) MessageExists(id int64) bool {
	var n int
	_ = s.db.QueryRow(`SELECT COUNT(1) FROM messages WHERE id=?`, id).Scan(&n)
	return n > 0
}

// 跟这个用户有私聊关系的所有人，通知类事件用
func (s *Store) ChatPeerIDs(userID int64) []int64 {
	rows, err := s.db.Query(`SELECT DISTINCT b.user_id
		FROM chat_members a
		JOIN chat_members b ON a.chat_id = b.chat_id AND b.user_id <> a.user_id
		JOIN chats c ON c.id = a.chat_id AND c.type = 'direct'
		WHERE a.user_id = ?`, userID)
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
