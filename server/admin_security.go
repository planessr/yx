package main

import (
	"crypto/rand"
	"encoding/hex"
	"log"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// 这个文件放后台自身的安全设置：
//   1) 后台入口路径（可改，默认 /admin）
//   2) 登录失败锁定策略（按账号 / 按设备 / 按 IP）
//   3) 管理员改自己的账号和密码

// ==================== 后台入口路径 ====================

const adminPathKey = "admin_path"

var (
	adminPathRe  = regexp.MustCompile(`^/[a-zA-Z0-9_-]{2,48}$`)
	adminPathCur atomic.Value
	// 数据目录，用于写 admin_path.txt（忘了地址时用 cat 看这个文件）
	dataRoot = "data"
)

// 这些路径被别的功能占用，不能拿来当后台入口
var adminPathReserved = []string{"/api", "/ws", "/dl", "/favicon.ico", "/favicon.png", "/up", "/health"}

func adminPathFile() string { return filepath.Join(dataRoot, "admin_path.txt") }

func normalizeAdminPath(p string) string {
	p = strings.TrimSpace(p)
	if p == "" {
		return ""
	}
	if !strings.HasPrefix(p, "/") {
		p = "/" + p
	}
	return strings.TrimRight(p, "/")
}

func validAdminPath(p string) bool {
	if !adminPathRe.MatchString(p) {
		return false
	}
	for _, r := range adminPathReserved {
		if p == r || strings.HasPrefix(p, r+"/") {
			return false
		}
	}
	return true
}

// 启动时确定后台路径：优先读库里的设置，读不到再读 data/admin_path.txt，都没有就用 /admin
func initAdminPath(st *Store) string {
	p := normalizeAdminPath(st.SettingGet(adminPathKey, ""))
	if !validAdminPath(p) {
		p = ""
		if b, err := os.ReadFile(adminPathFile()); err == nil {
			if q := normalizeAdminPath(string(b)); validAdminPath(q) {
				p = q
			}
		}
	}
	if p == "" {
		p = "/admin"
	}
	_ = st.SettingSet(adminPathKey, p)
	adminPathCur.Store(p)
	_ = os.WriteFile(adminPathFile(), []byte(p+"\n"), 0o600)
	return p
}

func currentAdminPath() string {
	if v, ok := adminPathCur.Load().(string); ok && v != "" {
		return v
	}
	return "/admin"
}

// 把用户自定义的后台路径翻译回内部固定的 /admin 前缀，其余路径原样放行
func (s *Server) adminPathRewrite(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		p := currentAdminPath()
		if p != "/admin" {
			switch {
			case r.URL.Path == p || strings.HasPrefix(r.URL.Path, p+"/"):
				r.URL.Path = "/admin" + strings.TrimPrefix(r.URL.Path, p)
			case r.URL.Path == "/admin" || strings.HasPrefix(r.URL.Path, "/admin/"):
				// 换过入口以后，老地址不再存在
				http.NotFound(w, r)
				return
			}
		}
		next.ServeHTTP(w, r)
	})
}

func (s *Server) handleAdminSetPath(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Path string `json:"path"`
	}
	if err := decode(r, &req); err != nil {
		fail(w, 400, "请求格式错误")
		return
	}
	p := normalizeAdminPath(req.Path)
	if !validAdminPath(p) {
		fail(w, 400, "地址要以 / 开头，后面只能字母、数字、- 或 _，2-48 位，例如 /yx-8k3f2a")
		return
	}
	if err := s.store.SettingSet(adminPathKey, p); err != nil {
		fail(w, 500, "保存失败")
		return
	}
	adminPathCur.Store(p)
	_ = os.WriteFile(adminPathFile(), []byte(p+"\n"), 0o600)
	log.Printf("[后台] 管理入口已改为 %s", p)
	ok(w, map[string]interface{}{"path": p})
}

// ==================== 管理员改自己的账号密码 ====================

