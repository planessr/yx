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
func (s *Server) handleUpload(w http.ResponseWriter, r *http.Request, me int64) {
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
		// 自托管带宽有限，视频会把服务端压垮，服务端直接拒收
		fail(w, 415, "暂不支持发送视频")
		return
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

	rel := fmt.Sprintf("%s/%s", month, name)
	id, err := s.store.CreateMediaFile(rel, "local", kind, written, me)
	if err != nil {
		_ = os.Remove(dst)
		fail(w, 500, "登记文件失败")
		return
	}
	log.Printf("[上传] #%d %s %d 字节 -> %s", id, kind, written, rel)

	// 只回编号，不暴露真实路径；下载一律走 /api/v1/media/{id}
	ok(w, map[string]interface{}{
		"id":   id,
		"type": kind,
		"size": written,
	})
}
