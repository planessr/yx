package main

import (
	"crypto/rand"
	"log"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
)

// ==================== 表结构 ====================

func (s *Store) emailMigrate() error {
	stmts := []string{
		`ALTER TABLE users ADD COLUMN email TEXT NOT NULL DEFAULT ''`,
		`ALTER TABLE users ADD COLUMN email_verified INTEGER NOT NULL DEFAULT 0`,
		`ALTER TABLE users ADD COLUMN secure_login INTEGER NOT NULL DEFAULT 1`,
		`CREATE UNIQUE INDEX IF NOT EXISTS idx_users_email ON users(email) WHERE email <> ''`,
		`CREATE TABLE IF NOT EXISTS email_codes(
			id         INTEGER PRIMARY KEY AUTOINCREMENT,
			email      TEXT NOT NULL,
			purpose    TEXT NOT NULL,
			code_hash  TEXT NOT NULL,
			user_id    INTEGER NOT NULL DEFAULT 0,
			created_at INTEGER NOT NULL,
			expires_at INTEGER NOT NULL,
			attempts   INTEGER NOT NULL DEFAULT 0,
			used       INTEGER NOT NULL DEFAULT 0
		)`,
		`CREATE INDEX IF NOT EXISTS idx_codes_email ON email_codes(email, purpose)`,
		`CREATE TABLE IF NOT EXISTS trusted_devices(
			id         INTEGER PRIMARY KEY AUTOINCREMENT,
			user_id    INTEGER NOT NULL,
			device_id  TEXT NOT NULL,
			name       TEXT NOT NULL DEFAULT '',
			created_at INTEGER NOT NULL,
			last_seen  INTEGER NOT NULL,
			UNIQUE(user_id, device_id)
		)`,
		`CREATE TABLE IF NOT EXISTS login_tickets(
			ticket     TEXT PRIMARY KEY,
			user_id    INTEGER NOT NULL,
			device_id  TEXT NOT NULL,
			device_name TEXT NOT NULL DEFAULT '',
			expires_at INTEGER NOT NULL,
			used       INTEGER NOT NULL DEFAULT 0
		)`,
	}
	for _, q := range stmts {
		if _, err := s.db.Exec(q); err != nil {
			// ALTER 重复执行会报重复列，忽略即可；表已存在同理
			if !strings.Contains(err.Error(), "duplicate column") &&
				!strings.Contains(err.Error(), "already exists") {
				return fmt.Errorf("邮箱相关建表失败：%w", err)
			}
		}
	}
	return nil
}

// ==================== 工具 ====================

var emailRe = regexp.MustCompile(`^[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}$`)

func normEmail(s string) string { return strings.ToLower(strings.TrimSpace(s)) }

func maskEmail(e string) string {
	at := strings.IndexByte(e, '@')
	if at <= 0 {
		return e
	}
	name := e[:at]
	if len(name) <= 2 {
		return name[:1] + "***" + e[at:]
	}
	return name[:2] + "***" + e[at:]
}

func sixDigits() string {
	b := make([]byte, 4)
	_, _ = rand.Read(b)
	n := int(b[0])<<16 | int(b[1])<<8 | int(b[2])
	return fmt.Sprintf("%06d", n%1000000)
}

func codeHash(email, purpose, code string) string {
	sum := sha256.Sum256([]byte(email + "|" + purpose + "|" + code + "|" + string(jwtSecret)))
	return hex.EncodeToString(sum[:])
}

// ==================== 白 / 黑名单 ====================

func splitLines(raw string) []string {
	var out []string
	for _, line := range strings.FieldsFunc(raw, func(r rune) bool {
		return r == '\n' || r == '\r' || r == ',' || r == ';' || r == ' '
	}) {
		v := strings.ToLower(strings.TrimSpace(line))
		v = strings.TrimPrefix(v, "@")
		if v != "" {
			out = append(out, v)
		}
	}
	return out
}

