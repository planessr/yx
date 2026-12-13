package main

import (
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

// 服务端自更新：从 GitHub Release 拉 yingxun-server-linux-<arch>，
// 校验是 ELF 之后替换掉自己在跑的那个文件，然后原地 exec 重启。
// 全程在后台点一下就行，不用登服务器敲命令。

const maxServerBytes = 200 << 20

func (s *Server) updateDir() string {
	return filepath.Join("data", "update")
}

// 本机该下哪个包
func serverAssetName() string {
	if runtime.GOARCH == "arm64" {
		return "yingxun-server-linux-arm64"
	}
	return "yingxun-server-linux-amd64"
}

// 参与下载的源：直连 GitHub 排第一，后面接加速镜像
func (s *Server) serverSources() []string {
	return append([]string{""}, s.mirrorList()...)
}

// CI 会往同一个 Release 里传一个 version.txt，内容就是提交短哈希
func (s *Server) fetchLatestServerVersion() (string, error) {
	srcs := s.serverSources()
	type result struct {
		v   string
		err error
	}
	ch := make(chan result, len(srcs))
	ts := strconv.FormatInt(time.Now().Unix(), 10)
	for _, prefix := range srcs {
		go func(prefix string) {
			client := &http.Client{Timeout: 8 * time.Second}
			url := prefix + ghReleaseBase + "version.txt?t=" + ts
			resp, err := client.Get(url)
			if err != nil {
				ch <- result{"", err}
				return
			}
			defer resp.Body.Close()
			if resp.StatusCode != 200 {
				ch <- result{"", fmt.Errorf("HTTP %d", resp.StatusCode)}
				return
			}
			body, err := io.ReadAll(io.LimitReader(resp.Body, 256))
			if err != nil {
				ch <- result{"", err}
				return
			}
			v := strings.TrimSpace(string(body))
			if v == "" {
				ch <- result{"", fmt.Errorf("空版本号")}
				return
			}
			// 代理返回 HTML 跳转页的时候，这里拿到的是网页源码，不能当真
			if !validVersion(v) {
				ch <- result{"", fmt.Errorf("返回的不是版本号")}
				return
			}
			ch <- result{v, nil}
		}(prefix)
	}
	var lastErr error = fmt.Errorf("没有可用的下载源")
	for i := 0; i < len(srcs); i++ {
		r := <-ch
		if r.err == nil {
			return r.v, nil
		}
		lastErr = r.err
	}
	return "", lastErr
}

func isELF(path string) bool {
	f, err := os.Open(path)
	if err != nil {
		return false
	}
	defer f.Close()
	buf := make([]byte, 4)
	if _, err := io.ReadFull(f, buf); err != nil {
		return false
	}
	return buf[0] == 0x7f && buf[1] == 'E' && buf[2] == 'L' && buf[3] == 'F'
}

// 下到 data/update 里，大小为 0 或者不是可执行文件就换下一个源
func (s *Server) downloadServerBinary() (string, error) {
	if err := os.MkdirAll(s.updateDir(), 0o755); err != nil {
		return "", err
	}
	dst := filepath.Join(s.updateDir(), "yingxun-server.new")
	asset := serverAssetName()
	ts := strconv.FormatInt(time.Now().Unix(), 10)

	var lastErr error = fmt.Errorf("没有可用的下载源")
	for _, prefix := range s.serverSources() {
		_ = os.Remove(dst)
		url := prefix + ghReleaseBase + asset + "?t=" + ts
		log.Printf("[自更新] 开始下载 %s", url)

		client := &http.Client{Timeout: 10 * time.Minute}
		resp, err := client.Get(url)
		if err != nil {
			lastErr = err
			continue
		}
		if resp.StatusCode != 200 {
			resp.Body.Close()
			lastErr = fmt.Errorf("HTTP %d", resp.StatusCode)
			continue
		}
		f, err := os.Create(dst)
		if err != nil {
			resp.Body.Close()
			return "", err
		}
		n, err := io.Copy(f, io.LimitReader(resp.Body, maxServerBytes))
		f.Close()
		resp.Body.Close()
		if err != nil {
			lastErr = err
			continue
		}
		if n < 3<<20 {
			lastErr = fmt.Errorf("文件不完整（%d 字节）", n)
			continue
		}
		if !isELF(dst) {
			lastErr = fmt.Errorf("下下来的不是可执行文件")
			continue
		}
		if err := os.Chmod(dst, 0o755); err != nil {
			return "", err
		}
		return dst, nil
	}
	_ = os.Remove(dst)
	return "", lastErr
}

// 后台点「立即更新」走的这一条
func (s *Server) handleAdminSysApply(w http.ResponseWriter, r *http.Request) {
	exe, err := os.Executable()
	if err != nil {
		fail(w, 500, "拿不到程序路径："+err.Error())
		return
	}
	if real, err := filepath.EvalSymlinks(exe); err == nil {
		exe = real
	}

	latest, verr := s.fetchLatestServerVersion()
	if verr != nil {
		latest = sysLatestVersion()
	}
	if latest == "" {
		fail(w, 502, "先检查一次更新，拿不到最新版本号")
		return
	}

	newPath, err := s.downloadServerBinary()
	if err != nil {
		fail(w, 502, "下载失败："+err.Error())
		return
	}

	// 先挪走旧的，再把新的放进来，任何一步失败都退回去
	backup := exe + ".bak"
	_ = os.Remove(backup)
	if err := os.Rename(exe, backup); err != nil {
		fail(w, 500, "没有权限替换程序文件（"+err.Error()+"），可能要用 root 运行")
		return
	}
	if err := os.Rename(newPath, exe); err != nil {
		_ = os.Rename(backup, exe)
		fail(w, 500, "替换失败："+err.Error())
		return
	}

	ok(w, map[string]interface{}{"restarting": true, "version": latest})

	go func() {
		// 等这一条 HTTP 响应写出去再换进程
		time.Sleep(900 * time.Millisecond)
		log.Printf("[自更新] 替换完成，重启到 %s", latest)
		args := append([]string{exe}, os.Args[1:]...)
		if err := syscall.Exec(exe, args, os.Environ()); err != nil {
			log.Printf("[自更新] 重启失败：%v，回滚到旧版本", err)
			_ = os.Remove(exe)
			_ = os.Rename(backup, exe)
		}
	}()
}

// ---------- 自动检查 ----------

var (
	sysMu        sync.Mutex
	sysLatest    string
	sysCheckedAt time.Time
	sysCheckErr  string
	sysUpdating  bool
)

func sysLatestVersion() string {
	sysMu.Lock()
	defer sysMu.Unlock()
	if !validVersion(sysLatest) {
		return ""
	}
	return sysLatest
}

func (s *Server) autoUpdateOn() bool {
	return s.store.GetSetting("sys_auto_update") != "0"
}

func (s *Server) autoUpdateHours() int {
	raw := strings.TrimSpace(s.store.GetSetting("sys_auto_hours"))
	n, err := strconv.Atoi(raw)
	if err != nil || n < 1 || n > 720 {
		return 6
	}
	return n
}

func (s *Server) checkServerUpdate() (string, error) {
	v, err := s.fetchLatestServerVersion()
	sysMu.Lock()
	defer sysMu.Unlock()
	sysCheckedAt = time.Now()
	if err != nil {
		sysCheckErr = err.Error()
		return "", err
	}
	sysCheckErr = ""
	sysLatest = v
	return v, nil
}

// 每 5 分钟醒一次，到了间隔才真去查
func (s *Server) startAutoServerCheck() {
	go func() {
		time.Sleep(120 * time.Second)
		for {
			if s.autoUpdateOn() {
				sysMu.Lock()
				due := sysCheckedAt.IsZero() || time.Since(sysCheckedAt) >= time.Duration(s.autoUpdateHours())*time.Hour
				sysMu.Unlock()
				if due {
					if v, err := s.checkServerUpdate(); err == nil {
						if v != appVersion {
							log.Printf("[自更新] 发现新版本 %s（当前 %s），可在后台一键更新", v, appVersion)
						}
					} else {
						log.Printf("[自更新] 检查失败：%v", err)
					}
				}
			}
			time.Sleep(5 * time.Minute)
		}
	}()
}

// ---------- 接口 ----------

// GET /admin/api/sys/state
func (s *Server) handleAdminSysState(w http.ResponseWriter, r *http.Request) {
	sysMu.Lock()
	latest := sysLatest
	checked := sysCheckedAt
	checkErr := sysCheckErr
	sysMu.Unlock()
	if latest != "" && !validVersion(latest) {
		latest = ""
		checkErr = "上次检查拿到的是网页而不是版本号，点一下重新检查"
	}

	devices := s.hub.Snapshot()

	data := map[string]interface{}{
		"version":    appVersion,
		"latest":     latest,
		"has_update": latest != "" && latest != appVersion,
		"auto":       s.autoUpdateOn(),
		"hours":      s.autoUpdateHours(),
		"devices":    devices,
		"online":     len(devices),
		"uptime_sec": int64(time.Since(serverStart).Seconds()),
		"arch":       serverAssetName(),
	}
	if !checked.IsZero() {
		data["checked_at"] = checked.UnixMilli()
	}
	if checkErr != "" {
		data["check_error"] = checkErr
	}
	ok(w, data)
}

// POST /admin/api/sys/check
func (s *Server) handleAdminSysCheck(w http.ResponseWriter, r *http.Request) {
	v, err := s.checkServerUpdate()
	if err != nil {
		fail(w, 502, "检查失败："+err.Error())
		return
	}
	ok(w, map[string]interface{}{
		"version":    appVersion,
		"latest":     v,
		"has_update": v != appVersion,
	})
}

// POST /admin/api/sys/auto  {enabled, hours}
func (s *Server) handleAdminSysAuto(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Enabled bool `json:"enabled"`
		Hours   int  `json:"hours"`
	}
	if err := decode(r, &req); err != nil {
		fail(w, 400, "参数不对")
		return
	}
	if req.Hours < 1 {
		req.Hours = 6
	}
	if req.Hours > 720 {
		req.Hours = 720
	}
	on := "0"
	if req.Enabled {
		on = "1"
	}
	if err := s.store.SetSetting("sys_auto_update", on); err != nil {
		fail(w, 500, err.Error())
		return
	}
	if err := s.store.SetSetting("sys_auto_hours", strconv.Itoa(req.Hours)); err != nil {
		fail(w, 500, err.Error())
		return
	}
	ok(w, map[string]interface{}{"enabled": req.Enabled, "hours": req.Hours})
}

