package main

// messages 表补 edited_at / deleted 两列，重复执行不报错
func (s *Store) messageMigrate() {
	_, _ = s.db.Exec(`ALTER TABLE messages ADD COLUMN edited_at INTEGER NOT NULL DEFAULT 0`)
	_, _ = s.db.Exec(`ALTER TABLE messages ADD COLUMN deleted INTEGER NOT NULL DEFAULT 0`)
}