func emailMatches(addr string, rules []string) bool {
	addr = strings.ToLower(addr)
	at := strings.LastIndexByte(addr, '@')
	domain := ""
	if at >= 0 {
		domain = addr[at+1:]
	}
	for _, r := range rules {
		if r == addr {
			return true
		}
		if domain != "" && (domain == r || strings.HasSuffix(domain, "."+r)) {
			return true
		}
		// 支持 *.example.com 这种写法
		if strings.HasPrefix(r, "*.") && domain != "" && strings.HasSuffix(domain, r[1:]) {
			return true
		}
	}
	return false
}

// 能不能用这个邮箱注册 / 绑定：白名单非空时只放白名单；黑名单优先级最高
func (s *Server) emailAllowed(addr string) (bool, string) {
	white := splitLines(s.store.SettingGet("reg_email_whitelist", ""))
	black := splitLines(s.store.SettingGet("reg_email_blacklist", ""))
	if emailMatches(addr, black) {
		return false, "这个邮箱所在的邮箱服务不在允许范围内"
	}
	if len(white) > 0 && !emailMatches(addr, white) {
		return false, "这个邮箱所在的邮箱服务不在允许范围内"
	}
	return true, ""
}

// ==================== 发码限流 ====================

var codeRLMu sync.Mutex
var codeRLByIP = map[string][]int64{}

func (s *Server) ipRateOK(ip string) bool {
	now := time.Now().Unix()
	codeRLMu.Lock()
	defer codeRLMu.Unlock()
	keep := make([]int64, 0, len(codeRLByIP[ip]))
	for _, ts := range codeRLByIP[ip] {
		if now-ts < 3600 {
			keep = append(keep, ts)
		}
	}
	if len(keep) >= 20 {
		codeRLByIP[ip] = keep
		return false
	}
	codeRLByIP[ip] = append(keep, now)
	return true
}

// 同一邮箱 60 秒一次、每小时 5 次
func (s *Server) emailRateOK(email string) (bool, int) {
	var last int64
	_ = s.store.db.QueryRow(`SELECT COALESCE(MAX(created_at),0) FROM email_codes WHERE email=?`, email).Scan(&last)
	if last > 0 && nowMS()-last < 60_000 {
		return false, int((60_000 - (nowMS() - last)) / 1000)
	}
	var cnt int
	_ = s.store.db.QueryRow(`SELECT COUNT(*) FROM email_codes WHERE email=? AND created_at>?`,
		email, nowMS()-3600_000).Scan(&cnt)
	if cnt >= 5 {
		return false, 3600
	}
	return true, 0
}

// 发一个验证码：先写库，再发信；发信失败就把这行删掉，别占限流额度
func (s *Server) issueCode(email, purpose string, userID int64) error {
	code := sixDigits()
	ts := nowMS()
	res, err := s.store.db.Exec(`INSERT INTO email_codes(email,purpose,code_hash,user_id,created_at,expires_at)
		VALUES(?,?,?,?,?,?)`, email, purpose, codeHash(email, purpose, code), userID, ts, ts+10*60*1000)
	if err != nil {
		return fmt.Errorf("验证码保存失败")
	}
	id, _ := res.LastInsertId()

	// 本地联调用：没配邮局时把验证码打到日志里，别把开发流程卡死
	if !s.mailConfig().ready() && env("MAIL_DEV_LOG", "0") == "1" {
		log.Printf("[验证码·本地] %s %s -> %s", purpose, email, code)
		return nil
	}

	subject, body := s.renderMail(purpose, code, 10)
	if err := s.sendMail(email, subject, body); err != nil {
		_, _ = s.store.db.Exec(`DELETE FROM email_codes WHERE id=?`, id)
		logMailErr("发送验证码 "+email, err)
		return fmt.Errorf("邮件没发出去：%v", err)
	}
	return nil
}

