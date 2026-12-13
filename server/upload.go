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
	maxVideoBytes = 50 << 20 // 50MB
	// 语音消息上限，60 秒的录音远用不到 8MB
	maxAudioBytes = 8 << 20
	// 普通文件上限
	maxFileBytes = 20 << 20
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
	".m4a":  "audio",
	".aac":  "audio",
	".amr":  "audio",
	".mp3":  "audio",
	".ogg":  "audio",
	".opus": "audio",
	".wav":  "audio",
	// 普通文件：只放常见文档与压缩包，别的后缀一律拒绝
	".pdf":  "file",
	".doc":  "file",
	".docx": "file",
	".xls":  "file",
	".xlsx": "file",
	".ppt":  "file",
	".pptx": "file",
	".txt":  "file",
	".md":   "file",
	".csv":  "file",
	".zip":  "file",
	".rar":  "file",
	".7z":   "file",
	".apk":  "file",
	".json": "file",
}

// 普通文件的显示名，别让用户看到一串随机数字
func isAllowedExt(ext string) bool {
	_, ok := allowExt[ext]
	return ok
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
	switch kind {
	case "video":
		limit = maxVideoBytes
	case "audio":
		limit = maxAudioBytes
	case "file":
		limit = maxFileBytes
	}
	if header.Size > limit {
		switch kind {
		case "video":
			fail(w, 413, "视频不能超过 50MB")
		case "audio":
			fail(w, 413, "语音太长")
		case "file":
			fail(w, 413, "文件不能超过 20MB")
		default:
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
	role := strings.TrimSpace(r.FormValue("role"))
	id, err := s.store.CreateMediaFile(rel, "local", kind, written, me, role)
	if err != nil {
		_ = os.Remove(dst)
		fail(w, 500, "登记文件失败")
		return
	}
	// 原文件名留着：文件消息要靠它显示"是什么文件、叫什么"
	if header.Filename != "" {
		s.store.SetMediaFileName(id, header.Filename)
	}
	log.Printf("[上传] #%d %s %d 字节 -> %s", id, kind, written, rel)

	// 只回编号，不暴露真实路径；下载一律走 /api/v1/media/{id}
	ok(w, map[string]interface{}{
		"id":   id,
		"type": kind,
		"size": written,
	})
}
