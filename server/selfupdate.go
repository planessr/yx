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

// ---------- 更新日志：出了问题能直接看，不用登服务器翻 journal ----------

func updateLogPath() string {
	return filepath.Join("data", "update", "apply.log")
}

func appendUpdateLog(format string, a ...interface{}) {
	if err := os.MkdirAll(filepath.Join("data", "update"), 0o755); err != nil {
		return
	}
	f, err := os.OpenFile(updateLogPath(), os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o644)
	if err != nil {
		return
	}
	defer f.Close()
	fmt.Fprintf(f, "%s  %s\n", time.Now().Format("2006-01-02 15:04:05"), fmt.Sprintf(format, a...))
}

// 启动时记一笔：到底哪个程序在跑、版本是多少。
// 「点了更新又变回旧版本」这类问题，看这个文件一眼就清楚。
func logBootIdentity() {
	exe, _ := os.Executable()
	if real, err := filepath.EvalSymlinks(exe); err == nil {
		exe = real
	}
	appendUpdateLog("启动：版本=%s 程序=%s 参数=%v", appVersion, exe, os.Args[1:])
	expectFile := filepath.Join("data", "update", "expected")
	if b, err := os.ReadFile(expectFile); err == nil {
		want := strings.TrimSpace(string(b))
		if want != "" && want != appVersion {
			appendUpdateLog("注意：上次替换到 %s，但这次跑起来的是 %s —— 说明启动的不是刚替换的那个文件",
				want, appVersion)
		}
	}
}

// ---------- 下载（带进度） ----------