// 校验验证码：错 5 次作废，用过即失效
func (s *Server) checkCode(email, purpose, code string) bool {
	email = normEmail(email)
	var id int64
	var hash string
	var attempts, used int
	var expires int64
	err := s.store.db.QueryRow(`SELECT id,code_hash,attempts,used,expires_at FROM email_codes
		WHERE email=? AND purpose=? ORDER BY id DESC LIMIT 1`, email, purpose).
		Scan(&id, &hash, &attempts, &used, &expires)
	if err != nil || used == 1 {
		return false
	}
	if nowMS() > expires || attempts >= 5 {
		return false
	}
	if hash != codeHash(email, purpose, code) {
		_, _ = s.store.db.Exec(`UPDATE email_codes SET attempts=attempts+1 WHERE id=?`, id)
		return false
	}
	_, _ = s.store.db.Exec(`UPDATE email_codes SET used=1 WHERE id=?`, id)
	return true
}

// ==================== 用户邮箱相关 ====================

func (s *Store) UserEmail(userID int64) (email string, verified bool, secure bool) {
	var ver, sec int
	_ = s.db.QueryRow(`SELECT COALESCE(email,''),COALESCE(email_verified,0),COALESCE(secure_login,1)
		FROM users WHERE id=?`, userID).Scan(&email, &ver, &sec)
	return email, ver == 1, sec == 1
}

func (s *Store) GetUserByEmail(email string) (*User, error) {
	var u User
	var isAdmin int
	err := s.db.QueryRow(`SELECT id,username,nickname,avatar,created_at,last_seen,
		COALESCE(status,'active'),COALESCE(is_admin,0),
		COALESCE(age,0),COALESCE(region,''),COALESCE(gender,''),
		COALESCE(email,''),COALESCE(email_verified,0),COALESCE(secure_login,1)
		FROM users WHERE email=? AND email<>''`, normEmail(email)).
		Scan(&u.ID, &u.Username, &u.Nickname, &u.Avatar, &u.CreatedAt, &u.LastSeen, &u.Status, &isAdmin,
			&u.Age, &u.Region, &u.Gender, &u.emailRaw, &u.emailVerified, &u.SecureLogin)
	if err != nil {
		return nil, err
	}
	u.IsAdmin = isAdmin == 1
	u.fillEmail()
	return &u, nil
}

func (s *Store) SetUserEmail(userID int64, email string) error {
	_, err := s.db.Exec(`UPDATE users SET email=?, email_verified=1 WHERE id=?`, normEmail(email), userID)
	return err
}

func (s *Store) SetSecureLogin(userID int64, on bool) error {
	v := 0
	if on {
		v = 1
	}
	_, err := s.db.Exec(`UPDATE users SET secure_login=? WHERE id=?`, v, userID)
	return err
}

// ==================== 设备信任 ====================

func (s *Store) DeviceTrusted(userID int64, deviceID string) bool {
	if deviceID == "" {
		return true // 老客户端不带设备号，别把它挡在门外
	}
	var n int
	_ = s.db.QueryRow(`SELECT COUNT(*) FROM trusted_devices WHERE user_id=? AND device_id=?`,
		userID, deviceID).Scan(&n)
	return n > 0
}

func (s *Store) TrustDevice(userID int64, deviceID, name string) {
	if strings.TrimSpace(deviceID) == "" {
		return
	}
	ts := nowMS()
	_, _ = s.db.Exec(`INSERT INTO trusted_devices(user_id,device_id,name,created_at,last_seen)
		VALUES(?,?,?,?,?)
		ON CONFLICT(user_id,device_id) DO UPDATE SET last_seen=excluded.last_seen,
			name=CASE WHEN excluded.name<>'' THEN excluded.name ELSE trusted_devices.name END`,
		userID, deviceID, name, ts, ts)
}

type DeviceRow struct {
	DeviceID  string `json:"device_id"`
	Name      string `json:"name"`
	CreatedAt int64  `json:"created_at"`
	LastSeen  int64  `json:"last_seen"`
}

