package main

import (
	"encoding/json"
	"io"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"
)

// GitHub 上的固定下载地址（始终指向 latest 这个 Release）
const ghReleaseBase = "https://github.com/planessr/yx/releases/latest/download/"

// 内置加速前缀。管理员在后台加了自定义的，会排在前面优先用
var ghMirrors = []string{
	"https://ghfast.top/",
	"https://gh-proxy.com/",
	"https://ghproxy.net/",
}

// 版本号只可能是提交短哈希。加速代理有时会返回一个 HTML 跳转页，
// 那种东西绝不能当成版本号写进去，否则后台会显示成一坨网页源码
func validVersion(v string) bool {
	if len(v) < 4 || len(v) > 40 {
		return false
	}
	for _, c := range v {
		switch {
		case c >= '0' && c <= '9':
		case c >= 'a' && c <= 'z':
		case c >= 'A' && c <= 'Z':
		case c == '.' || c == '_' || c == '-':
		default:
			return false
		}
	}
	return true
}

// 后台填的自定义代理，一行一个，也可以逗号分隔
func (s *Server) customMirrors() []string {
	raw := s.store.GetSetting("update_mirrors")
	raw = strings.ReplaceAll(raw, ",", "\n")
	out := []string{}
	for _, line := range strings.Split(raw, "\n") {
		v := strings.TrimSpace(line)
		if v == "" || !strings.HasPrefix(v, "http") {
			continue
		}
		if !strings.HasSuffix(v, "/") {
			v += "/"
		}
		out = append(out, v)
	}
	return out
}

// 最终参与请求的代理清单：自定义优先，内置兜底
func (s *Server) mirrorList() []string {
	out := []string{}
	seen := map[string]bool{}
	for _, v := range append(s.customMirrors(), ghMirrors...) {
		if seen[v] {
			continue
		}
		seen[v] = true
		out = append(out, v)
	}
	return out
}

// 发布时一起传到 Release 的 latest.json
type updateManifest struct {
	Version string   `json:"version"`
	Date    string   `json:"date"`
	Notes   []string `json:"notes"`
	Size    int64    `json:"size"`
	Apk     string   `json:"apk"`
}

var (
	manifestMu      sync.Mutex
	manifestCache   *updateManifest
	manifestFetched time.Time
)

// fetchManifest 并发向所有加速源要 latest.json，谁先回就用谁
func fetchManifest(mirrors []string) *updateManifest {
	manifestMu.Lock()
	if manifestCache != nil && time.Since(manifestFetched) < 10*time.Minute {
		m := manifestCache
		manifestMu.Unlock()
		return m
	}
	manifestMu.Unlock()

	type result struct {
		m    *updateManifest
		used string
	}
	if len(mirrors) == 0 {
		mirrors = ghMirrors
	}
	ch := make(chan result, len(mirrors))
	client := &http.Client{Timeout: 6 * time.Second}

	for _, prefix := range mirrors {
		go func(prefix string) {
			// 加时间戳破掉加速源的 CDN 缓存，否则刚发布的版本要等好几分钟才认得出
			url := prefix + ghReleaseBase + "latest.json?t=" + strconv.FormatInt(time.Now().Unix(), 10)
			resp, err := client.Get(url)
			if err != nil {
				ch <- result{}
				return
			}
			defer resp.Body.Close()
			if resp.StatusCode != 200 {
				ch <- result{}
				return
			}
			body, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
			if err != nil {
				ch <- result{}
				return
			}
			var m updateManifest
			if json.Unmarshal(body, &m) != nil || m.Version == "" {
				ch <- result{}
				return
			}
			ch <- result{m: &m, used: prefix}
		}(prefix)
	}

	var got *updateManifest
	var usedPrefix string
	for i := 0; i < len(mirrors); i++ {
		r := <-ch
		if r.m != nil && got == nil {
			got = r.m
			usedPrefix = r.used
		}
	}
	if got == nil {
		return nil
	}

	// 把实测可用的源排到最前，客户端从这里开始测
	if usedPrefix != "" {
		ordered := []string{usedPrefix}
		for _, p := range mirrors {
			if p != usedPrefix {
				ordered = append(ordered, p)
			}
		}
		ghMirrors = ordered
	}

	manifestMu.Lock()
	manifestCache = got
	manifestFetched = time.Now()
	manifestMu.Unlock()
	return got
}

// GET /api/v1/version  不需要登录，未登录也能检查更新
//
// 只认服务器自己发布过的那一版：后台「版本发布」点过发布、或者自动检查发过，
// 这里就有记录。客户端拿到的一定是对象存储的 CDN 地址或本机下载地址，
// 一个 GitHub 域名都不会出现，手机不用再去啃墙。
func (s *Server) handleVersion(w http.ResponseWriter, r *http.Request) {
	rel := s.hostedRelease()
	if rel == nil {
		// 一版都没发过：明确告诉客户端「没有新版本」，别让它自己乱找
		ok(w, map[string]interface{}{
			"version":    "",
			"no_release": true,
		})
		return
	}
	// 顺手补一次：本地有包但对象存储没推成功，后台补推，下次就走 CDN
	if rel.Key == "" {
		s.prepareAsync(rel.Version, rel.Apk, rel.Notes)
	}
	s.replyHosted(w, r, rel)
}

// 托管版本的回包：对象存储的 CDN 排第一，服务器自己的下载口永远兜底。
// 两个地址都是绝对地址，客户端拿到什么就下什么，不用自己拼域名
func (s *Server) replyHosted(w http.ResponseWriter, r *http.Request, rel *hostedRelease) {
	mirrors := []string{}
	if u := s.releaseCDNURL(); u != "" {
		mirrors = append(mirrors, u)
	}

	scheme := "http"
	if r.TLS != nil {
		scheme = "https"
	}
	if xf := r.Header.Get("X-Forwarded-Proto"); xf != "" {
		scheme = xf
	}
	host := r.Host
	if host == "" {
		host = "127.0.0.1"
	}
	direct := scheme + "://" + host + "/download/" + rel.Apk
	mirrors = append(mirrors, direct)

	ok(w, map[string]interface{}{
		"version": rel.Version,
		"date":    rel.Date,
		"notes":   rel.Notes,
		"size":    rel.Size,
		"apk":     rel.Apk,
		"mirrors": mirrors,
		"proxies": []string{},
		"hosted":  true,
		"storage": rel.Key != "",
		"direct":  direct,
	})
}
