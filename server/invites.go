package main

import (
	"crypto/rand"
	"encoding/hex"
	"errors"
	"net/http"
	"time"
)

// 邀请码：注册必须填，由管理员在后台生成。

func (s *Store) inviteMigrate() error {
	_, err := s.db.Exec(`CREATE TABLE IF NOT EXISTS invites(
		id INTEGER PRIMARY KEY AUTOINCREMENT,
		code TEXT NOT NULL UNIQUE,
		created_by INTEGER NOT NULL,
		max_uses INTEGER NOT NULL DEFAULT 1,
		used INTEGER NOT NULL DEFAULT 0,
		expires_at INTEGER NOT NULL DEFAULT 0,
		note TEXT NOT NULL DEFAULT '',
		created_at INTEGER NOT NULL
	)`)
	if err != nil {
		return err
	}
	_, err = s.db.Exec(`CREATE INDEX IF NOT EXISTS idx_invites_code ON invites(code)`)
	return err
}

// 随机码，去掉容易看错的 0/O/1/I
func newInviteCode() string {
	const charset = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
	b := make([]byte, 8)
	if _, err := rand.Read(b); err != nil {
		return hex.EncodeToString([]byte(time.Now().String()))[:8]
	}
	out := make([]byte, 8)
	for i := range b {
		out[i] = charset[int(b[i])%len(charset)]
	}
	return string(out)
}

func (s *Store) CreateInvite(createdBy int64, maxUses int64, days int, note string) (string, error) {
	if maxUses <= 0 {
		maxUses = 1
	}
	code := newInviteCode()
	expires := int64(0)
	if days > 0 {
		expires = nowMS() + int64(days)*24*3600*1000
	}
	_, err := s.db.Exec(`INSERT INTO invites(code,created_by,max_uses,used,expires_at,note,created_at)
		VALUES(?,?,?,0,?,?,?)`, code, createdBy, maxUses, expires, note, nowMS())
	return code, err
}

type Invite struct {
	ID        int64  `json:"id"`
	Code      string `json:"code"`
	CreatedBy int64  `json:"created_by"`
	MaxUses   int64  `json:"max_uses"`
	Used      int64  `json:"used"`
	ExpiresAt int64  `json:"expires_at"`
	Note      string `json:"note"`
	CreatedAt int64  `json:"created_at"`
}

func (s *Store) ListInvites() ([]*Invite, error) {
	rows, err := s.db.Query(`SELECT id,code,created_by,max_uses,used,expires_at,note,created_at
		FROM invites ORDER BY id DESC LIMIT 200`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []*Invite
	for rows.Next() {
		it := &Invite{}
		if err := rows.Scan(&it.ID, &it.Code, &it.CreatedBy, &it.MaxUses, &it.Used,
			&it.ExpiresAt, &it.Note, &it.CreatedAt); err == nil {
			out = append(out, it)
		}
	}
	return out, nil
}

func (s *Store) DeleteInvite(id int64) error {
	_, err := s.db.Exec(`DELETE FROM invites WHERE id=?`, id)
	return err
}

// 用掉一次，成功返回 nil
func (s *Store) ConsumeInvite(code string) error {
	code = normalizeCode(code)
	if code == "" {
		return errors.New("请填写邀请码")
	}
	var id, maxUses, used, expires int64
	err := s.db.QueryRow(`SELECT id,max_uses,used,expires_at FROM invites WHERE code=?`, code).
		Scan(&id, &maxUses, &used, &expires)
	if err != nil {
		return errors.New("邀请码无效")
	}
	if expires > 0 && nowMS() > expires {
		return errors.New("邀请码已过期")
	}
	if used >= maxUses {
		return errors.New("邀请码已用完")
	}
	res, err := s.db.Exec(`UPDATE invites SET used=used+1 WHERE id=? AND used<max_uses`, id)
	if err != nil {
		return errors.New("邀请码不可用")
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return errors.New("邀请码已用完")
	}
	return nil
}

func normalizeCode(s string) string {
	out := make([]rune, 0, len(s))
	for _, r := range s {
		if r == ' ' || r == '-' || r == '\t' {
			continue
		}
		if r >= 'a' && r <= 'z' {
			r = r - 'a' + 'A'
		}
		out = append(out, r)
	}
	return string(out)
}

// ---------- 后台接口 ----------

func (s *Server) handleAdminInvites(w http.ResponseWriter, r *http.Request) {
	list, err := s.store.ListInvites()
	if err != nil {
		fail(w, 500, "查询失败")
		return
	}
	ok(w, map[string]interface{}{"invites": list})
}

func (s *Server) handleAdminCreateInvite(w http.ResponseWriter, r *http.Request) {
	var req struct {
		MaxUses int64  `json:"max_uses"`
		Days    int    `json:"days"`
		Note    string `json:"note"`
		Count   int    `json:"count"`
	}
	_ = decodeJSON(r, &req)
	if req.Count <= 0 {
		req.Count = 1
	}
	if req.Count > 50 {
		req.Count = 50
	}
	var codes []string
	for i := 0; i < req.Count; i++ {
		c, err := s.store.CreateInvite(1, req.MaxUses, req.Days, req.Note)
		if err != nil {
			continue
		}
		codes = append(codes, c)
	}
	ok(w, map[string]interface{}{"codes": codes})
}

func (s *Server) handleAdminDeleteInvite(w http.ResponseWriter, r *http.Request) {
	var req struct {
		ID int64 `json:"id"`
	}
	_ = decodeJSON(r, &req)
	if err := s.store.DeleteInvite(req.ID); err != nil {
		fail(w, 500, "删除失败")
		return
	}
	ok(w, map[string]interface{}{"ok": true})
}
