package main

import (
	"errors"
	"io"
	"net/http"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// 个人资料：昵称随时改，用户名一年只能改一次，头像换图即可。

func (s *Store) profileMigrate() error {
	_, err := s.db.Exec(`ALTER TABLE users ADD COLUMN username_changed_at INTEGER NOT NULL DEFAULT 0`)
	// 资料卡的年龄段、地区、性别：老库逐列补，已经有的跳过
	for _, q := range []string{
		`ALTER TABLE users ADD COLUMN age INTEGER NOT NULL DEFAULT 0`,
		`ALTER TABLE users ADD COLUMN region TEXT NOT NULL DEFAULT ''`,
		`ALTER TABLE users ADD COLUMN gender TEXT NOT NULL DEFAULT ''`,
	} {
		if _, e := s.db.Exec(q); e != nil && !strings.Contains(e.Error(), "duplicate column") {
			return e
		}
	}
	if err != nil && !strings.Contains(err.Error(), "duplicate column") {
		return err
	}
	return nil
}

// 改昵称、换头像
func (s *Server) handleUpdateProfile(w http.ResponseWriter, r *http.Request, me int64) {
	var req struct {
		Nickname      string `json:"nickname"`
		AvatarMediaID int64  `json:"avatar_media_id"`
		ClearAvatar   bool   `json:"clear_avatar"`
		// 资料补充信息：不传就保持原样，传空表示清空
		Age       *int    `json:"age"`
		Region    *string `json:"region"`
		Gender    *string `json:"gender"`
		// 拍一拍后缀：对方双击头像时显示「拍了拍我的___」，空着就是默认
		PokeSuffix *string `json:"poke_suffix"`
	}
	if err := decodeJSON(r, &req); err != nil {
		fail(w, 400, "参数不对")
		return
	}

	if n := strings.TrimSpace(req.Nickname); n != "" {
		if len([]rune(n)) > 20 {
			fail(w, 400, "昵称太长")
			return
		}
		if _, err := s.store.db.Exec(`UPDATE users SET nickname=? WHERE id=?`, n, me); err != nil {
			fail(w, 500, "保存失败")
			return
		}
	}

	if req.ClearAvatar {
		_, _ = s.store.db.Exec(`UPDATE users SET avatar='' WHERE id=?`, me)
	} else if req.AvatarMediaID > 0 {
		// 头像也用对象存储，这里只记下对象键
		f, err := s.store.GetMediaFile(req.AvatarMediaID)
		if err != nil || f.UploaderID != me {
			fail(w, 400, "头像上传失败，请重试")
			return
		}
		if _, err := s.store.db.Exec(`UPDATE users SET avatar=? WHERE id=?`, f.Path, me); err != nil {
			fail(w, 500, "保存失败")
			return
		}
	}

	if req.Age != nil {
		age := *req.Age
		if age < 0 || age > 120 {
			fail(w, 400, "年龄填 1 到 120 之间")
			return
		}
		if _, err := s.store.db.Exec(`UPDATE users SET age=? WHERE id=?`, age, me); err != nil {
			fail(w, 500, "保存失败")
			return
		}
	}
	if req.Gender != nil {
		g := strings.TrimSpace(*req.Gender)
		if g != "" && g != "male" && g != "female" && g != "secret" {
			fail(w, 400, "性别只能是 male / female / secret")
			return
		}
		if _, err := s.store.db.Exec(`UPDATE users SET gender=? WHERE id=?`, g, me); err != nil {
			fail(w, 500, "保存失败")
			return
		}
	}
	if req.PokeSuffix != nil {
		sfx := strings.TrimSpace(*req.PokeSuffix)
		if len([]rune(sfx)) > 20 {
			fail(w, 400, "拍一拍后缀太长（20 字以内）")
			return
		}
		if _, err := s.store.db.Exec(`UPDATE users SET poke_suffix=? WHERE id=?`, sfx, me); err != nil {
			fail(w, 500, "保存失败")
			return
		}
	}
	if req.Region != nil {
		r := strings.TrimSpace(*req.Region)
		if len([]rune(r)) > 40 {
			fail(w, 400, "地区写短一点（40 字以内）")
			return
		}
		if _, err := s.store.db.Exec(`UPDATE users SET region=? WHERE id=?`, r, me); err != nil {
			fail(w, 500, "保存失败")
			return
		}
	}

	u, err := s.store.GetUserByID(me)
	if err != nil {
		fail(w, 500, "读取失败")
		return
	}
	s.hub.BroadcastProfile(me, u.Nickname, avatarPath(me, u.Avatar))
	ok(w, map[string]interface{}{"user": u})
}

// 改用户名，365 天一次
func (s *Server) handleUpdateUsername(w http.ResponseWriter, r *http.Request, me int64) {
	var req struct {
		Username string `json:"username"`
	}
	if err := decodeJSON(r, &req); err != nil {
		fail(w, 400, "参数不对")
		return
	}
	name := strings.TrimSpace(req.Username)
	if !usernameRe.MatchString(name) {
		fail(w, 400, "用户名只能用字母、数字、下划线，3 到 20 位")
		return
	}

	var changedAt int64
	_ = s.store.db.QueryRow(`SELECT username_changed_at FROM users WHERE id=?`, me).Scan(&changedAt)
	if changedAt > 0 {
		next := changedAt + 365*24*3600*1000
		if nowMS() < next {
			days := (next - nowMS()) / (24 * 3600 * 1000)
			fail(w, 400, "用户名一年只能改一次，还要等 "+itoa(int(days)+1)+" 天")
			return
		}
	}

	var exist int
	_ = s.store.db.QueryRow(`SELECT COUNT(*) FROM users WHERE username=? AND id<>?`, name, me).Scan(&exist)
	if exist > 0 {
		fail(w, 400, "这个用户名已经有人用了")
		return
	}

	if _, err := s.store.db.Exec(`UPDATE users SET username=?, username_changed_at=? WHERE id=?`,
		name, nowMS(), me); err != nil {
		fail(w, 500, "保存失败")
		return
	}
	u, _ := s.store.GetUserByID(me)
	ok(w, map[string]interface{}{"user": u})
}

// 头像地址：对外只暴露一个转发地址，真正的对象键不外泄
func avatarPath(userID int64, key string) string {
	if key == "" {
		return ""
	}
	return "/api/v1/avatar/" + itoa(int(userID))
}

func (s *Server) handleAvatar(w http.ResponseWriter, r *http.Request) {
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil || id <= 0 {
		fail(w, 404, "没有")
		return
	}
	u, err := s.store.GetUserByID(id)
	if err != nil || u.Avatar == "" {
		fail(w, 404, "没有")
		return
	}
	w.Header().Set("Cache-Control", "no-cache")
	// 头像存在本机就直接给，不走对象存储
	if strings.HasPrefix(u.Avatar, "avatars/") {
		http.ServeFile(w, r, filepath.Join(s.uploadDir, filepath.FromSlash(u.Avatar)))
		return
	}
	if st := objFor("image"); st != nil {
		// 服务端替客户端去对象存储取图再转发，客户端只管最简单的 GET
		req, err := http.NewRequest("GET", st.DownloadURL(u.Avatar, 10*time.Minute), nil)
		if err == nil {
			resp, e2 := (&http.Client{Timeout: 8 * time.Second}).Do(req)
			if e2 == nil {
				defer resp.Body.Close()
				if resp.StatusCode == http.StatusOK {
					if ct := resp.Header.Get("Content-Type"); ct != "" {
						w.Header().Set("Content-Type", ct)
					}
					_, _ = io.Copy(w, resp.Body)
					return
				}
			}
		}
		// 取不到就直接回源本地，至少别白屏
	}
	http.ServeFile(w, r, s.uploadDir+"/"+u.Avatar)
}

var errNoUser = errors.New("用户不存在")

// 管理员改任何人的资料，不受一年限制
func (s *Server) handleAdminUpdateUser(w http.ResponseWriter, r *http.Request) {
	var req struct {
		ID       int64  `json:"id"`
		Nickname string `json:"nickname"`
		Username string `json:"username"`
		Password string `json:"password"`
	}
	if err := decodeJSON(r, &req); err != nil || req.ID <= 0 {
		fail(w, 400, "参数不对")
		return
	}
	if _, err := s.store.GetUserByID(req.ID); err != nil {
		fail(w, 404, "用户不存在")
		return
	}
	if n := strings.TrimSpace(req.Nickname); n != "" {
		if _, err := s.store.db.Exec(`UPDATE users SET nickname=? WHERE id=?`, n, req.ID); err != nil {
			fail(w, 500, "改昵称失败")
			return
		}
	}
	if u := strings.TrimSpace(req.Username); u != "" {
		if !usernameRe.MatchString(u) {
			fail(w, 400, "用户名只能用字母、数字、下划线，3 到 32 位")
			return
		}
		var exist int
		_ = s.store.db.QueryRow(`SELECT COUNT(*) FROM users WHERE username=? AND id<>?`, u, req.ID).Scan(&exist)
		if exist > 0 {
			fail(w, 409, "这个用户名已被占用")
			return
		}
		if _, err := s.store.db.Exec(`UPDATE users SET username=?, username_changed_at=? WHERE id=?`, u, nowMS(), req.ID); err != nil {
			fail(w, 500, "改用户名失败")
			return
		}
	}
	if p := req.Password; len([]rune(p)) >= 6 {
		hash, err := hashPassword(p)
		if err != nil {
			fail(w, 500, "密码处理失败")
			return
		}
		if _, err := s.store.db.Exec(`UPDATE users SET password_hash=? WHERE id=?`, hash, req.ID); err != nil {
			fail(w, 500, "改密码失败")
			return
		}
	}
	ok(w, map[string]interface{}{"ok": true})
}

// 改自己的密码：绑了邮箱就验邮箱验证码，没绑的老账号退回验旧密码
func (s *Server) handleChangePassword(w http.ResponseWriter, r *http.Request, me int64) {
	var req struct {
		Old string `json:"old_password"`
		New string `json:"new_password"`
		Code string `json:"code"`
	}
	if err := decode(r, &req); err != nil {
		fail(w, 400, "参数不对")
		return
	}
	if len([]rune(req.New)) < 6 {
		fail(w, 400, "新密码至少 6 位")
		return
	}
	email, verified, _ := s.store.UserEmail(me)
	if verified && email != "" {
		if !s.checkCode(email, "password", strings.TrimSpace(req.Code)) {
			fail(w, 401, "邮箱验证码不对或已过期")
			return
		}
	} else {
		var hash string
		if err := s.store.db.QueryRow(`SELECT password_hash FROM users WHERE id=?`, me).Scan(&hash); err != nil {
			fail(w, 500, "读取失败")
			return
		}
		if !checkPassword(hash, req.Old) {
			fail(w, 400, "旧密码不对")
			return
		}
	}
	nh, err := hashPassword(req.New)
	if err != nil {
		fail(w, 500, "密码处理失败")
		return
	}
	if _, err := s.store.db.Exec(`UPDATE users SET password_hash=? WHERE id=?`, nh, me); err != nil {
		fail(w, 500, "保存失败")
		return
	}
	ok(w, map[string]interface{}{"ok": true})
}
