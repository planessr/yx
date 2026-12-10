package main

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"log"
	"net/http"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"
)

const adminCookieName = "yx_admin"

var serverStart = time.Now()

// 登录失败限速，防止被暴力猜密码
var (
	loginMu     sync.Mutex
	loginFails  = map[string]*failRecord{}
)

type failRecord struct {
	count int
	until time.Time
}

// ==================== 管理员初始化 ====================

// 首次启动时创建管理员账号，密码优先级：环境变量 > 已有密码文件 > 随机生成
func ensureAdmin(st *Store) {
	if st.HasAnyAdmin() {
		return
	}

	username := env("ADMIN_USER", "admin")
	password := os.Getenv("ADMIN_PASSWORD")
	origin := "环境变量 ADMIN_PASSWORD"

	if password == "" {
		// 安装目录下如果已经留过密码文件，直接沿用，避免重装后密码变来变去
		if b, err := os.ReadFile("data/.admin_password"); err == nil && len(strings.TrimSpace(string(b))) >= 8 {
			password = strings.TrimSpace(string(b))
			origin = "已有密码文件"
		}
	}
	if password == "" {
		password = randomPassword(14)
		origin = "自动生成"
	}

	hash, err := hashPassword(password)
	if err != nil {
		log.Printf("[管理员] 密码加密失败: %v", err)
		return
	}
	if _, err := st.CreateAdminUser(username, hash, "管理员"); err != nil {
		log.Printf("[管理员] 创建失败: %v", err)
		return
	}

	_ = os.MkdirAll("data", 0o755)
	_ = os.WriteFile("data/.admin_password", []byte(password+"\n"), 0o600)

	log.Println("========================================")
	log.Printf("已创建管理员账号（%s）", origin)
	log.Printf("  用户名：%s", username)
	log.Printf("  密码：%s", password)
	log.Printf("  管理面板：http://<服务器地址>/admin")
	log.Printf("  密码也写在 data/.admin_password 里")
	log.Println("========================================")
}

func randomPassword(n int) string {
	const charset = "abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789"
	buf := make([]byte, n)
	if _, err := rand.Read(buf); err != nil {
		return "yingxun" + strconv.FormatInt(time.Now().Unix(), 10)
	}
	for i := range buf {
		buf[i] = charset[int(buf[i])%len(charset)]
	}
	return string(buf)
}

func newToken() string {
	buf := make([]byte, 24)
	_, _ = rand.Read(buf)
	return hex.EncodeToString(buf)
}

// ==================== 鉴权 ====================

func setAdminCookie(w http.ResponseWriter, token string, ttl time.Duration) {
	http.SetCookie(w, &http.Cookie{
		Name:     adminCookieName,
		Value:    token,
		Path:     "/",
		HttpOnly: true,
		SameSite: http.SameSiteStrictMode,
		MaxAge:   int(ttl.Seconds()),
	})
}

func clearAdminCookie(w http.ResponseWriter) {
	http.SetCookie(w, &http.Cookie{
		Name: adminCookieName, Value: "", Path: "/", HttpOnly: true, MaxAge: -1,
	})
}

func adminTokenFrom(r *http.Request) string {
	if c, err := r.Cookie(adminCookieName); err == nil {
		return c.Value
	}
	return ""
}

// 管理接口统一鉴权
func (s *Server) adminAuth(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		token := adminTokenFrom(r)
		if token == "" {
			fail(w, 401, "请先登录")
			return
		}
		uid, ok := s.store.GetAdminSession(token)
		if !ok {
			clearAdminCookie(w)
			fail(w, 401, "登录已过期，请重新登录")
			return
		}
		// 每次操作刷新有效期
		_ = s.store.CreateAdminSession(token, uid, 24*time.Hour)
		next(w, r)
	}
}