func (s *Store) ListDevices(userID int64) []DeviceRow {
	rows, err := s.db.Query(`SELECT device_id,name,created_at,last_seen FROM trusted_devices
		WHERE user_id=? ORDER BY last_seen DESC`, userID)
	if err != nil {
		return nil
	}
	defer rows.Close()
	out := []DeviceRow{}
	for rows.Next() {
		var d DeviceRow
		if rows.Scan(&d.DeviceID, &d.Name, &d.CreatedAt, &d.LastSeen) == nil {
			out = append(out, d)
		}
	}
	return out
}

func (s *Store) RemoveDevice(userID int64, deviceID string) {
	_, _ = s.db.Exec(`DELETE FROM trusted_devices WHERE user_id=? AND device_id=?`, userID, deviceID)
}

// ==================== 新设备验证票据 ====================

func (s *Server) newLoginTicket(userID int64, deviceID, deviceName string) string {
	b := make([]byte, 16)
	_, _ = rand.Read(b)
	tk := hex.EncodeToString(b)
	_, _ = s.store.db.Exec(`INSERT INTO login_tickets(ticket,user_id,device_id,device_name,expires_at)
		VALUES(?,?,?,?,?)`, tk, userID, deviceID, deviceName, nowMS()+10*60*1000)
	return tk
}

type loginTicket struct {
	UserID     int64
	DeviceID   string
	DeviceName string
}

func (s *Server) takeLoginTicket(tk string) (*loginTicket, bool) {
	var t loginTicket
	var exp int64
	var used int
	err := s.store.db.QueryRow(`SELECT user_id,device_id,device_name,expires_at,used FROM login_tickets WHERE ticket=?`, tk).
		Scan(&t.UserID, &t.DeviceID, &t.DeviceName, &exp, &used)
	if err != nil || used == 1 || nowMS() > exp {
		return nil, false
	}
	_, _ = s.store.db.Exec(`UPDATE login_tickets SET used=1 WHERE ticket=?`, tk)
	return &t, true
}

// ==================== 接口：发验证码（未登录可用） ====================

func (s *Server) handleEmailCode(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Email   string `json:"email"`
		Purpose string `json:"purpose"`
	}
	if err := decode(r, &req); err != nil {
		fail(w, 400, "请求格式错误")
		return
	}
	email := normEmail(req.Email)
	if !emailRe.MatchString(email) {
		fail(w, 400, "邮箱格式不对")
		return
	}
	if !s.ipRateOK(clientIP(r)) {
		fail(w, 429, "请求太频繁，过一会儿再试")
		return
	}
	if okRate, wait := s.emailRateOK(email); !okRate {
		fail(w, 429, fmt.Sprintf("刚发过验证码，%d 秒后再试", wait))
		return
	}

	switch req.Purpose {
	case "register":
		if allowed, reason := s.emailAllowed(email); !allowed {
			fail(w, 403, reason)
			return
		}
		if _, err := s.store.GetUserByEmail(email); err == nil {
			fail(w, 409, "这个邮箱已经注册过了，直接登录就行")
			return
		}
	case "login":
		if _, err := s.store.GetUserByEmail(email); err != nil {
			fail(w, 404, "这个邮箱还没注册")
			return
		}
	case "reset":
		// 不暴露账号是否存在：存在才真发，不存在也返回成功
		if _, err := s.store.GetUserByEmail(email); err != nil {
			ok(w, map[string]interface{}{"sent": true, "email": maskEmail(email)})
			return
		}
	default:
		fail(w, 400, "用途不对")
		return
	}

	if err := s.issueCode(email, req.Purpose, 0); err != nil {
		fail(w, 500, err.Error())
		return
	}
	ok(w, map[string]interface{}{"sent": true, "email": maskEmail(email), "ttl": 600})
}

