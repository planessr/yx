package main

import (
	"encoding/json"
	"io"
	"net/http"
	"strconv"
	"sync"
	"time"
)

// GitHub 上的固定下载地址（始终指向 latest 这个 Release）
const ghReleaseBase = "https://github.com/planessr/yx/releases/latest/download/"

// 常用加速前缀，按经验顺序排，真实快慢由客户端嗅探决定
var ghMirrors = []string{
	"https://gh-proxy.com/",
	"https://gh-proxy.net/",
	"https://ghfast.top/",
	"https://ghproxy.net/",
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
func fetchManifest() *updateManifest {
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
	ch := make(chan result, len(ghMirrors))
	client := &http.Client{Timeout: 6 * time.Second}

	for _, prefix := range ghMirrors {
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
	for i := 0; i < len(ghMirrors); i++ {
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
		for _, p := range ghMirrors {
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
func (s *Server) handleVersion(w http.ResponseWriter, r *http.Request) {
	m := fetchManifest()
	if m == nil {
		fail(w, http.StatusServiceUnavailable, "拿不到版本信息，稍后再试")
		return
	}

	apk := m.Apk
	if apk == "" {
		apk = "yingxun.apk"
	}
	direct := ghReleaseBase + apk

	mirrors := make([]string, 0, len(ghMirrors)+1)
	mirrors = append(mirrors, direct)
	for _, prefix := range ghMirrors {
		mirrors = append(mirrors, prefix+direct)
	}

	ok(w, map[string]interface{}{
		"version": m.Version,
		"date":    m.Date,
		"notes":   m.Notes,
		"size":    m.Size,
		"apk":     apk,
		"mirrors": mirrors,
	})
}