func (s *Server) handleAdminLogin(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Username string `json:"username"`
		Password string `json:"password"`
	}
	if err := decode(r, &req); err != nil {
		fail(w, 400, "请求格式错误")
		return
	}
	req.Username = strings.TrimSpace(req.Username)
	key := req.Username + "|" + clientIP(r)

	loginMu.Lock()
	if fr := loginFails[key]; fr != nil && time.Now().Before(fr.until) {
		wait := int(time.Until(fr.until).Seconds())
		loginMu.Unlock()
		fail(w, 429, fmt.Sprintf("密码错误次数过多，请 %d 秒后再试", wait))
		return
	}
	loginMu.Unlock()

	u, hash, err := s.store.GetUserForAuth(req.Username)
	if err != nil || !u.IsAdmin || !checkPassword(hash, req.Password) {
		loginMu.Lock()
		if loginFails[key] == nil {
			loginFails[key] = &failRecord{}
		}
		loginFails[key].count++
		if loginFails[key].count >= 5 {
			// 锁 5 分钟，期间即使密码正确也不放行
			loginFails[key].until = time.Now().Add(5 * time.Minute)
		}
		loginMu.Unlock()
		fail(w, 401, "用户名或密码不正确")
		return
	}
	if u.Status == "banned" {
		fail(w, 403, "该账号已被封禁")
		return
	}

	loginMu.Lock()
	delete(loginFails, key)
	loginMu.Unlock()

	token := newToken()
	if err := s.store.CreateAdminSession(token, u.ID, 24*time.Hour); err != nil {
		fail(w, 500, "登录失败")
		return
	}
	s.store.PurgeExpiredSessions()
	setAdminCookie(w, token, 24*time.Hour)
	ok(w, map[string]interface{}{"username": u.Username, "nickname": u.Nickname})
}

func (s *Server) handleAdminLogout(w http.ResponseWriter, r *http.Request) {
	if t := adminTokenFrom(r); t != "" {
		s.store.DeleteAdminSession(t)
	}
	clearAdminCookie(w)
	ok(w, map[string]bool{"done": true})
}

// ==================== 概览 ====================

func (s *Server) handleAdminOverview(w http.ResponseWriter, r *http.Request) {
	data := s.store.Stats()
	data["online"] = s.hub.OnlineCount()
	data["uptime_sec"] = int64(time.Since(serverStart).Seconds())
	data["version"] = appVersion
	ok(w, data)
}

// ==================== 用户管理 ====================

func (s *Server) handleAdminUsers(w http.ResponseWriter, r *http.Request) {
	q := strings.TrimSpace(r.URL.Query().Get("q"))
	page, _ := strconv.Atoi(r.URL.Query().Get("page"))
	if page < 1 {
		page = 1
	}
	size := 20
	list, total, err := s.store.AdminListUsers(q, (page-1)*size, size)
	if err != nil {
		fail(w, 500, "读取用户失败")
		return
	}
	for _, u := range list {
		u.Online = s.hub.Online(u.ID)
	}
	ok(w, map[string]interface{}{
		"users": list, "total": total, "page": page, "pages": (total + size - 1) / size,
	})
}

func (s *Server) handleAdminSetStatus(w http.ResponseWriter, r *http.Request) {
	var req struct {
		ID     int64  `json:"id"`
		Status string `json:"status"`
	}
	if err := decode(r, &req); err != nil {
		fail(w, 400, "请求格式错误")
		return
	}
	if req.Status != "active" && req.Status != "banned" {
		fail(w, 400, "状态只能是 active 或 banned")
		return
	}
	u, err := s.store.GetUserByID(req.ID)
	if err != nil {
		fail(w, 404, "用户不存在")
		return
	}
	if u.IsAdmin {
		fail(w, 400, "不能封禁管理员账号")
		return
	}
	if err := s.store.SetUserStatus(req.ID, req.Status); err != nil {
		fail(w, 500, "操作失败")
		return
	}
	if req.Status == "banned" {
		// 立刻踢掉他的所有连接
		s.hub.KickUser(req.ID, "账号已被管理员封禁")
	}
	ok(w, map[string]interface{}{"id": req.ID, "status": req.Status})
}

func (s *Server) handleAdminResetPassword(w http.ResponseWriter, r *http.Request) {
	var req struct {
		ID       int64  `json:"id"`
		Password string `json:"password"`
	}
	if err := decode(r, &req); err != nil {
		fail(w, 400, "请求格式错误")
		return
	}
	if len([]rune(req.Password)) < 6 {
		fail(w, 400, "密码至少 6 位")
		return
	}
	hash, err := hashPassword(req.Password)
	if err != nil {
		fail(w, 500, "密码处理失败")
		return
	}
	if err := s.store.SetUserPassword(req.ID, hash); err != nil {
		fail(w, 500, "重置失败")
		return
	}
	s.hub.KickUser(req.ID, "密码已被管理员重置，请重新登录")
	ok(w, map[string]bool{"done": true})
}

func (s *Server) handleAdminDeleteUser(w http.ResponseWriter, r *http.Request) {
	var req struct {
		ID int64 `json:"id"`
	}
	if err := decode(r, &req); err != nil {
		fail(w, 400, "请求格式错误")
		return
	}
	u, err := s.store.GetUserByID(req.ID)
	if err != nil {
		fail(w, 404, "用户不存在")
		return
	}
	if u.IsAdmin {
		fail(w, 400, "不能删除管理员账号")
		return
	}
	s.hub.KickUser(req.ID, "账号已被管理员删除")
	if err := s.store.DeleteUserCascade(req.ID); err != nil {
		fail(w, 500, "删除失败："+err.Error())
		return
	}
	ok(w, map[string]bool{"done": true})
}