// 登录后才能发的码：换绑旧邮箱、修改密码、绑定新邮箱
func (s *Server) handleMeEmailCode(w http.ResponseWriter, r *http.Request) {
	me := uid(r)
	var req struct {
		Purpose string `json:"purpose"`
		Email   string `json:"email"`
	}
	if err := decode(r, &req); err != nil {
		fail(w, 400, "请求格式错误")
		return
	}
	cur, verified, _ := s.store.UserEmail(me)
	target := cur
	switch req.Purpose {
	case "bind_old", "password":
		if !verified || cur == "" {
			fail(w, 400, "还没绑定邮箱")
			return
		}
	case "bind_new":
		target = normEmail(req.Email)
		if !emailRe.MatchString(target) {
			fail(w, 400, "邮箱格式不对")
			return
		}
		if allowed, reason := s.emailAllowed(target); !allowed {
			fail(w, 403, reason)
			return
		}
		if target == cur {
			fail(w, 400, "这就是当前绑定的邮箱")
			return
		}
		if other, err := s.store.GetUserByEmail(target); err == nil && other.ID != me {
			fail(w, 409, "这个邮箱被别的账号用了")
			return
		}
	default:
		fail(w, 400, "用途不对")
		return
	}
	if !s.ipRateOK(clientIP(r)) {
		fail(w, 429, "请求太频繁，过一会儿再试")
		return
	}
	if okRate, wait := s.emailRateOK(target); !okRate {
		fail(w, 429, fmt.Sprintf("刚发过验证码，%d 秒后再试", wait))
		return
	}
	if err := s.issueCode(target, req.Purpose, me); err != nil {
		fail(w, 500, err.Error())
		return
	}
	ok(w, map[string]interface{}{"sent": true, "email": maskEmail(target), "ttl": 600})
}

// ==================== 接口：邮箱验证码登录 ====================

func (s *Server) handleEmailLogin(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Email      string `json:"email"`
		Code       string `json:"code"`
		DeviceID   string `json:"device_id"`
		DeviceName string `json:"device_name"`
	}
	if err := decode(r, &req); err != nil {
		fail(w, 400, "请求格式错误")
		return
	}
	email := normEmail(req.Email)
	if !s.checkCode(email, "login", strings.TrimSpace(req.Code)) {
		fail(w, 401, "验证码不对或已过期")
		return
	}
	u, err := s.store.GetUserByEmail(email)
	if err != nil {
		fail(w, 404, "这个邮箱还没注册")
		return
	}
	if u.Status == "banned" {
		fail(w, 403, "账号已被封禁，请联系管理员")
		return
	}
	// 能用邮箱验证码登录，说明邮箱是本人的，这台设备直接信任
	s.store.TrustDevice(u.ID, req.DeviceID, req.DeviceName)
	s.finishLogin(w, u)
}

// ==================== 接口：新设备二次验证 ====================

func (s *Server) handleLoginVerify(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Ticket     string `json:"ticket"`
		Code       string `json:"code"`
		DeviceID   string `json:"device_id"`
		DeviceName string `json:"device_name"`
	}
	if err := decode(r, &req); err != nil {
		fail(w, 400, "请求格式错误")
		return
	}
	t, okT := s.takeLoginTicket(strings.TrimSpace(req.Ticket))
	if !okT {
		fail(w, 400, "这次验证超时了，重新登录一次")
		return
	}
	u, err := s.store.GetUserByID(t.UserID)
	if err != nil {
		fail(w, 404, "用户不存在")
		return
	}
	email, verified, _ := s.store.UserEmail(u.ID)
	if !verified || email == "" {
		fail(w, 400, "这个账号没绑定邮箱")
		return
	}
	if !s.checkCode(email, "device", strings.TrimSpace(req.Code)) {
		fail(w, 401, "验证码不对或已过期")
		return
	}
	s.store.TrustDevice(u.ID, firstNonEmpty(req.DeviceID, t.DeviceID), firstNonEmpty(req.DeviceName, t.DeviceName))
	s.finishLogin(w, u)
}

func firstNonEmpty(a, b string) string {
	if strings.TrimSpace(a) != "" {
		return a
	}
	return b
}

