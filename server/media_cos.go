package main

import (
	"encoding/json"
	"log"
	"net/http"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// 手机直传流程：
//   1. POST /api/v1/media/presign  拿到一个临时上传地址
//   2. 手机自己把文件 PUT 到这个地址
//   3. POST /api/v1/media/{id}/commit 告诉服务端传完了
// 文件全程不经过本机。

type presignReq struct {
	Filename string `json:"filename"`
	Size     int64  `json:"size"`
	ChatID   int64  `json:"chat_id"`
	Role     string `json:"role"` // thumb 表示这是缩略图
}

func (s *Server) handleMediaPresign(w http.ResponseWriter, r *http.Request, me int64) {
	if obj == nil || !obj.IsOn() {
		// 没配对象存储就告诉客户端走老路子
		fail(w, 501, "未启用对象存储")
		return
	}
	var req presignReq
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		fail(w, 400, "参数不对")
		return
	}
	ext := strings.ToLower(filepath.Ext(req.Filename))
	kind, okExt := allowExt[ext]
	if !okExt {
		fail(w, 415, "不支持这种文件格式")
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
	if req.Size > limit {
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
	if req.ChatID > 0 && !s.store.IsMember(req.ChatID, me) {
		fail(w, 403, "不在这个会话里")
		return
	}

	key := cosKey(storagePrefix(), ext)
	id, err := s.store.CreateMediaFile(key, storageKind(), kind, req.Size, me, req.Role)
	if err != nil {
		fail(w, 500, "创建失败")
		return
	}

	ok(w, map[string]interface{}{
		"id":         id,
		"upload_url": obj.UploadURL(key, 15*time.Minute),
		"expires_in": 900,
	})
}

// 手机传完后回报，这里核对一下对象真的在
func (s *Server) handleMediaCommit(w http.ResponseWriter, r *http.Request, me int64) {
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil || id <= 0 {
		fail(w, 400, "参数不对")
		return
	}
	m, err := s.store.GetMediaFile(id)
	if err != nil {
		fail(w, 404, "文件不存在")
		return
	}
	if m.UploaderID != me {
		fail(w, 403, "不是你的文件")
		return
	}
	if m.Storage != "cos" && m.Storage != "s3" {
		ok(w, map[string]interface{}{"size": m.Size})
		return
	}

	size, err := objObjectSize(m.Path)
	if err != nil {
		if err == errNotUploaded {
			log.Printf("[对象存储] 文件不存在 %s", m.Path)
			fail(w, 422, "文件没有传成功")
			return
		}
		// 有些 S3 兼容服务（R2、七牛等）对预签名 HEAD 返回 403，
		// 但文件其实已经 PUT 上去了，这里不要卡住用户发消息。
		log.Printf("[对象存储] 校验不了大小，按已上传放行 %s：%v", m.Path, err)
		ok(w, map[string]interface{}{"size": m.Size})
		return
	}
	ok(w, map[string]interface{}{"size": size})
}

// 问对象存储这个文件多大，顺便确认它真存在。
// 用 GET + Range 取一个字节，比 HEAD 兼容性好：部分 S3 兼容服务不支持预签名 HEAD。
func objObjectSize(key string) (int64, error) {
	client := &http.Client{Timeout: 20 * time.Second}

	// 先试 HEAD，省流量
	if req, err := http.NewRequest("HEAD", obj.HeadURL(key, 10*time.Minute), nil); err == nil {
		if resp, e := client.Do(req); e == nil {
			resp.Body.Close()
			if resp.StatusCode == 404 {
				return 0, errNotUploaded
			}
			if resp.StatusCode == 200 {
				return resp.ContentLength, nil
			}
		}
	}

	// HEAD 被拒就走 GET
	req, err := http.NewRequest("GET", obj.DownloadURL(key, 10*time.Minute), nil)
	if err != nil {
		return 0, err
	}
	req.Header.Set("Range", "bytes=0-0")
	resp, err := client.Do(req)
	if err != nil {
		return 0, err
	}
	defer resp.Body.Close()
	if resp.StatusCode == 404 {
		return 0, errNotUploaded
	}
	if resp.StatusCode >= 300 {
		return 0, errStatus(resp.StatusCode)
	}
	// Content-Range: bytes 0-0/123456
	if cr := resp.Header.Get("Content-Range"); cr != "" {
		if i := strings.LastIndex(cr, "/"); i > 0 {
			if n, e := strconv.ParseInt(strings.TrimSpace(cr[i+1:]), 10, 64); e == nil {
				return n, nil
			}
		}
	}
	return resp.ContentLength, nil
}

type simpleErr string

func (e simpleErr) Error() string { return string(e) }

var errNotUploaded = simpleErr("对象不存在")

func errStatus(code int) simpleErr { return simpleErr("状态码 " + strconv.Itoa(code)) }
