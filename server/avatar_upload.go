package main

import (
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

// 头像单独存在服务器本地磁盘，不进对象存储：换一次就是一张小图，稳当
func (s *Server) handleUploadAvatar(w http.ResponseWriter, r *http.Request, me int64) {
	// 头像也是图片，走对象存储直传（客户端会先 presign 再回传 media_id）
	if objFor("image") != nil {
		fail(w, 409, "头像请走对象存储直传")
		return
	}

	r.Body = http.MaxBytesReader(w, r.Body, 8<<20)
	if err := r.ParseMultipartForm(4 << 20); err != nil {
		fail(w, 413, "图片太大，头像不超过 8MB")
		return
	}
	file, header, err := r.FormFile("file")
	if err != nil {
		fail(w, 400, "没有收到图片")
		return
	}
	defer file.Close()

	ext := strings.ToLower(filepath.Ext(header.Filename))
	switch ext {
	case ".jpg", ".jpeg", ".png", ".webp", ".heic", ".gif":
	default:
		fail(w, 415, "头像只能用 jpg、png、webp 这几种图")
		return
	}

	dir := filepath.Join(s.uploadDir, "avatars")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		fail(w, 500, "存不下，检查磁盘权限")
		return
	}
	name := "avatars/" + strconv.FormatInt(me, 10) + ext
	full := filepath.Join(s.uploadDir, filepath.FromSlash(name))
	tmp := full + ".tmp"
	out, err := os.Create(tmp)
	if err != nil {
		fail(w, 500, "存不下，检查磁盘权限")
		return
	}
	if _, err := io.Copy(out, file); err != nil {
		out.Close()
		os.Remove(tmp)
		fail(w, 500, "保存失败")
		return
	}
	out.Close()
	if err := os.Rename(tmp, full); err != nil {
		os.Remove(tmp)
		fail(w, 500, "保存失败")
		return
	}

	// 换格式时把旧文件顺手清了
	if old, err := s.store.GetUserByID(me); err == nil && old.Avatar != "" && old.Avatar != name {
		if strings.HasPrefix(old.Avatar, "avatars/") {
			_ = os.Remove(filepath.Join(s.uploadDir, filepath.FromSlash(old.Avatar)))
		}
	}

	if _, err := s.store.db.Exec(`UPDATE users SET avatar=? WHERE id=?`, name, me); err != nil {
		fail(w, 500, "保存失败")
		return
	}
	u, err := s.store.GetUserByID(me)
	if err != nil {
		fail(w, 500, "读取失败")
		return
	}
	s.hub.BroadcastProfile(me, u.Nickname, avatarPath(me, u.Avatar))
	ok(w, map[string]interface{}{"user": u})
}
