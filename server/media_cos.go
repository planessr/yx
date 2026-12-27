package main

import (
	"encoding/json"
	"fmt"
	"io"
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
	limit := s.store.UploadLimitBytes(kind)
	if req.Size > limit {
		fail(w, 413, limitMessage(kind, limit>>20))
		return
	}
	if req.ChatID > 0 && !s.store.IsMember(req.ChatID, me) {
		fail(w, 403, "不在这个会话里")
		return
	}

	// 按文件类型选桶：分桶模式下图片、视频、语音进 COS，普通文件进自建 S3
	st := objFor(kind)
	if kind == "audio" && st != nil && st.Kind() != "cos" {
		log.Printf("[存储] 语音落到了 %s：COS 没配好，退回另一个桶了", st.Kind())
	}
	if st == nil {
		// 一律不允许落到服务器磁盘：存储没配好就让用户去后台配
		fail(w, 503, "还没配置对象存储，图片和文件必须先配好存储才能发")
		return
	}
	// 腾讯云 COS 默认禁止直接下载 .apk/.ipa（DownloadForbidden），只有在 COS 上
	// 才需要把安装包改名成 xxx.apk.zip；自建 S3/MinIO 没这限制，按原名存，
	// 桶里看到的就是 yingxun.apk，链接后缀也不用改。
	keyExt := ext
	if (ext == ".apk" || ext == ".ipa") && st.Kind() == "cos" {
		keyExt = ext + ".zip"
	}
	key := cosKey(prefixOf(st), keyExt)
	id, err := s.store.CreateMediaFile(key, st.Kind(), kind, req.Size, me, req.Role)
	if err != nil {
		fail(w, 500, "创建失败")
		return
	}
	// 记下原始文件名：以后分享直链、下载都得靠它，不能只剩一串随机键名
	s.store.SetMediaFileName(id, req.Filename)

	ok(w, map[string]interface{}{
		"id":         id,
		"upload_url": st.UploadURL(key, 15*time.Minute),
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

	st := storeByKind(m.Storage)
	if st == nil {
		// 记录写着对象存储，但那个桶现在没启用：不能退回磁盘，也不能卡住发消息
		log.Printf("[对象存储] #%d 的存储 %s 已停用，按已上传放行", m.ID, m.Storage)
		ok(w, map[string]interface{}{"size": m.Size})
		return
	}
	size, err := objObjectSize(st, m.Path)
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
func objObjectSize(st ObjectStore, key string) (int64, error) {
	client := &http.Client{Timeout: 20 * time.Second}
	var headNote string

	// 先试 HEAD，省流量
	if req, err := http.NewRequest("HEAD", st.HeadURL(key, 10*time.Minute), nil); err == nil {
		if resp, e := client.Do(req); e == nil {
			resp.Body.Close()
			if resp.StatusCode == 404 {
				return 0, errNotUploaded
			}
			if resp.StatusCode == 200 {
				return resp.ContentLength, nil
			}
			headNote = fmt.Sprintf("HEAD=%d", resp.StatusCode)
		} else {
			headNote = "HEAD请求失败:" + e.Error()
		}
	}

	// HEAD 被拒就走 GET
	req, err := http.NewRequest("GET", st.DownloadURL(key, 10*time.Minute), nil)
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
		// 把对象存储/CDN 返回的原话带出来（MinIO、Cloudflare 排障全靠它）
		b, _ := io.ReadAll(io.LimitReader(resp.Body, 400))
		detail := strings.TrimSpace(strings.ReplaceAll(string(b), "\n", " "))
		return 0, fmt.Errorf("%s GET=%d：%s", headNote, resp.StatusCode, detail)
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