func (s *Server) handleAdminAccount(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Username    string `json:"username"`
		OldPassword string `json:"old_password"`
		NewPassword string `json:"new_password"`
	}
	if err := decode(r, &req); err != nil {
		fail(w, 400, "请求格式错误")
		return
	}
	token := adminTokenFrom(r)
	uid, okSession := s.store.GetAdminSession(token)
	if !okSession {
		fail(w, 401, "请先登录")
		return
	}
	cur, err := s.store.GetUserByID(uid)
	if err != nil || cur == nil {
		fail(w, 404, "账号不存在")
		return
	}
	_, hash, err := s.store.GetUserForAuth(cur.Username)
	if err != nil {
		fail(w, 500, "读取账号失败")
		return
	}
	if !checkPassword(hash, req.OldPassword) {
		fail(w, 400, "当前密码不对")
		return
	}

	newName := strings.TrimSpace(req.Username)
	changedName := false
	if newName != "" && newName != cur.Username {
		if !usernameRe.MatchString(newName) {
			fail(w, 400, "账号只能用字母、数字、下划线，3-32 位")
			return
		}
		if other, _, e := s.store.GetUserForAuth(newName); e == nil && other != nil && other.ID != uid {
			fail(w, 400, "这个账号已经被别人用了")
			return
		}
		if err := s.store.SetUsername(uid, newName); err != nil {
			fail(w, 500, "改账号失败")
			return
		}
		changedName = true
	}

	changedPass := false
	if req.NewPassword != "" {
		if len([]rune(req.NewPassword)) < 8 {
			fail(w, 400, "新密码至少 8 位")
			return
		}
		if req.NewPassword == req.OldPassword {
			fail(w, 400, "新密码不能和当前密码一样")
			return
		}
		h, err := hashPassword(req.NewPassword)
		if err != nil {
			fail(w, 500, "密码处理失败")
			return
		}
		if err := s.store.SetUserPassword(uid, h); err != nil {
			fail(w, 500, "改密码失败")
			return
		}
		// 别的设备上还留着的后台登录全部作废，只保留当前这个
		s.store.KeepOnlyAdminSession(uid, token)
		changedPass = true
	}

	if !changedName && !changedPass {
		fail(w, 400, "账号和密码都没改")
		return
	}
	name := cur.Username
	if changedName {
		name = newName
	}
	log.Printf("[后台] 管理员 %d 更新了账号或密码（账号改动=%v，密码改动=%v）", uid, changedName, changedPass)
	ok(w, map[string]interface{}{
		"username":     name,
		"name_changed": changedName,
		"pass_changed": changedPass,
	})
}

// ==================== 登录失败锁定 ====================

const (
	devCookieName   = "yx_dev"
	keyThreshold    = "lock_threshold"
	keyMinutes      = "lock_minutes"
	keyLockUser     = "lock_user"
	keyLockDevice   = "lock_device"
	keyLockIP       = "lock_ip"
	defaultLockTry  = 5
	defaultLockMins = 5
)

type guardCfg struct {
	Threshold  int  `json:"threshold"`
	Minutes    int  `json:"minutes"`
	LockUser   bool `json:"lock_user"`
	LockDevice bool `json:"lock_device"`
	LockIP     bool `json:"lock_ip"`
}

type failRecord struct {
	count int
	until time.Time
}

var (
	guardMu   sync.Mutex
	guardFail = map[string]*failRecord{}
)

func (s *Server) guardCfg() guardCfg {
	c := guardCfg{Threshold: defaultLockTry, Minutes: defaultLockMins, LockUser: true, LockDevice: true, LockIP: true}
	if v, err := strconv.Atoi(s.store.SettingGet(keyThreshold, "")); err == nil && v >= 2 && v <= 50 {
		c.Threshold = v
	}
	if v, err := strconv.Atoi(s.store.SettingGet(keyMinutes, "")); err == nil && v >= 1 && v <= 1440 {
		c.Minutes = v
	}
	c.LockUser = s.store.SettingGet(keyLockUser, "true") != "false"
	c.LockDevice = s.store.SettingGet(keyLockDevice, "true") != "false"
	c.LockIP = s.store.SettingGet(keyLockIP, "true") != "false"
	return c
}

func (s *Server) handleAdminGetGuard(w http.ResponseWriter, r *http.Request) {
	cfg := s.guardCfg()
	name := ""
	if uid, okS := s.store.GetAdminSession(adminTokenFrom(r)); okS {
		if u, err := s.store.GetUserByID(uid); err == nil && u != nil {
			name = u.Username
		}
	}
	ok(w, map[string]interface{}{
		"threshold":   cfg.Threshold,
		"minutes":     cfg.Minutes,
		"lock_user":   cfg.LockUser,
		"lock_device": cfg.LockDevice,
		"lock_ip":     cfg.LockIP,
		"username":    name,
	})
}