// GET /admin/api/sys/net  外网能不能连通（更新、拉包都靠它）
func (s *Server) handleAdminSysNet(w http.ResponseWriter, r *http.Request) {
	type probe struct {
		Name string `json:"name"`
		OK   bool   `json:"ok"`
		Ms   int64  `json:"ms"`
		Note string `json:"note"`
	}
	check := func(name, url string) probe {
		start := time.Now()
		client := &http.Client{Timeout: 6 * time.Second}
		resp, err := client.Head(url)
		ms := time.Since(start).Milliseconds()
		if err != nil {
			return probe{name, false, ms, err.Error()}
		}
		resp.Body.Close()
		if resp.StatusCode >= 400 {
			return probe{name, false, ms, fmt.Sprintf("HTTP %d", resp.StatusCode)}
		}
		return probe{name, true, ms, ""}
	}

	out := []probe{}
	ch := make(chan probe, 2)
	go func() { ch <- check("GitHub", "https://github.com") }()
	go func() { ch <- check("加速源", s.mirrorList()[0]) }()
	for i := 0; i < 2; i++ {
		out = append(out, <-ch)
	}
	ok(w, map[string]interface{}{"probes": out, "ip": localIP()})
}

func localIP() string {
	conn, err := net.Dial("udp", "8.8.8.8:80")
	if err != nil {
		return ""
	}
	defer conn.Close()
	if addr, ok := conn.LocalAddr().(*net.UDPAddr); ok {
		return addr.IP.String()
	}
	return ""
}