// 统一收尾：踢掉老设备、开新会话、返回 token
func (s *Server) finishLogin(w http.ResponseWriter, u *User) {
	if s.hub.Online(u.ID) {
		s.hub.KickUser(u.ID, "你的账号在另一台设备上登录了")
	}
	sid := s.newSession(u.ID)
	tok, _ := signToken(u.ID, sid)
	s.store.ShowBroadcastChats(u.ID)
	u.Online = s.hub.Online(u.ID)
	u.fillEmail()
	ok(w, map[string]interface{}{"token": tok, "user": u})
}

// ==================== 接口：找回密码 ====================

func (s *Server) handlePasswordReset(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Email       string `json:"email"`
		Code        string `json:"code"`
		NewPassword string `json:"new_password"`
	}
	if err := decode(r, &req); err != nil {
		fail(w, 400, "请求格式错误")
		return
	}
	email := normEmail(req.Email)
	if len(req.NewPassword) < 6 {
		fail(w, 400, "密码至少 6 位")
		return
	}
	if !s.checkCode(email, "reset", strings.TrimSpace(req.Code)) {
		fail(w, 401, "验证码不对或已过期")
		return
	}
	u, err := s.store.GetUserByEmail(email)
	if err != nil {
		fail(w, 400, "验证码不对或已过期")
		return
	}
	hash, err := hashPassword(req.NewPassword)
	if err != nil {
		fail(w, 500, "密码处理失败")
		return
	}
	if _, err := s.store.db.Exec(`UPDATE users SET password_hash=? WHERE id=?`, hash, u.ID); err != nil {
		fail(w, 500, "保存失败")
		return
	}
	_ = s.store.SetSetting(sidKey(u.ID), newInviteCode()) // 所有设备下线，用新密码重新登
	ok(w, map[string]interface{}{"ok": true})
}

// ==================== 接口：绑定 / 换绑邮箱 ====================

func (s *Server) handleBindEmail(w http.ResponseWriter, r *http.Request) {
	me := uid(r)
	var req struct {
		OldCode string `json:"old_code"`
		NewEmail string `json:"new_email"`
		NewCode string `json:"new_code"`
	}
	if err := decode(r, &req); err != nil {
		fail(w, 400, "请求格式错误")
		return
	}
	cur, verified, _ := s.store.UserEmail(me)
	newEmail := normEmail(req.NewEmail)
	if !emailRe.MatchString(newEmail) {
		fail(w, 400, "邮箱格式不对")
		return
	}
	if verified && cur != "" {
		if !s.checkCode(cur, "bind_old", strings.TrimSpace(req.OldCode)) {
			fail(w, 401, "旧邮箱验证码不对或已过期")
			return
		}
	}
	if !s.checkCode(newEmail, "bind_new", strings.TrimSpace(req.NewCode)) {
		fail(w, 401, "新邮箱验证码不对或已过期")
		return
	}
	if allowed, reason := s.emailAllowed(newEmail); !allowed {
		fail(w, 403, reason)
		return
	}
	if other, err := s.store.GetUserByEmail(newEmail); err == nil && other.ID != me {
		fail(w, 409, "这个邮箱被别的账号用了")
		return
	}
	if err := s.store.SetUserEmail(me, newEmail); err != nil {
		fail(w, 500, "保存失败")
		return
	}
	// 换绑属于敏感操作：其它设备下线，只留当前这台
	_ = s.store.SetSetting(sidKey(me), newInviteCode())
	ok(w, map[string]interface{}{"ok": true, "email": maskEmail(newEmail)})
}

// ==================== 接口：新设备验证开关 ====================

func (s *Server) handleSecuritySwitch(w http.ResponseWriter, r *http.Request) {
	me := uid(r)
	var req struct {
		SecureLogin *bool `json:"secure_login"`
	}
	if err := decode(r, &req); err != nil || req.SecureLogin == nil {
		fail(w, 400, "请求格式错误")
		return
	}
	email, verified, _ := s.store.UserEmail(me)
	if *req.SecureLogin && (!verified || email == "") {
		fail(w, 400, "先绑定邮箱才能开启")
		return
	}
	if err := s.store.SetSecureLogin(me, *req.SecureLogin); err != nil {
		fail(w, 500, "保存失败")
		return
	}
	ok(w, map[string]interface{}{"secure_login": *req.SecureLogin})
}

