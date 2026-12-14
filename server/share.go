package main

import (
	"crypto/hmac"
	"io"
	"log"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// 附件直链：长按图片/视频/文件 → 分享链接，对方复制到浏览器就能下。
//
// 浏览器里没有登录态，所以链接本身要带一张"通行证"：
// 把「文件编号 + 过期时间」用服务端密钥签一下，谁拿到链接都能下，过期自动失效。
// 有效期 7 天，够传给朋友，也不会永久裸奔。

const shareTTL = 7 * 24 * time.Hour

func shareSig(payload string) string {
	mac := hmac.New(sha256.New, jwtSecret)
	mac.Write([]byte("share:" + payload))
	sum := mac.Sum(nil)
	return base64.RawURLEncoding.EncodeToString(sum)[:32]
}

func makeShareToken(id, exp int64) string {
	p := strconv.FormatInt(id, 10) + "." + strconv.FormatInt(exp, 10)
	return p + "." + shareSig(p)
}

func parseShareToken(tok string) (int64, error) {
	parts := strings.Split(tok, ".")
	if len(parts) != 3 {
		return 0, errors.New("链接格式不对")
	}
	id, err := strconv.ParseInt(parts[0], 10, 64)
	if err != nil || id <= 0 {
		return 0, errors.New("链接格式不对")
	}
	exp, err := strconv.ParseInt(parts[1], 10, 64)
	if err != nil {
		return 0, errors.New("链接格式不对")
	}
	if time.Now().Unix() > exp {
		return 0, errors.New("链接已过期")
	}
	if !hmac.Equal([]byte(shareSig(parts[0]+"."+parts[1])), []byte(parts[2])) {
		return 0, errors.New("链接无效")
	}
	return id, nil
}

// 对外地址：后台填过就用它，否则按这次请求本身推断
func (s *Server) publicBase(r *http.Request) string {
	if v := strings.TrimSpace(s.store.SettingGet("public_url", "")); v != "" {
		return strings.TrimRight(v, "/")
	}
	host := r.Host
	if host == "" {
		host = "127.0.0.1:8080"
	}
	// 直接给 IP 又用自签证书时，浏览器会先弹"不安全"拦一下，
	// 对方根本到不了下载按钮；这种情况下给 http（同端口本来就同时听着 http）
	hostOnly := host
	if i := strings.LastIndex(host, ":"); i > 0 {
		hostOnly = host[:i]
	}
	scheme := "http"
	if r.TLS != nil && net.ParseIP(strings.Trim(hostOnly, "[]")) == nil {
		scheme = "https"
	}
	return scheme + "://" + host
}

// POST /api/v1/media/{id}/share  生成分享直链
func (s *Server) handleShareMedia(w http.ResponseWriter, r *http.Request, me int64) {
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
	if m.DeletedAt != 0 {
		fail(w, 410, "文件已过期")
		return
	}
	// 和下载同样的规矩：自己传的随时能分享，别人的要在这个会话里
	if m.UploaderID != me {
		if m.ChatID == 0 ||
			(!s.store.IsMember(m.ChatID, me) && !s.store.IsBroadcastChat(m.ChatID)) {
			fail(w, 403, "无权访问这个文件")
			return
		}
	}
	// 先确认文件真的还在：记录没删、但桶里被清过的情况下，
	// 别签一条注定打不开的链接出去
	if !s.mediaObjectExists(m) {
		log.Printf("[分享] #%d 记录还在但对象没了（%s %s），拒绝签发", m.ID, m.Storage, m.Path)
		fail(w, 410, "文件已过期，让发的人重新发一次")
		return
	}

	exp := time.Now().Add(shareTTL).Unix()
	name := strings.TrimSpace(m.Name)
	if name == "" {
		name = filepath.Base(m.Path)
	}
	name = strings.TrimSuffix(name, ".zip")
	if name == "" {
		name = "文件"
	}

	// 直链优先：图片视频在 COS，文件在 S3，各签一条 7 天的预签名地址，
	// 对方直接从对象存储下载，你的服务器一个字节都不转发。
	switch m.Storage {
	case "cos":
		if cosStore != nil && cosStore.IsOn() {
			ok(w, map[string]interface{}{
				"url":     cosStore.ShareURL(m.Path, name, shareTTL),
				"expires": exp,
				"name":    name,
				"direct":  true,
				"bucket":  "cos",
			})
			return
		}
	case "s3":
		if s3Store != nil && s3Store.IsOn() {
			ok(w, map[string]interface{}{
				"url":     s3Store.ShareURL(m.Path, name, shareTTL),
				"expires": exp,
				"name":    name,
				"direct":  true,
				"bucket":  "s3",
			})
			return
		}
	}

	// COS 会拦 .apk/.ipa 直链、本地磁盘的文件也没有对象地址，
	// 这两类仍走服务器签名中转
	tok := makeShareToken(id, exp)
	ok(w, map[string]interface{}{
		"url":     s.publicBase(r) + "/s/" + tok,
		"expires": exp,
		"name":    name,
	})
}

// GET /s/{token}  浏览器直接打开就能下，不需要登录
func (s *Server) handleShareOpen(w http.ResponseWriter, r *http.Request) {
	id, err := parseShareToken(r.PathValue("token"))
	if err != nil {
		w.Header().Set("Content-Type", "text/plain; charset=utf-8")
		w.WriteHeader(http.StatusGone)
		w.Write([]byte(err.Error() + "，让发的人重新分享一次"))
		return
	}
	m, err := s.store.GetMediaFile(id)
	if err != nil || m.DeletedAt != 0 {
		w.Header().Set("Content-Type", "text/plain; charset=utf-8")
		w.WriteHeader(http.StatusGone)
		w.Write([]byte("文件已过期"))
		return
	}

	name := strings.TrimSpace(m.Name)
	if name == "" {
		name = filepath.Base(m.Path)
	}
	// 安装包在桶里叫 xxx.apk.zip，还给人时用回原来的名字
	name = strings.TrimSuffix(name, ".zip")
	if name == "" {
		name = "文件"
	}

	// 让浏览器存成文件，而不是拿一堆二进制在页面里显示
	w.Header().Set("Content-Disposition", contentDisposition(name))
	w.Header().Set("Cache-Control", "no-store")
	if m.Storage == "cos" || m.Storage == "s3" {
		if obj != nil && obj.IsOn() {
			s.relayObjectMedia(w, r, m)
			return
		}
		w.WriteHeader(http.StatusGone)
		w.Write([]byte("文件已过期"))
		return
	}

	full := filepath.Join(s.uploadDir, filepath.FromSlash(m.Path))
	f, err := os.Open(full)
	if err != nil {
		w.Header().Set("Content-Type", "text/plain; charset=utf-8")
		w.WriteHeader(http.StatusGone)
		w.Write([]byte("文件已过期"))
		return
	}
	defer f.Close()
	fi, err := f.Stat()
	if err != nil || fi.IsDir() {
		w.WriteHeader(http.StatusGone)
		w.Write([]byte("文件已过期"))
		return
	}
	w.Header().Set("Content-Type", contentTypeOf(name))
	http.ServeContent(w, r, name, fi.ModTime(), f)
}

// 这个附件现在还能不能拿到：本地磁盘看文件，桶里问一次对象存储
func (s *Server) mediaObjectExists(m *MediaFile) bool {
	if m.Storage == "cos" || m.Storage == "s3" {
		st := storeByKind(m.Storage)
		if st == nil {
			return false
		}
		return objectExists(st, m.Path)
	}
	full := filepath.Join(s.uploadDir, filepath.FromSlash(m.Path))
	fi, err := os.Stat(full)
	return err == nil && !fi.IsDir()
}

// 问桶里这个键还在不在。
// 判断不出来时一律按「还在」放行：服务器机房可能出不了网，
// 而手机和浏览器能直连桶，不能因为服务器问不到就挡住用户。
func objectExists(st ObjectStore, key string) bool {
	client := &http.Client{Timeout: 6 * time.Second}

	// HEAD 最省流量，两种桶都支持预签名 HEAD
	if req, err := http.NewRequest("HEAD", st.HeadURL(key, 10*time.Minute), nil); err == nil {
		if resp, e := client.Do(req); e == nil {
			resp.Body.Close()
			switch resp.StatusCode {
			case 200, 206:
				return true
			case 404:
				return false
			}
		}
	}

	// 有些 S3 兼容服务（R2、七牛）对预签名 HEAD 回 403，用 GET 取一个字节再判
	if req, err := http.NewRequest("GET", st.DownloadURL(key, 10*time.Minute), nil); err == nil {
		req.Header.Set("Range", "bytes=0-0")
		if resp, e := client.Do(req); e == nil {
			body, _ := io.ReadAll(io.LimitReader(resp.Body, 512))
			resp.Body.Close()
			switch resp.StatusCode {
			case 200, 206:
				return true
			case 404:
				return false
			case 403:
				// S3 不想暴露对象是否存在，缺键也回 403，从返回体里区分
				low := strings.ToLower(string(body))
				if strings.Contains(low, "nosuchkey") || strings.Contains(low, "nosuchobject") ||
					strings.Contains(low, "not exist") {
					return false
				}
			}
		}
	}
	log.Printf("[分享] 问不到对象状态，按存在处理：%s", key)
	return true
}

// 中文文件名也能被浏览器正确识别
func contentDisposition(name string) string {
	ascii := name
	for _, c := range name {
		if c > 127 {
			ascii = "file"
			break
		}
	}
	ext := filepath.Ext(name)
	if ascii == "file" && ext != "" {
		ascii = "file" + ext
	}
	safe := strings.ReplaceAll(ascii, `"`, "")
	return `attachment; filename="` + safe + `"; filename*=UTF-8''` + url.PathEscape(name)
}