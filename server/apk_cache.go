package main

import (
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"sync"
	"time"
)

// 服务器本地缓存一份安装包。
//
// 手机在国内直连 GitHub 基本没戏，那些 gh-proxy 之类的加速源也时通时不通，
// 结果就是「线路都不通，0 B」。让服务器自己去拉一次，之后所有手机都从这台
// 服务器下，走的是同一条已经验证通畅的线路。

var apkFetchMu sync.Mutex

// 拉过一次就记住，别每次请求都重试半小时
var apkFetchFailedAt time.Time

const apkFetchCooldown = 3 * time.Minute

func (s *Server) apkPaths(name string) []string {
	return []string{
		s.releaseApkPath(),
		filepath.Join(s.uploadDir, "..", name),
		filepath.Join(s.uploadDir, name),
		filepath.Join(".", name),
		filepath.Join("data", name),
	}
}

// 已存在的本地安装包路径，没有就返回空
func (s *Server) findApk(name string) string {
	for _, p := range s.apkPaths(name) {
		if st, err := os.Stat(p); err == nil && !st.IsDir() && st.Size() > 1024*1024 {
			return p
		}
	}
	return ""
}

// 确保本地有安装包：没有就从 GitHub / 加速源拉一份存下来。
// version 用来判断本地这份是不是当前版本，传空就不校验。
func (s *Server) ensureApkFile(name string, version string) (string, error) {
	dest := s.releaseApkPath()
	cached := func() bool {
		st, err := os.Stat(dest)
		if err != nil || st.IsDir() || st.Size() < 1024*1024 {
			return false
		}
		if version == "" {
			return true
		}
		return s.store.GetSetting("apk_local_version") == version
	}
	if cached() {
		return dest, nil
	}

	apkFetchMu.Lock()
	defer apkFetchMu.Unlock()

	// 等锁的时候别人可能已经拉好了
	if cached() {
		return dest, nil
	}
	if !apkFetchFailedAt.IsZero() && time.Since(apkFetchFailedAt) < apkFetchCooldown {
		return "", fmt.Errorf("刚刚拉取失败，稍后再试")
	}

	direct := ghReleaseBase + name
	srcs := []string{
		direct,
		"https://hub.gitmirror.com/" + direct,
		"https://ghfast.top/" + direct,
		"https://gh-proxy.com/" + direct,
	}

	client := &http.Client{Timeout: 5 * time.Minute}
	var lastErr error
	for _, u := range srcs {
		if err := fetchToFile(client, u, dest); err != nil {
			lastErr = err
			continue
		}
		apkFetchFailedAt = time.Time{}
		if version != "" {
			_ = s.store.SetSetting("apk_local_version", version)
		}
		return dest, nil
	}
	apkFetchFailedAt = time.Now()
	return "", fmt.Errorf("拉取失败: %v", lastErr)
}

// 预热：检查更新的时候就顺手把包拉下来，等用户点下载基本已经好了
func (s *Server) warmApkAsync(name, version string) {
	if name == "" {
		name = "yingxun.apk"
	}
	go func() {
		if _, err := s.ensureApkFile(name, version); err != nil {
			log.Printf("[更新] 预拉安装包失败：%v", err)
		}
	}()
}

// 带进度的下载：给后台「拉取安装包」用，能看到下到百分之多少
func fetchToFileProgress(c *http.Client, url, dest string, j *Job) error {
	resp, err := c.Get(url)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("状态 %d", resp.StatusCode)
	}
	if j != nil && resp.ContentLength > 0 {
		j.total(resp.ContentLength)
	}
	if resp.ContentLength > 0 && resp.ContentLength < 1024*1024 {
		return fmt.Errorf("内容太小 %d", resp.ContentLength)
	}
	if err := os.MkdirAll(filepath.Dir(dest), 0o755); err != nil {
		return err
	}
	tmp := dest + ".part"
	f, err := os.Create(tmp)
	if err != nil {
		return err
	}
	buf := make([]byte, 64<<10)
	var n int64
	for {
		r, rerr := resp.Body.Read(buf)
		if r > 0 {
			if _, werr := f.Write(buf[:r]); werr != nil {
				f.Close()
				os.Remove(tmp)
				return werr
			}
			n += int64(r)
			if j != nil {
				j.add(int64(r))
			}
		}
		if rerr != nil {
			break
		}
	}
	closeErr := f.Close()
	if err := closeErr; err != nil {
		_ = os.Remove(tmp)
		return err
	}
	if n < 1024*1024 {
		_ = os.Remove(tmp)
		return fmt.Errorf("内容太小 %d", n)
	}
	return os.Rename(tmp, dest)
}

func fetchToFile(c *http.Client, url, dest string) error {
	resp, err := c.Get(url)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("状态 %d", resp.StatusCode)
	}
	if resp.ContentLength > 0 && resp.ContentLength < 1024*1024 {
		return fmt.Errorf("内容太小 %d", resp.ContentLength)
	}

	if err := os.MkdirAll(filepath.Dir(dest), 0o755); err != nil {
		return err
	}
	tmp := dest + ".part"
	f, err := os.Create(tmp)
	if err != nil {
		return err
	}
	n, err := io.Copy(f, resp.Body)
	closeErr := f.Close()
	if err == nil {
		err = closeErr
	}
	if err != nil {
		_ = os.Remove(tmp)
		return err
	}
	if n < 1024*1024 {
		_ = os.Remove(tmp)
		return fmt.Errorf("内容太小 %d", n)
	}
	return os.Rename(tmp, dest)
}