// ==================== 数据清理 ====================

type cleanupConfig struct {
	Enabled    bool `json:"enabled"`
	RetainDays int  `json:"retain_days"`
	Hour       int  `json:"hour"`
	Vacuum     bool `json:"vacuum"`
}

func (s *Server) readCleanupConfig() cleanupConfig {
	def := cleanupConfig{Enabled: false, RetainDays: 90, Hour: 3, Vacuum: true}
	get := func(k, d string) string { return s.store.SettingGet(k, d) }
	cfg := cleanupConfig{
		Enabled:    get("cleanup.enabled", "false") == "true",
		RetainDays: atoiDef(get("cleanup.retain_days", "90"), def.RetainDays),
		Hour:       atoiDef(get("cleanup.hour", "3"), def.Hour),
		Vacuum:     get("cleanup.vacuum", "true") == "true",
	}
	if cfg.RetainDays < 1 {
		cfg.RetainDays = 1
	}
	if cfg.Hour < 0 || cfg.Hour > 23 {
		cfg.Hour = 3
	}
	return cfg
}

func (s *Server) handleAdminGetCleanup(w http.ResponseWriter, r *http.Request) {
	cfg := s.readCleanupConfig()
	logs, _ := s.store.ListCleanupLog(20)
	ok(w, map[string]interface{}{
		"config":     cfg,
		"last_run":   s.store.SettingGet("cleanup.last_run", ""),
		"history":    logs,
		"allow_view": s.allowViewMessages(),
	})
}

func (s *Server) handleAdminSetCleanup(w http.ResponseWriter, r *http.Request) {
	var req cleanupConfig
	if err := decode(r, &req); err != nil {
		fail(w, 400, "请求格式错误")
		return
	}
	if req.RetainDays < 1 || req.RetainDays > 3650 {
		fail(w, 400, "保留天数需在 1 到 3650 之间")
		return
	}
	if req.Hour < 0 || req.Hour > 23 {
		fail(w, 400, "执行时间需在 0 到 23 点之间")
		return
	}
	_ = s.store.SettingSet("cleanup.enabled", boolStr(req.Enabled))
	_ = s.store.SettingSet("cleanup.retain_days", strconv.Itoa(req.RetainDays))
	_ = s.store.SettingSet("cleanup.hour", strconv.Itoa(req.Hour))
	_ = s.store.SettingSet("cleanup.vacuum", boolStr(req.Vacuum))
	ok(w, s.readCleanupConfig())
}

// 立即清理
func (s *Server) handleAdminRunCleanup(w http.ResponseWriter, r *http.Request) {
	var req struct {
		RetainDays int  `json:"retain_days"`
		Vacuum     bool `json:"vacuum"`
	}
	_ = json.NewDecoder(r.Body).Decode(&req)
	if req.RetainDays < 1 || req.RetainDays > 3650 {
		req.RetainDays = s.readCleanupConfig().RetainDays
	}
	res := s.runCleanup("manual", "before", req.RetainDays, req.Vacuum)
	ok(w, res)
}

// 删除某个用户产生的全部聊天数据
func (s *Server) handleAdminCleanupUser(w http.ResponseWriter, r *http.Request) {
	var req struct {
		UserID int64 `json:"user_id"`
		Vacuum bool  `json:"vacuum"`
	}
	if err := decode(r, &req); err != nil || req.UserID == 0 {
		fail(w, 400, "缺少 user_id")
		return
	}
	if _, err := s.store.GetUserByID(req.UserID); err != nil {
		fail(w, 404, "用户不存在")
		return
	}
	_ = s.store.Checkpoint()
	before := s.store.DBSize()
	msgs, chats, err := s.store.CleanupUserMessages(req.UserID)
	if err != nil {
		fail(w, 500, "清理失败："+err.Error())
		return
	}
	after := before
	if req.Vacuum {
		after = s.store.Compact()
	} else {
		_ = s.store.Checkpoint()
		after = s.store.DBSize()
	}
	freed := before - after
	if freed < 0 {
		freed = 0
	}
	s.store.AddCleanupLog("manual", "user:"+strconv.FormatInt(req.UserID, 10), 0, msgs, chats, freed)
	ok(w, map[string]interface{}{
		"deleted_messages": msgs, "deleted_chats": chats,
		"freed_bytes": freed, "db_bytes": after,
	})
}