func (s *Server) handleAdminSetGuard(w http.ResponseWriter, r *http.Request) {
	var req guardCfg
	if err := decode(r, &req); err != nil {
		fail(w, 400, "请求格式错误")
		return
	}
	if req.Threshold < 2 || req.Threshold > 50 {
		fail(w, 400, "次数填 2-50 之间")
		return
	}
	if req.Minutes < 1 || req.Minutes > 1440 {
		fail(w, 400, "锁定时长填 1-1440 分钟")
		return
	}
	if !req.LockUser && !req.LockDevice && !req.LockIP {
		fail(w, 400, "至少选一种锁定方式，不然这功能等于没开")
		return
	}
	_ = s.store.SettingSet(keyThreshold, strconv.Itoa(req.Threshold))
	_ = s.store.SettingSet(keyMinutes, strconv.Itoa(req.Minutes))
	_ = s.store.SettingSet(keyLockUser, boolStr(req.LockUser))
	_ = s.store.SettingSet(keyLockDevice, boolStr(req.LockDevice))
	_ = s.store.SettingSet(keyLockIP, boolStr(req.LockIP))
	// 改了策略就把旧的失败计数清掉，免得按新规则莫名其妙被判锁定
	guardMu.Lock()
	guardFail = map[string]*failRecord{}
	guardMu.Unlock()
	log.Printf("[后台] 登录锁定策略：连错 %d 次锁 %d 分钟（账号=%v 设备=%v IP=%v）",
		req.Threshold, req.Minutes, req.LockUser, req.LockDevice, req.LockIP)
	ok(w, req)
}

// 每台浏览器发一个设备号，用来做"锁定这台设备"
func deviceID(w http.ResponseWriter, r *http.Request) string {
	if c, err := r.Cookie(devCookieName); err == nil && len(c.Value) >= 16 {
		return c.Value
	}
	buf := make([]byte, 12)
	_, _ = rand.Read(buf)
	v := hex.EncodeToString(buf)
	http.SetCookie(w, &http.Cookie{
		Name:     devCookieName,
		Value:    v,
		Path:     "/",
		HttpOnly: true,
		SameSite: http.SameSiteLaxMode,
		MaxAge:   365 * 86400,
	})
	return v
}

func guardKeysFor(cfg guardCfg, user, ip, dev string) []string {
	var ks []string
	if cfg.LockUser && user != "" {
		ks = append(ks, "u:"+strings.ToLower(user))
	}
	if cfg.LockIP && ip != "" {
		ks = append(ks, "i:"+ip)
	}
	if cfg.LockDevice && dev != "" {
		ks = append(ks, "d:"+dev)
	}
	return ks
}

func guardReason(k string) string {
	switch k[0] {
	case 'u':
		return "这个账号输错太多次，已被锁定"
	case 'i':
		return "你当前的 IP 输错太多次，已被锁定"
	default:
		return "这台设备输错太多次，已被锁定"
	}
}

// 返回还要等多少秒，以及为什么被锁
func guardBlocked(keys []string) (int, string) {
	if len(keys) == 0 {
		return 0, ""
	}
	guardMu.Lock()
	defer guardMu.Unlock()
	now := time.Now()
	for _, k := range keys {
		if fr := guardFail[k]; fr != nil && now.Before(fr.until) {
			return int(time.Until(fr.until).Seconds()) + 1, guardReason(k)
		}
	}
	return 0, ""
}

func guardAdd(cfg guardCfg, keys []string) {
	if len(keys) == 0 {
		return
	}
	guardMu.Lock()
	defer guardMu.Unlock()
	now := time.Now()
	// 顺手清掉已经过期的记录，防止 map 一直长
	if len(guardFail) > 2000 {
		for k, fr := range guardFail {
			if now.After(fr.until) && fr.count == 0 {
				delete(guardFail, k)
			}
		}
	}
	for _, k := range keys {
		fr := guardFail[k]
		if fr == nil {
			fr = &failRecord{}
			guardFail[k] = fr
		} else if !fr.until.IsZero() && now.After(fr.until) {
			// 上一轮锁定已经到期，从头开始计数
			fr.count = 0
			fr.until = time.Time{}
		}
		fr.count++
		if fr.count >= cfg.Threshold {
			fr.until = now.Add(time.Duration(cfg.Minutes) * time.Minute)
			fr.count = 0
		}
	}
}

func guardClear(keys []string) {
	if len(keys) == 0 {
		return
	}
	guardMu.Lock()
	for _, k := range keys {
		delete(guardFail, k)
	}
	guardMu.Unlock()
}

// 真实客户端 IP：只有请求来自本机（自己前面挂了反向代理）时才采信 X-Forwarded-For，
// 否则公网直连的请求可以自己伪造这个头来绕过按 IP 的限速
func clientIP(r *http.Request) string {
	host := r.RemoteAddr
	if h, _, err := net.SplitHostPort(r.RemoteAddr); err == nil {
		host = h
	}
	if ip := net.ParseIP(host); ip != nil && ip.IsLoopback() {
		if x := r.Header.Get("X-Forwarded-For"); x != "" {
			if v := strings.TrimSpace(strings.Split(x, ",")[0]); v != "" {
				return v
			}
		}
		if x := r.Header.Get("X-Real-IP"); x != "" {
			return strings.TrimSpace(x)
		}
	}
	return host
}
