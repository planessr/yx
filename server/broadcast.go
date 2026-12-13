package main

import (
	"database/sql"
	"log"
)

// 系统频道「萤讯团队」：所有用户都看得见，只有管理员能发言。
// 普通用户只能读，删掉也只是从自己列表里收起来，消息一条不动，
// 管理员下次发东西时整段历史还在。
const broadcastTitle = "萤讯团队"

// 保证频道存在，返回它的 id
func (s *Store) EnsureBroadcastChat() (int64, error) {
	var id int64
	err := s.db.QueryRow(`SELECT id FROM chats WHERE type='broadcast' ORDER BY id LIMIT 1`).Scan(&id)
	if err == nil {
		return id, nil
	}
	if err != sql.ErrNoRows {
		return 0, err
	}
	ts := nowMS()
	res, err := s.db.Exec(`INSERT INTO chats(type,created_at,updated_at) VALUES('broadcast',?,?)`, ts, ts)
	if err != nil {
		return 0, err
	}
	return res.LastInsertId()
}

// 把一个人加进频道（新注册时调用）
func (s *Store) JoinBroadcast(userID int64) {
	id, err := s.EnsureBroadcastChat()
	if err != nil {
		log.Printf("[团队] 建立频道失败：%v", err)
		return
	}
	if _, err := s.db.Exec(`INSERT OR IGNORE INTO chat_members(chat_id,user_id,joined_at) VALUES(?,?,?)`,
		id, userID, nowMS()); err != nil {
		log.Printf("[团队] 拉用户 %d 进频道失败：%v", userID, err)
	}
}

// 启动时把已有用户全部补齐（老库升级上来的人也得看见）
func (s *Store) JoinBroadcastAll() {
	id, err := s.EnsureBroadcastChat()
	if err != nil {
		log.Printf("[团队] 建立频道失败：%v", err)
		return
	}
	rows, err := s.db.Query(`SELECT id FROM users`)
	if err != nil {
		return
	}
	var ids []int64
	for rows.Next() {
		var v int64
		if rows.Scan(&v) == nil {
			ids = append(ids, v)
		}
	}
	rows.Close()
	ts := nowMS()
	n := 0
	for _, v := range ids {
		r, err := s.db.Exec(`INSERT OR IGNORE INTO chat_members(chat_id,user_id,joined_at) VALUES(?,?,?)`, id, v, ts)
		if err == nil {
			if c, _ := r.RowsAffected(); c > 0 {
				n++
			}
		}
	}
	if n > 0 {
		log.Printf("[团队] 频道 #%d 已补齐 %d 位用户", id, n)
	}
}

func (s *Store) IsBroadcastChat(chatID int64) bool {
	var typ string
	if err := s.db.QueryRow(`SELECT type FROM chats WHERE id=?`, chatID).Scan(&typ); err != nil {
		return false
	}
	return typ == "broadcast"
}

func (s *Store) IsAdminUser(userID int64) bool {
	var n int
	_ = s.db.QueryRow(`SELECT COALESCE(is_admin,0) FROM users WHERE id=?`, userID).Scan(&n)
	return n == 1
}

// 只从自己的列表里收起来，消息和别人的视图都不动
func (s *Store) HideChat(chatID, userID int64) error {
	_, err := s.db.Exec(`UPDATE chat_members SET hidden_at=? WHERE chat_id=? AND user_id=?`,
		nowMS(), chatID, userID)
	return err
}