func (s *Server) runCleanup(trigger, scope string, retainDays int, vacuum bool) map[string]interface{} {
	cutoff := time.Now().AddDate(0, 0, -retainDays).UnixMilli()
	_ = s.store.Checkpoint()
	before := s.store.DBSize()

	msgs, chats, err := s.store.CleanupBefore(cutoff)
	if err != nil {
		return map[string]interface{}{"ok": false, "error": err.Error()}
	}

	after := before
	if vacuum {
		after = s.store.Compact()
	} else {
		_ = s.store.Checkpoint()
		after = s.store.DBSize()
	}
	freed := before - after
	if freed < 0 {
		freed = 0
	}

	s.store.AddCleanupLog(trigger, scope, retainDays, msgs, chats, freed)
	_ = s.store.SettingSet("cleanup.last_run", time.Now().Format("2006-01-02 15:04:05"))

	log.Printf("[清理] %s 完成：删除消息 %d 条、空会话 %d 个，释放 %d 字节", trigger, msgs, chats, freed)

	return map[string]interface{}{
		"deleted_messages": msgs,
		"deleted_chats":    chats,
		"freed_bytes":      freed,
		"db_bytes":         after,
	}
}

// 定时清理：每分钟看一次，到点且当天没跑过就执行
func startCleanupScheduler(s *Server) {
	go func() {
		for {
			time.Sleep(1 * time.Minute)
			cfg := s.readCleanupConfig()
			if !cfg.Enabled {
				continue
			}
			now := time.Now()
			if now.Hour() != cfg.Hour {
				continue
			}
			// 定时任务单独记日期，手动清理不算数，避免手动跑一次后当天就不自动跑了
			today := now.Format("2006-01-02")
			if s.store.SettingGet("cleanup.last_schedule", "") == today {
				continue
			}
			s.runCleanup("schedule", "before", cfg.RetainDays, cfg.Vacuum)
			_ = s.store.SettingSet("cleanup.last_schedule", today)
		}
	}()
}

// 聊天记录查看开关：环境变量强制开启优先，其次看设置
func (s *Server) allowViewMessages() bool {
	if v := strings.ToLower(os.Getenv("ADMIN_ALLOW_VIEW_MESSAGES")); v == "1" || v == "true" {
		return true
	}
	return s.store.SettingGet("admin.allow_view", "false") == "true"
}

func (s *Server) handleAdminToggleView(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Allow bool `json:"allow"`
	}
	if err := decode(r, &req); err != nil {
		fail(w, 400, "请求格式错误")
		return
	}
	_ = s.store.SettingSet("admin.allow_view", boolStr(req.Allow))
	ok(w, map[string]bool{"allow": req.Allow, "locked": os.Getenv("ADMIN_ALLOW_VIEW_MESSAGES") != ""})
}

// 会话与消息
func (s *Server) handleAdminChats(w http.ResponseWriter, r *http.Request) {
	if !s.allowViewMessages() {
		fail(w, 403, "聊天记录查看未开启，请先在上方打开开关")
		return
	}
	userID, _ := strconv.ParseInt(r.URL.Query().Get("user_id"), 10, 64)
	if userID == 0 {
		fail(w, 400, "缺少 user_id")
		return
	}
	list, err := s.store.AdminChatsOf(userID)
	if err != nil {
		fail(w, 500, "读取会话失败")
		return
	}
	ok(w, list)
}

func (s *Server) handleAdminMessages(w http.ResponseWriter, r *http.Request) {
	if !s.allowViewMessages() {
		fail(w, 403, "聊天记录查看未开启")
		return
	}
	chatID, _ := strconv.ParseInt(r.URL.Query().Get("chat_id"), 10, 64)
	if chatID == 0 {
		fail(w, 400, "缺少 chat_id")
		return
	}
	beforeID, _ := strconv.ParseInt(r.URL.Query().Get("before_id"), 10, 64)
	msgs, err := s.store.AdminMessages(chatID, beforeID, 50)
	if err != nil {
		fail(w, 500, "读取消息失败")
		return
	}
	ok(w, map[string]interface{}{
		"messages": msgs,
		"members":  s.store.ChatMemberNames(chatID),
	})
}

// ==================== 小工具 ====================

func atoiDef(s string, def int) int {
	if v, err := strconv.Atoi(strings.TrimSpace(s)); err == nil {
		return v
	}
	return def
}

func boolStr(b bool) string {
	if b {
		return "true"
	}
	return "false"
}

func clientIP(r *http.Request) string {
	if x := r.Header.Get("X-Forwarded-For"); x != "" {
		return strings.Split(x, ",")[0]
	}
	host := r.RemoteAddr
	if i := strings.LastIndex(host, ":"); i > 0 {
		return host[:i]
	}
	return host
}

func min(a, b int) int {
	if a < b {
		return a
	}
	return b
}