// ==================== 接口：登录设备列表 ====================

func (s *Server) handleListDevices(w http.ResponseWriter, r *http.Request) {
	ok(w, map[string]interface{}{"devices": s.store.ListDevices(uid(r))})
}

func (s *Server) handleRemoveDevice(w http.ResponseWriter, r *http.Request) {
	var req struct {
		DeviceID string `json:"device_id"`
	}
	if err := decode(r, &req); err != nil || strings.TrimSpace(req.DeviceID) == "" {
		fail(w, 400, "请求格式错误")
		return
	}
	s.store.RemoveDevice(uid(r), req.DeviceID)
	ok(w, map[string]interface{}{"ok": true})
}

// ==================== 接口：注册与登录的配置（客户端要知道邀请码要不要填） ====================

func (s *Server) handleAuthConfig(w http.ResponseWriter, r *http.Request) {
	ok(w, map[string]interface{}{
		"invite_required": s.store.SettingGet("invite_required", "1") == "1",
		"email_required":  true,
		"mail_ready":      s.mailConfig().ready(),
	})
}

// 管理面板：读 / 存邮箱配置
func (s *Server) handleAdminMailGet(w http.ResponseWriter, r *http.Request) {
	cfg := s.mailConfig()
	pass := cfg.Pass
	if pass != "" {
		pass = "******"
	}
	ok(w, map[string]interface{}{
		"config": map[string]interface{}{
			"host": cfg.Host, "port": cfg.Port, "tls": cfg.TLS,
			"user": cfg.User, "pass": pass, "from": cfg.From,
			"from_name": cfg.FromName, "daily_limit": cfg.DailyLimit,
		},
		"invite_required": s.store.SettingGet("invite_required", "1") == "1",
		"whitelist":       s.store.SettingGet("reg_email_whitelist", ""),
		"blacklist":       s.store.SettingGet("reg_email_blacklist", ""),
		"sent_today":      s.store.SettingGet("mail_sent_count", "0"),
		"site_url":        s.store.SettingGet("mail_site_url", ""),
		"ready":           cfg.ready(),
	})
}

func (s *Server) handleAdminMailSave(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Host           string `json:"host"`
		Port           int    `json:"port"`
		TLS            string `json:"tls"`
		User           string `json:"user"`
		Pass           string `json:"pass"`
		From           string `json:"from"`
		FromName       string `json:"from_name"`
		DailyLimit     int    `json:"daily_limit"`
		InviteRequired *bool  `json:"invite_required"`
		Whitelist      *string `json:"whitelist"`
		Blacklist      *string `json:"blacklist"`
		SiteURL        *string `json:"site_url"`
	}
	if err := decode(r, &req); err != nil {
		fail(w, 400, "请求格式错误")
		return
	}
	set := func(k, v string) { _ = s.store.SettingSet(k, v) }
	set("smtp_host", strings.TrimSpace(req.Host))
	if req.Port > 0 {
		set("smtp_port", strconv.Itoa(req.Port))
	}
	if req.TLS != "" {
		set("smtp_tls", req.TLS)
	}
	set("smtp_user", strings.TrimSpace(req.User))
	if req.Pass != "" && req.Pass != "******" {
		set("smtp_pass", req.Pass)
	}
	set("smtp_from", strings.TrimSpace(req.From))
	if req.FromName != "" {
		set("smtp_from_name", req.FromName)
	}
	if req.DailyLimit > 0 {
		set("mail_daily_limit", strconv.Itoa(req.DailyLimit))
	}
	if req.InviteRequired != nil {
		if *req.InviteRequired {
			set("invite_required", "1")
		} else {
			set("invite_required", "0")
		}
	}
	if req.Whitelist != nil {
		set("reg_email_whitelist", strings.TrimSpace(*req.Whitelist))
	}
	if req.SiteURL != nil {
		set("mail_site_url", strings.TrimSpace(*req.SiteURL))
	}
	if req.Blacklist != nil {
		set("reg_email_blacklist", strings.TrimSpace(*req.Blacklist))
	}
	ok(w, map[string]interface{}{"ok": true})
}

