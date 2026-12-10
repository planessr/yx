package main

import (
	"crypto/rand"
	"encoding/hex"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"
)

const (
	// 单张图片上限
	maxImageBytes = 20 << 20 // 20MB
	// 单个视频上限
	maxVideoBytes = 200 << 20 // 200MB
)

// 允许的扩展名，其它一律拒绝，避免传上来奇怪的东西
var allowExt = map[string]string{
	".jpg":  "image",
	".jpeg": "image",
	".png":  "image",
	".gif":  "image",
	".webp": "image",
	".heic": "image",
	".mp4":  "video",
	".mov":  "video",
	".m4v":  "video",
	".webm": "video",
	".3gp":  "video",
}

// 上传文件：POST /api/v1/upload  (multipart/form-data，字段名 file)
func (s *Server) handleUpload(w http.ResponseWriter, r *http.Request) {
	// 先卡住总大小，超出直接断开，不落盘
	r.Body = http.MaxBytesReader(w, r.Body, maxVideoBytes+1<<20)

	if err := r.ParseMultipartForm(8 << 20); err != nil {
		fail(w, 413, "文件太大，图片不超过 20MB，视频不超过 200MB")
		return
	}
	file, header, err := r.FormFile("file")
	if err != nil {
		fail(w, 400, "没有收到文件")
		return
	}
	defer file.Close()

	ext := strings.ToLower(filepath.Ext(header.Filename))
	kind, okExt := allowExt[ext]
	if !okExt {
		fail(w, 415, "不支持这种文件格式："+ext)
		return
	}

	limit := int64(maxImageBytes)
	if kind == "video" {
		limit = maxVideoBytes
	}
	if header.Size > limit {
		if kind == "video" {
			fail(w, 413, "视频不能超过 200MB")
		} else {
			fail(w, 413, "图片不能超过 20MB")
		}
		return
	}

	// 按月份分目录，避免单目录文件过多
	month := time.Now().Format("2006-01")
	dir := filepath.Join(s.uploadDir, month)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		fail(w, 500, "创建存储目录失败")
		return
	}

	// 随机文件名，防止别人猜地址
	buf := make([]byte, 16)
	_, _ = rand.Read(buf)
	name := hex.EncodeToString(buf) + ext
	dst := filepath.Join(dir, name)

	out, err := os.Create(dst)
	if err != nil {
		fail(w, 500, "保存文件失败")
		return
	}
	written, err := io.Copy(out, io.LimitReader(file, limit+1))
	closeErr := out.Close()
	if err != nil || closeErr != nil {
		_ = os.Remove(dst)
		fail(w, 500, "写入文件失败")
		return
	}
	if written > limit {
		_ = os.Remove(dst)
		fail(w, 413, "文件超出大小限制")
		return
	}

	url := fmt.Sprintf("/files/%s/%s", month, name)
	log.Printf("[上传] %s %d 字节 -> %s", kind, written, url)

	ok(w, map[string]interface{}{
		"url":  url,
		"type": kind,
		"size": written,
	})
}

// 静态文件：只允许读上传目录下的普通文件，不列目录
func (s *Server) handleFiles(w http.ResponseWriter, r *http.Request) {
	p := strings.TrimPrefix(r.URL.Path, "/files/")
	if p == "" || strings.HasSuffix(p, "/") {
		http.NotFound(w, r)
		return
	}
	// 挡掉 ../ 之类的穿越
	if strings.Contains(p, "..") {
		http.NotFound(w, r)
		return
	}
	full := filepath.Join(s.uploadDir, filepath.FromSlash(p))
	fi, err := os.Stat(full)
	if err != nil || fi.IsDir() {
		http.NotFound(w, r)
		return
	}

	// 长缓存：文件名是随机的，内容不会变
	w.Header().Set("Cache-Control", "public, max-age=31536000, immutable")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	http.ServeFile(w, r, full)
}