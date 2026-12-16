package main

import "log"

// 一条会话有没有挂萤火虫（有过互动或领养记录都会在 pets 表里留一行）
func (s *Store) HasPet(chatID int64) bool {
	var n int
	_ = s.db.QueryRow(`SELECT COUNT(1) FROM pets WHERE chat_id=?`, chatID).Scan(&n)
	return n > 0
}

// 彻底删掉一条会话：消息、附件记录、对象存储里的对象，一个都不留。
// 对象删不掉时保留那条记录，交给后台的孤儿清理再试，避免「记录没了、桶里还占着」。
// 但挂着萤火虫的会话只清内容、不删会话本身（改成双方隐藏）：
// 萤火虫按会话 ID 存，会话行一删，重新开聊是新 ID，萤火虫就找不回来了。
// 返回的 kept 表示会话行被保留下来（护住了萤火虫）。
func (s *Server) purgeChat(chatID int64) (msgs int, files int, kept bool) {
	rows, err := s.store.db.Query(`SELECT id,path,storage,kind,size,uploader_id,chat_id,message_id,
		created_at,delivered_at,deleted_at FROM media_files
		WHERE chat_id=? OR message_id IN (SELECT id FROM messages WHERE chat_id=?)`,
		chatID, chatID)
	if err != nil {
		log.Printf("[删除会话] 查附件失败 #%d：%v", chatID, err)
	} else {
		list, _ := scanMediaFiles(rows)
		rows.Close()
		for _, f := range list {
			if !s.removeMediaFile(f) {
				continue
			}
			_, _ = s.store.db.Exec(`DELETE FROM media_files WHERE id=?`, f.ID)
			files++
		}
	}

	if res, err := s.store.db.Exec(`DELETE FROM messages WHERE chat_id=?`, chatID); err == nil {
		n, _ := res.RowsAffected()
		msgs = int(n)
	}
	if s.store.HasPet(chatID) {
		// 留着会话和成员，只把它从双方列表里藏起来；再发消息会自动重新出现，
		// 重新加好友开聊也会复用这个 chat_id，萤火虫原样还在
		now := nowMS()
		_, _ = s.store.db.Exec(`UPDATE chat_members SET cleared_at=?, hidden_at=? WHERE chat_id=?`, now, now, chatID)
		log.Printf("[删除会话] #%d：消息 %d 条、附件 %d 个，会话保留（萤火虫还在）", chatID, msgs, files)
		return msgs, files, true
	}
	_, _ = s.store.db.Exec(`DELETE FROM chat_members WHERE chat_id=?`, chatID)
	_, _ = s.store.db.Exec(`DELETE FROM chats WHERE id=?`, chatID)
	log.Printf("[删除会话] #%d：消息 %d 条、附件 %d 个，会话已移除", chatID, msgs, files)
	return msgs, files, false
}

// 重新登录时，把「萤讯团队」这类公告频道重新放回列表：
// 只退出 App 不会触发这里，只有真的重新登录才会。
func (s *Store) ShowBroadcastChats(userID int64) {
	// 先把频道和成员补回来：万一库被清过、频道被删过，
	// 这里会把「萤讯团队」重新建出来并把这个人拉回去，登录后就能看见。
	s.JoinBroadcast(userID)
	_, _ = s.db.Exec(`UPDATE chat_members SET hidden_at=0
		WHERE user_id=? AND chat_id IN (SELECT id FROM chats WHERE type='broadcast')`, userID)
}
