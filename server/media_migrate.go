package main

// 把还留在本机磁盘上的附件搬回对象存储。
//
// 背景：曾经有一版客户端把附件上传到了服务器自己的磁盘上，而服务器没有
// 那么大的空间。这个接口把那些文件逐个推到对象存储、改掉记录、再删本地副本，
// 搬完服务器上就只剩数据库和自己那点东西。
//
// 只在后台手动点，不自动跑：搬动是不可逆的，得让人知道自己按了它。

import (
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"
)

func (s *Server) objKind() string {
	switch obj.(type) {
	case *CosStorage:
		return "cos"
	case *S3Storage:
		return "s3"
	}
	return ""
}

func (s *Server) handleAdminMigrateMedia(w http.ResponseWriter, r *http.Request) {
	if objFor("image") == nil && objFor("file") == nil {
		fail(w, 400, "这台服务器还没配对象存储，先在「存储」里配好再搬")
		return
	}
	list, err := s.store.MediaByStorage("local")
	if err != nil {
		fail(w, 500, "查询附件失败："+err.Error())
		return
	}
	moved, failed, bytes := 0, 0, int64(0)
	client := &http.Client{Timeout: 10 * time.Minute}
	for _, m := range list {
		// 每个文件按自己的类型选桶：图片视频去 COS，文件去 S3
		st := objFor(m.Kind)
		if st == nil {
			failed++
			continue
		}
		full := filepath.Join(s.uploadDir, filepath.FromSlash(m.Path))
		f, err := os.Open(full)
		if err != nil {
			// 本地本来就没有这个文件（已经被清过），改个标记免得每次都被列出来
			_ = s.store.SetMediaStorage(m.ID, st.Kind()+"?missing")
			failed++
			continue
		}
		req, err := http.NewRequest("PUT", st.UploadURL(m.Path, 30*time.Minute), f)
		if err != nil {
			f.Close()
			failed++
			continue
		}
		req.ContentLength = m.Size
		if ct := mimeOfPath(m.Path); ct != "" {
			req.Header.Set("Content-Type", ct)
		}
		resp, err := client.Do(req)
		f.Close()
		if err != nil {
			log.Printf("[搬迁] 上传失败 #%d %s：%v", m.ID, m.Path, err)
			failed++
			continue
		}
		io.Copy(io.Discard, resp.Body)
		resp.Body.Close()
		if resp.StatusCode >= 300 {
			log.Printf("[搬迁] 对象存储返回 %d #%d %s", resp.StatusCode, m.ID, m.Path)
			failed++
			continue
		}
		if err := s.store.SetMediaStorage(m.ID, st.Kind()); err != nil {
			failed++
			continue
		}
		// 对象上已经有了，本地这份就可以删掉，把磁盘腾出来
		if err := os.Remove(full); err == nil {
			bytes += m.Size
		}
		moved++
	}
	log.Printf("[搬迁] 完成：成功 %d 个，失败 %d 个，清出 %.1f MB", moved, failed,
		float64(bytes)/1024/1024)
	ok(w, map[string]interface{}{
		"moved":  moved,
		"failed": failed,
		"freed":  bytes,
		"total":  len(list),
		"tip":    fmt.Sprintf("搬上去 %d 个，失败 %d 个，服务器腾出 %.1f MB", moved, failed, float64(bytes)/1024/1024),
	})
}

// 按扩展名给个 Content-Type，浏览器/播放器直接打开时表现正常
func mimeOfPath(path string) string {
	switch strings.ToLower(filepath.Ext(path)) {
	case ".jpg", ".jpeg":
		return "image/jpeg"
	case ".png":
		return "image/png"
	case ".gif":
		return "image/gif"
	case ".webp":
		return "image/webp"
	case ".mp4":
		return "video/mp4"
	case ".mov":
		return "video/quicktime"
	case ".m4a", ".aac":
		return "audio/mp4"
	case ".mp3":
		return "audio/mpeg"
	case ".pdf":
		return "application/pdf"
	case ".apk":
		return "application/vnd.android.package-archive"
	case ".zip":
		return "application/zip"
	}
	return ""
}