func (s *Server) downloadServerBinaryProgressed(j *Job) (string, error) {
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
		j.message("从 " + shortHost(url) + " 下载")

		client := &http.Client{Timeout: 15 * time.Minute}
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
		if resp.ContentLength > 0 {
			j.total(resp.ContentLength)
		}
		f, err := os.Create(dst)
		if err != nil {
			resp.Body.Close()
			return "", err
		}
		buf := make([]byte, 64<<10)
		var got int64
		for {
			n, rerr := resp.Body.Read(buf)
			if n > 0 {
				if _, werr := f.Write(buf[:n]); werr != nil {
					f.Close()
					resp.Body.Close()
					return "", werr
				}
				got += int64(n)
				j.add(int64(n))
				if got > maxServerBytes {
					break
				}
			}
			if rerr != nil {
				break
			}
		}
		f.Close()
		resp.Body.Close()
		if got < 3<<20 {
			lastErr = fmt.Errorf("文件不完整（%d 字节）", got)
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

// 只留域名，日志和界面里别一长串
func shortHost(u string) string {
	s := u
	if i := strings.Index(s, "//"); i >= 0 {
		s = s[i+2:]
	}
	if i := strings.Index(s, "/"); i >= 0 {
		s = s[:i]
	}
	if s == "" {
		return "GitHub"
	}
	return s
}

// ---------- 后台点「立即更新」 ----------

// POST /admin/api/sys/apply   只负责开个头，具体在后台跑，前台看进度
func (s *Server) handleAdminSysApply(w http.ResponseWriter, r *http.Request) {
	if !beginJob("server", "准备更新") {
		fail(w, 409, "上一个更新还在跑，等它结束")
		return
	}
	go s.runServerUpdate()
	ok(w, map[string]interface{}{"started": true})
}

// GET /admin/api/sys/apply   当前更新进度
func (s *Server) handleAdminSysApplyProgress(w http.ResponseWriter, r *http.Request) {
	ok(w, jobView("server"))
}

// GET /admin/api/sys/update-log  最近这次更新的过程记录
func (s *Server) handleAdminUpdateLog(w http.ResponseWriter, r *http.Request) {
	b, err := os.ReadFile(updateLogPath())
	if err != nil {
		ok(w, map[string]interface{}{"lines": []string{}})
		return
	}
	lines := strings.Split(strings.TrimRight(string(b), "\n"), "\n")
	if len(lines) > 200 {
		lines = lines[len(lines)-200:]
	}
	ok(w, map[string]interface{}{"lines": lines})
}

// systemd 单元里 ExecStart 指向哪个文件。
// 有些机器上装的路径和正在跑的路径不是同一个，只替换前者就会出现
// "提示更新成功，重启后又变回旧版本"的鬼打墙。
func systemdExecPaths() []string {
	var out []string
	files := []string{
		"/etc/systemd/system/yingxun.service",
		"/etc/systemd/system/yingxun-server.service",
		"/lib/systemd/system/yingxun.service",
	}
	for _, p := range files {
		b, err := os.ReadFile(p)
		if err != nil {
			continue
		}
		for _, line := range strings.Split(string(b), "\n") {
			line = strings.TrimSpace(line)
			if !strings.HasPrefix(line, "ExecStart=") {
				continue
			}
			v := strings.TrimSpace(strings.TrimPrefix(line, "ExecStart="))
			if f := strings.Fields(v); len(f) > 0 && f[0] != "" {
				out = append(out, f[0])
			}
		}
	}
	return out
}

// 把新程序复制到另一个路径（换 inode 的方式，正在跑的文件也能覆盖）
func copyBinaryTo(src, dst string) error {
	if err := os.MkdirAll(filepath.Dir(dst), 0o755); err != nil {
		return err
	}
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	tmp := dst + ".yxnew"
	out, err := os.Create(tmp)
	if err != nil {
		return err
	}
	if _, err := io.Copy(out, in); err != nil {
		out.Close()
		_ = os.Remove(tmp)
		return err
	}
	if err := out.Close(); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	if err := os.Chmod(tmp, 0o755); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	return os.Rename(tmp, dst)
}

func (s *Server) runServerUpdate() {
	j := jobOf("server")
	defer func() {
		if rec := recover(); rec != nil {
			j.fail(fmt.Errorf("更新过程出错：%v", rec))
			appendUpdateLog("崩溃：%v", rec)
		}
	}()

	exe, err := os.Executable()
	if err != nil {
		j.fail(fmt.Errorf("拿不到程序路径：%v", err))
		return
	}
	if real, err := filepath.EvalSymlinks(exe); err == nil {
		exe = real
	}
	appendUpdateLog("开始更新：当前版本=%s 程序=%s", appVersion, exe)

	j.set("check", "正在检查最新版本…")
	j.percent(3)
	latest, verr := s.fetchLatestServerVersion()
	if verr != nil {
		latest = sysLatestVersion()
	}
	if latest == "" {
		j.fail(fmt.Errorf("拿不到最新版本号，先点一次「检查更新」"))
		appendUpdateLog("检查版本失败：%v", verr)
		return
	}
	j.version(latest)
	if latest == appVersion {
		j.done("已经是最新版本 " + latest)
		appendUpdateLog("已经是最新版本 %s", latest)
		return
	}

	j.set("download", "正在下载新版本…")
	j.percent(5)
	newPath, err := s.downloadServerBinaryProgressed(j)
	if err != nil {
		j.fail(fmt.Errorf("下载失败：%v", err))
		appendUpdateLog("下载失败：%v", err)
		return
	}
	st, _ := os.Stat(newPath)
	appendUpdateLog("下载完成：%s 字节", sizeText(st))
	j.message("下载完成，正在校验")
	j.percent(90)

	j.set("install", "正在替换程序…")

	// 系统里登记启动的文件如果和当前进程不是同一个，两个都得换，
	// 否则重启之后跑的还是老程序
	for _, sp := range systemdExecPaths() {
		if sp == exe {
			continue
		}
		j.message("同时更新 " + sp)
		if err := copyBinaryTo(newPath, sp); err != nil {
			appendUpdateLog("系统登记的启动文件 %s 写不进去：%v（这次只换了 %s）", sp, err, exe)
		} else {
			appendUpdateLog("已同步写入系统登记的启动文件 %s", sp)
		}
	}

	backup := exe + ".bak"
	_ = os.Remove(backup)
	if err := os.Rename(exe, backup); err != nil {
		j.fail(fmt.Errorf("没有权限替换程序文件（%v）", err))
		appendUpdateLog("替换失败：%v", err)
		return
	}
	if err := os.Rename(newPath, exe); err != nil {
		_ = os.Rename(backup, exe)
		j.fail(fmt.Errorf("替换失败：%v", err))
		appendUpdateLog("替换失败：%v", err)
		return
	}
	_ = os.MkdirAll(filepath.Join("data", "update"), 0o755)
	_ = os.WriteFile(filepath.Join("data", "update", "expected"), []byte(latest), 0o644)
	appendUpdateLog("已替换程序文件，准备重启到 %s", latest)
	j.percent(96)

	j.set("restart", "正在重启服务…")
	j.message("服务马上重启，页面会自动刷新")
	j.done("已替换为 " + latest + "，正在重启")

	go func() {
		time.Sleep(1200 * time.Millisecond)
		log.Printf("[自更新] 重启到 %s", latest)
		appendUpdateLog("执行重启（exec）")
		args := append([]string{exe}, os.Args[1:]...)
		if err := syscall.Exec(exe, args, os.Environ()); err != nil {
			log.Printf("[自更新] 重启失败：%v，回滚", err)
			appendUpdateLog("exec 失败：%v，回滚到旧版本", err)
			_ = os.Remove(exe)
			_ = os.Rename(backup, exe)
		}
	}()
}

func sizeText(fi os.FileInfo) string {
	if fi == nil {
		return "0"
	}
	n := fi.Size()
	if n > 1<<20 {
		return fmt.Sprintf("%.1f MB", float64(n)/(1<<20))
	}
	if n > 1<<10 {
		return fmt.Sprintf("%.0f KB", float64(n)/(1<<10))
	}
	return fmt.Sprintf("%d B", n)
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
