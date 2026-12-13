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
	"https://gh-proxy.com/",
	"https://ghfast.top/",
	"https://gh-proxy.net/",
	"https://ghproxy.net/",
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
// 流程：先问 GitHub 现在是什么版本
//   已有同版本托管包 → 直接把对象存储的地址发下去，客户端从 CDN 拉
//   发现新版本     → 后台去 GitHub 加速代理拉包、推对象存储，
//                    这一次先把 GitHub 源给它，下一次就都走 CDN 了
func (s *Server) handleVersion(w http.ResponseWriter, r *http.Request) {
	m := fetchManifest(s.mirrorList())

	// GitHub 那边问不到，但服务器上已经备好了一版，照样能发
	if m == nil {
		if rel := s.hostedRelease(); rel != nil {
			s.replyHosted(w, rel)
			return
		}
		fail(w, http.StatusServiceUnavailable, "拿不到版本信息，稍后再试")
		return
	}

	apk := m.Apk
	if apk == "" {
		apk = "yingxun.apk"
	}

	// 这个版本已经在服务器上了，客户端直接走 CDN
	if rel := s.hostedRelease(); rel != nil && rel.Version == m.Version {
		s.prepareAsync(m.Version, apk, m.Notes)
		s.replyHosted(w, rel)
		return
	}

	// 新版本：后台开始拉包并推到对象存储
	s.prepareAsync(m.Version, apk, m.Notes)

	mirrorsList := s.mirrorList()
	direct := ghReleaseBase + apk
	mirrors := make([]string, 0, len(mirrorsList)+1)
	mirrors = append(mirrors, direct)
	for _, prefix := range mirrorsList {
		mirrors = append(mirrors, prefix+direct)
	}

	ok(w, map[string]interface{}{
		"version": m.Version,
		"date":    m.Date,
		"notes":   m.Notes,
		"size":    m.Size,
		"apk":     apk,
		"mirrors": mirrors,
		"proxies": mirrorsList,
		// 告诉客户端：这个版本服务器还在准备，别急
		"preparing": true,
	})
}

// 托管版本的回包：有 CDN 就给 CDN，没有就让客户端从本机下
func (s *Server) replyHosted(w http.ResponseWriter, rel *hostedRelease) {
	mirrors := []string{}
	if u := s.releaseCDNURL(); u != "" {
		mirrors = append(mirrors, u)
	}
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
	})
}
