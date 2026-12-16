package main

import (
	"encoding/json"
	"log"
	"net/http"
	"strconv"
)

// 管理端的数据删除能力：删单条消息、删整个会话、清空附件文件。
// 都是真删：数据库记录删掉，磁盘或对象存储里的文件也删掉。

// 某个会话下的全部附件
func (s *Store) MediaByChat(chatID int64) ([]*MediaFile, error) {
	rows, err := s.db.Query(`SELECT id,path,storage,kind,size,uploader_id,chat_id,message_id,
		created_at,delivered_at,deleted_at FROM media_files WHERE chat_id=?`, chatID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	return scanMediaFiles(rows)
}

// 指定消息带的附件
func (s *Store) MediaByMessage(messageID int64) ([]*MediaFile, error) {
	rows, err := s.db.Query(`SELECT id,path,storage,kind,size,uploader_id,chat_id,message_id,
		created_at,delivered_at,deleted_at FROM media_files WHERE message_id=?`, messageID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	return scanMediaFiles(rows)
}

// 数据库里认得的全部对象键（附件 + 头像），用来跟桶里的实际对象对账
func (s *Store) AllMediaPaths() (map[string]struct{}, error) {
	out := make(map[string]struct{}, 512)
	rows, err := s.db.Query(`SELECT path FROM media_files WHERE path<>''`)
	if err != nil {
		return out, err
	}
	for rows.Next() {
		var p string
		if err := rows.Scan(&p); err == nil && p != "" {
			out[p] = struct{}{}
		}
	}
	rows.Close()

	av, err := s.db.Query(`SELECT avatar FROM users WHERE avatar<>''`)
	if err != nil {
		return out, nil
	}
	defer av.Close()
	for av.Next() {
		var p string
		if err := av.Scan(&p); err == nil && p != "" {
			out[p] = struct{}{}
		}
	}
	return out, nil
}

// 当前还在用的头像对象键（每个用户只认他现在这一张）
func (s *Store) AvatarPaths() (map[string]struct{}, error) {
	out := make(map[string]struct{}, 64)
	rows, err := s.db.Query(`SELECT avatar FROM users WHERE avatar<>''`)
	if err != nil {
		return out, err
	}
	defer rows.Close()
	for rows.Next() {
		var p string
		if err := rows.Scan(&p); err == nil && p != "" {
			out[p] = struct{}{}
		}
	}
	return out, rows.Err()
}

// 所有还没被删的附件
func (s *Store) AllMediaFiles() ([]*MediaFile, error) {
	rows, err := s.db.Query(`SELECT id,path,storage,kind,size,uploader_id,chat_id,message_id,
		created_at,delivered_at,deleted_at FROM media_files WHERE deleted_at=0`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	return scanMediaFiles(rows)
}

func scanMediaFiles(rows interface {
	Next() bool
	Scan(...interface{}) error
}) ([]*MediaFile, error) {
	var out []*MediaFile
	for rows.Next() {
		m := &MediaFile{}
		if err := rows.Scan(&m.ID, &m.Path, &m.Storage, &m.Kind, &m.Size,
			&m.UploaderID, &m.ChatID, &m.MessageID, &m.CreatedAt, &m.DeliveredAt, &m.DeletedAt); err != nil {
			return nil, err
		}
		out = append(out, m)
	}
	return out, nil
}

// 硬删消息（不是标记删除），顺手清掉它带的附件
func (s *Server) purgeMessage(id int64) (int, int) {
	files, _ := s.store.MediaByMessage(id)
	for _, f := range files {
		s.removeMediaFile(f)
	}
	res, err := s.store.db.Exec(`DELETE FROM messages WHERE id=?`, id)
	if err != nil {
		return 0, len(files)
	}
	n, _ := res.RowsAffected()
	return int(n), len(files)
}

// 删单条消息
func (s *Server) handleAdminDeleteMessage(w http.ResponseWriter, r *http.Request) {
	var req struct {
		MessageID int64 `json:"message_id"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil || req.MessageID == 0 {
		fail(w, 400, "缺少 message_id")
		return
	}
	msgs, files := s.purgeMessage(req.MessageID)
	s.store.AddCleanupLog("manual", "message:"+itoa64(req.MessageID), 0, int64(msgs), 0, 0)
	ok(w, map[string]interface{}{"deleted_messages": msgs, "deleted_files": files})
}

// 删整个会话：消息、附件、成员、会话本身
func (s *Server) handleAdminPurgeChat(w http.ResponseWriter, r *http.Request) {
	var req struct {
		ChatID int64 `json:"chat_id"`
		Vacuum bool  `json:"vacuum"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil || req.ChatID == 0 {
		fail(w, 400, "缺少 chat_id")
		return
	}
	before := s.store.DBSize()

	files, _ := s.store.MediaByChat(req.ChatID)
	for _, f := range files {
		s.removeMediaFile(f)
	}
	res, err := s.store.db.Exec(`DELETE FROM messages WHERE chat_id=?`, req.ChatID)
	if err != nil {
		fail(w, 500, "删除消息失败："+err.Error())
		return
	}
	msgs, _ := res.RowsAffected()
	_, _ = s.store.db.Exec(`DELETE FROM chat_members WHERE chat_id=?`, req.ChatID)
	_, _ = s.store.db.Exec(`DELETE FROM chats WHERE id=?`, req.ChatID)

	var after int64
	if req.Vacuum {
		after = s.store.Compact()
	} else {
		_ = s.store.Checkpoint()
		after = s.store.DBSize()
	}
	freed := before - after
	if freed < 0 {
		freed = 0
	}
	s.store.AddCleanupLog("manual", "chat:"+itoa64(req.ChatID), 0, msgs, 1, freed)
	ok(w, map[string]interface{}{
		"deleted_messages": msgs,
		"deleted_files":    len(files),
		"freed_bytes":      freed,
		"db_bytes":         after,
	})
}

// 清附件：scope=all 删全部，orphan 只删没挂消息的（或消息已不存在的）
func (s *Server) handleAdminPurgeMedia(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Scope  string `json:"scope"`
		Vacuum bool   `json:"vacuum"`
	}
	_ = json.NewDecoder(r.Body).Decode(&req)
	if req.Scope == "" {
		req.Scope = "orphan"
	}
	all, err := s.store.AllMediaFiles()
	if err != nil {
		fail(w, 500, "读取附件列表失败")
		return
	}
	// 头像不是附件：走对象存储时它也记在 media_files 里（没挂消息、没投递时间），
	// 以前只有「自动过期清理」排除了头像，手动清理这两档都没有排除，
	// 一按「清理无用附件」就把所有人的头像对象删了。这里两种范围都护住头像。
	avatars, err := s.store.AvatarPaths()
	if err != nil {
		fail(w, 500, "读取头像记录失败")
		return
	}
	deleted, failed, freed := 0, 0, int64(0)
	for _, f := range all {
		if _, isAvatar := avatars[f.Path]; isAvatar {
			continue
		}
		if req.Scope != "all" {
			// 还挂在有效消息上的跳过
			if f.MessageID > 0 {
				var cnt int
				_ = s.store.db.QueryRow(`SELECT COUNT(1) FROM messages WHERE id=? AND COALESCE(deleted,0)=0`,
					f.MessageID).Scan(&cnt)
				if cnt > 0 {
					continue
				}
			} else if f.CreatedAt > 0 && f.DeliveredAt > 0 {
				continue
			}
		}
		size := f.Size
		// 桶里那个对象没删掉就别动记录，留着下次重试，
		// 否则记录一删就再也没人知道桶里还挂着个文件
		if !s.removeMediaFile(f) {
			failed++
			continue
		}
		_, _ = s.store.db.Exec(`DELETE FROM media_files WHERE id=?`, f.ID)
		deleted++
		freed += size
	}
	if deleted > 0 {
		_ = s.store.Checkpoint()
	}
	log.Printf("[管理端] 清理附件 %d 个，释放 %d 字节，失败保留 %d 个", deleted, freed, failed)
	s.store.AddCleanupLog("manual", "media:"+req.Scope, 0, 0, 0, freed)
	ok(w, map[string]interface{}{
		"deleted_files": deleted,
		"failed_files":  failed,
		"freed_bytes":   freed,
	})
}

func itoa64(n int64) string { return strconv.FormatInt(n, 10) }