func (s *Server) handleAdminMailTest(w http.ResponseWriter, r *http.Request) {
	var req struct {
		To string `json:"to"`
	}
	if err := decode(r, &req); err != nil {
		fail(w, 400, "请求格式错误")
		return
	}
	to := normEmail(req.To)
	if !emailRe.MatchString(to) {
		fail(w, 400, "邮箱格式不对")
		return
	}
	subject, body := s.renderMail("test", "123456", 10)
	if err := s.sendMail(to, subject, body); err != nil {
		fail(w, 500, err.Error())
		return
	}
	ok(w, map[string]interface{}{"ok": true, "to": maskEmail(to)})
}

// ==================== 管理面板：邮件模板 ====================

func (s *Server) handleAdminMailTemplates(w http.ResponseWriter, r *http.Request) {
	list := []map[string]interface{}{}
	for _, p := range mailPurposes {
		cur := s.mailTpl(p.Key)
		def := defaultTpl(p.Key)
		list = append(list, map[string]interface{}{
			"purpose": p.Key, "name": p.Name,
			"subject": cur.Subject, "body": cur.Body,
			"default_subject": def.Subject, "default_body": def.Body,
		})
	}
	vars := []map[string]string{}
	for _, v := range mailTplVars {
		vars = append(vars, map[string]string{"key": v.Key, "label": v.Label})
	}
	ok(w, map[string]interface{}{"templates": list, "vars": vars,
		"logo": s.store.SettingGet("mail_logo", ""),
		"site_url": s.store.SettingGet("mail_site_url", "")})
}

func (s *Server) handleAdminMailTemplateSave(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Purpose string `json:"purpose"`
		Subject string `json:"subject"`
		Body    string `json:"body"`
		Logo    *string `json:"logo"`
		Reset   bool   `json:"reset"`
	}
	if err := decode(r, &req); err != nil {
		fail(w, 400, "请求格式错误")
		return
	}
	if req.Logo != nil {
		_ = s.store.SettingSet("mail_logo", strings.TrimSpace(*req.Logo))
	}
	if req.Purpose != "" {
		valid := false
		for _, p := range mailPurposes {
			if p.Key == req.Purpose {
				valid = true
			}
		}
		if !valid {
			fail(w, 400, "未知的邮件类型")
			return
		}
		if req.Reset {
			_ = s.store.SettingSet("mail_subject_"+req.Purpose, "")
			_ = s.store.SettingSet("mail_body_"+req.Purpose, "")
		} else {
			_ = s.store.SettingSet("mail_subject_"+req.Purpose, strings.TrimSpace(req.Subject))
			_ = s.store.SettingSet("mail_body_"+req.Purpose, req.Body)
		}
	}
	ok(w, map[string]interface{}{"ok": true})
}

// 预览：用面板上当前（可能还没保存）的标题正文渲染一封，返回 HTML 给 iframe
func (s *Server) handleAdminMailPreview(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Purpose string `json:"purpose"`
		Subject string `json:"subject"`
		Body    string `json:"body"`
		Code    string `json:"code"`
	}
	if err := decode(r, &req); err != nil {
		fail(w, 400, "请求格式错误")
		return
	}
	if req.Purpose == "" {
		req.Purpose = "register"
	}
	tpl := s.mailTpl(req.Purpose)
	if strings.TrimSpace(req.Subject) != "" {
		tpl.Subject = req.Subject
	}
	if strings.TrimSpace(req.Body) != "" {
		tpl.Body = req.Body
	}
	code := strings.TrimSpace(req.Code)
	if code == "" {
		code = "123456"
	}
	subject, html := s.renderMailWith(tpl, req.Purpose, code, 10)
	ok(w, map[string]interface{}{"subject": subject, "html": html})
}
