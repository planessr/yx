package main

import (
	"crypto/tls"
	"encoding/base64"
	"errors"
	"fmt"
	"log"
	"net"
	"net/smtp"
	"strconv"
	"strings"
	"sync"
	"time"
)

// 邮局配置存在设置表里，管理面板上改，改完立刻生效，不用重启也不用登服务器。

type MailConfig struct {
	Host       string `json:"host"`
	Port       int    `json:"port"`
	TLS        string `json:"tls"` // ssl / starttls / none
	User       string `json:"user"`
	Pass       string `json:"pass"`
	From       string `json:"from"`
	FromName   string `json:"from_name"`
	DailyLimit int    `json:"daily_limit"`
}

func (s *Server) mailConfig() MailConfig {
	port, _ := strconv.Atoi(s.store.SettingGet("smtp_port", "465"))
	limit, _ := strconv.Atoi(s.store.SettingGet("mail_daily_limit", "500"))
	cfg := MailConfig{
		Host:       s.store.SettingGet("smtp_host", ""),
		Port:       port,
		TLS:        s.store.SettingGet("smtp_tls", "auto"),
		User:       s.store.SettingGet("smtp_user", ""),
		Pass:       s.store.SettingGet("smtp_pass", ""),
		From:       s.store.SettingGet("smtp_from", ""),
		FromName:   s.store.SettingGet("smtp_from_name", "萤讯"),
		DailyLimit: limit,
	}
	if cfg.From == "" {
		cfg.From = cfg.User
	}
	if cfg.Port == 0 {
		cfg.Port = 465
	}
	if cfg.DailyLimit <= 0 {
		cfg.DailyLimit = 500
	}
	return cfg
}

func (c MailConfig) ready() bool {
	return c.Host != "" && c.From != ""
}

var mailSendMu sync.Mutex

// 今日已发多少封，防止额度被打爆
func (s *Server) mailQuotaLeft(cfg MailConfig) int {
	today := time.Now().Format("2006-01-02")
	if s.store.SettingGet("mail_sent_date", "") != today {
		_ = s.store.SettingSet("mail_sent_date", today)
		_ = s.store.SettingSet("mail_sent_count", "0")
		return cfg.DailyLimit
	}
	used, _ := strconv.Atoi(s.store.SettingGet("mail_sent_count", "0"))
	return cfg.DailyLimit - used
}

func (s *Server) mailCountOne() {
	used, _ := strconv.Atoi(s.store.SettingGet("mail_sent_count", "0"))
	_ = s.store.SettingSet("mail_sent_count", strconv.Itoa(used+1))
}

// 发一封邮件。返回 error 时上层把原因带给管理面板，方便对着日志排查。
func (s *Server) sendMail(to, subject, html string) error {
	cfg := s.mailConfig()
	if !cfg.ready() {
		return errors.New("还没配置邮局（主机 / 发信地址）")
	}
	if s.mailQuotaLeft(cfg) <= 0 {
		return errors.New("今天的发信额度用完了")
	}

	mailSendMu.Lock()
	defer mailSendMu.Unlock()

	from := cfg.From
	fromName := cfg.FromName
	if fromName == "" {
		fromName = "萤讯"
	}
	header := map[string]string{
		"From":         fmt.Sprintf("=?UTF-8?B?%s?= <%s>", b64(fromName), from),
		"To":           to,
		"Subject":      fmt.Sprintf("=?UTF-8?B?%s?=", b64(subject)),
		"MIME-Version": "1.0",
		"Content-Type": "text/html; charset=UTF-8",
		"Date":         time.Now().Format(time.RFC1123Z),
	}
	var sb strings.Builder
	for k, v := range header {
		sb.WriteString(k + ": " + v + "\r\n")
	}
	sb.WriteString("\r\n")
	sb.WriteString(html)

	if err := smtpDeliver(cfg, to, sb.String()); err != nil {
		return err
	}
	s.mailCountOne()
	return nil
}

// 加密方式：ssl（465 一上来就加密）/ starttls（25、2525 先连再升级）/ none（不强制）
// 面板里存的是用户选的词，这里统一成上面三种，认不出来的按端口猜。
func mailMode(cfg MailConfig) string {
	switch strings.ToLower(strings.TrimSpace(cfg.TLS)) {
	case "ssl", "smtps", "implicit", "465":
		return "ssl"
	case "none", "no", "plain", "不加密":
		return "none"
	case "starttls", "tls", "start", "2525", "587":
		return "starttls"
	}
	if cfg.Port == 465 {
		return "ssl"
	}
	return "starttls"
}

// 跟邮局打招呼时自报的域名。用 localhost 有的邮局直接拒，用发件地址的域名最稳。
func heloName(cfg MailConfig) string {
	if i := strings.LastIndex(cfg.From, "@"); i >= 0 && i+1 < len(cfg.From) {
		if d := strings.TrimSpace(cfg.From[i+1:]); d != "" {
			return d
		}
	}
	return cfg.Host
}

// LOGIN 认证：Postal 这类邮局常用，Go 标准库只自带 PLAIN
type loginAuth struct{ user, pass string }

func (a *loginAuth) Start(*smtp.ServerInfo) (string, []byte, error) {
	return "LOGIN", nil, nil
}

func (a *loginAuth) Next(fromServer []byte, more bool) ([]byte, error) {
	if !more {
		return nil, nil
	}
	q := strings.ToLower(string(fromServer))
	switch {
	case strings.Contains(q, "username"), strings.Contains(q, "user"):
		return []byte(a.user), nil
	case strings.Contains(q, "password"), strings.Contains(q, "pass"):
		return []byte(a.pass), nil
	}
	return nil, fmt.Errorf("认证时看不懂邮局的提问：%s", strings.TrimSpace(string(fromServer)))
}

// 按邮局声明的机制挑一种：有 PLAIN 用 PLAIN，只有 LOGIN 就用 LOGIN
func pickAuth(cfg MailConfig, mechs string) smtp.Auth {
	up := strings.ToUpper(mechs)
	if strings.TrimSpace(mechs) == "" || strings.Contains(up, "PLAIN") {
		return smtp.PlainAuth("", cfg.User, cfg.Pass, cfg.Host)
	}
	if strings.Contains(up, "LOGIN") {
		return &loginAuth{user: cfg.User, pass: cfg.Pass}
	}
	return nil
}

// 把底层报错翻成人能直接照做的话
func smtpErrHint(err error) error {
	low := strings.ToLower(err.Error())
	switch {
	case strings.Contains(low, "certificate") || strings.Contains(low, "x509"):
		return fmt.Errorf("%v（证书没验过：主机名要填邮局给的域名，填 IP 会这样）", err)
	case strings.Contains(low, "timeout") || strings.Contains(low, "refused") ||
		strings.Contains(low, "no route") || strings.Contains(low, "unreachable"):
		return fmt.Errorf("%v（连不上：主机端口要照邮局帮助页填，服务器出站要放行这个端口）", err)
	case strings.Contains(low, "first record does not look like a tls handshake") ||
		strings.Contains(low, "tls handshake") || strings.Contains(low, "server gave http response"):
		return fmt.Errorf("%v（这个端口不是 SSL 直连：25 / 2525 请把加密方式改成 STARTTLS，465 才用 SSL）", err)
	case strings.Contains(low, "535") || strings.Contains(low, "authentication") ||
		strings.Contains(low, "auth failed") || strings.Contains(low, "credentials"):
		return fmt.Errorf("%v（认证没过：用户名要整段复制邮局帮助页上的那串，密码用邮局生成的 SMTP 密钥，不是登录密码）", err)
	case strings.Contains(low, "eof") || strings.Contains(low, "reset"):
		return fmt.Errorf("%v（连上就被断开：多数是加密方式选错了，465 选 SSL、25/2525 选 STARTTLS）", err)
	}
	return err
}

// 真正连邮局把信投出去
func smtpDeliver(cfg MailConfig, to, msg string) error {
	addr := net.JoinHostPort(cfg.Host, strconv.Itoa(cfg.Port))
	mode := mailMode(cfg)

	var conn net.Conn
	var err error
	if mode == "ssl" {
		d := &net.Dialer{Timeout: 12 * time.Second}
		conn, err = tls.DialWithDialer(d, "tcp", addr, &tls.Config{
			ServerName: cfg.Host,
			MinVersion: tls.VersionTLS12,
		})
	} else {
		conn, err = net.DialTimeout("tcp", addr, 12*time.Second)
	}
	if err != nil {
		return smtpErrHint(fmt.Errorf("连不上邮局 %s：%v", addr, err))
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(40 * time.Second))

	c, err := smtp.NewClient(conn, cfg.Host)
	if err != nil {
		return smtpErrHint(fmt.Errorf("跟邮局握手失败：%v", err))
	}
	defer func() { _ = c.Quit() }()

	if err := c.Hello(heloName(cfg)); err != nil {
		return fmt.Errorf("邮局不接受我们的机器名（EHLO %s）：%v", heloName(cfg), err)
	}

	if mode != "ssl" {
		ok, _ := c.Extension("STARTTLS")
		if ok {
			if err := c.StartTLS(&tls.Config{ServerName: cfg.Host, MinVersion: tls.VersionTLS12}); err != nil {
				return smtpErrHint(fmt.Errorf("STARTTLS 升级失败：%v", err))
			}
		} else if mode == "starttls" {
			return fmt.Errorf("邮局在 %d 端口没提供 STARTTLS：确认端口填对了；如果邮局给的是 465，加密方式请改成 SSL", cfg.Port)
		}
	}

	if cfg.User != "" {
		if ok, mechs := c.Extension("AUTH"); ok {
			a := pickAuth(cfg, mechs)
			if a == nil {
				return fmt.Errorf("邮局要求的认证方式不认识（%s），一般是 PLAIN 或 LOGIN", mechs)
			}
			if err := c.Auth(a); err != nil {
				return fmt.Errorf("认证失败（%v）：用户名要整段复制（中间有 / 也算），密码用邮局生成的 SMTP 密钥，不是登录密码", err)
			}
		}
	}

	if err := c.Mail(cfg.From); err != nil {
		return fmt.Errorf("发件地址被拒（%s）：这个域名要在邮局里验证通过：%v", cfg.From, err)
	}
	if err := c.Rcpt(to); err != nil {
		return fmt.Errorf("收件人被拒（%s）：%v", to, err)
	}
	w, err := c.Data()
	if err != nil {
		return fmt.Errorf("邮局不收这封信：%v", err)
	}
	if _, err := w.Write([]byte(msg)); err != nil {
		return fmt.Errorf("写正文失败：%v", err)
	}
	if err := w.Close(); err != nil {
		return fmt.Errorf("投递失败：%v", err)
	}
	return nil
}

// ==================== 邮件模板 ====================
// 每种用途一套标题 + 正文，管理面板里能改；没改过就用下面的默认样式。
// 正文里可用占位符：{code} 验证码、{minutes} 有效分钟数、{app} 应用名、
// {title} 标题、{lead} 引导语、{year} 年份、{logo} 品牌图（配了地址才显示）。

type mailTpl struct {
	Subject string
	Body    string
}

type tplVar struct{ Key, Label string }

var mailTplVars = []tplVar{
	{"{action}", "本次操作"},
	{"{code}", "验证码"},
	{"{minutes}", "有效分钟"},
	{"{app}", "应用名"},
	{"{title}", "标题"},
	{"{lead}", "引导语"},
	{"{logo}", "品牌图"},
	{"{purpose}", "本次用途"},
	{"{site_block}", "官网地址行"},
	{"{year}", "年份"},
}

func shellHTML() string {
	return `<!doctype html>
<html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"></head>
<body style="margin:0;padding:0;background:#0E1621;">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#0E1621;padding:34px 16px;">
<tr><td align="center">
<table role="presentation" width="520" cellpadding="0" cellspacing="0" style="width:520px;max-width:100%;font-family:-apple-system,BlinkMacSystemFont,'PingFang SC','Microsoft YaHei',sans-serif;">

  <tr><td style="padding:0 0 22px 0;">
    <table role="presentation" width="100%"><tr>
      <td style="font-size:22px;font-weight:700;letter-spacing:6px;color:#C6F04D;line-height:1;">{logo}{app}</td>
      <td align="right" style="font-size:11px;color:#5C6874;letter-spacing:1px;">{year}</td>
    </tr></table>
    <div style="height:2px;width:42px;background:#C6F04D;margin:12px 0 14px 0;border-radius:2px;"></div>
    <div style="font-size:13px;color:#8B97A4;letter-spacing:.4px;">萤讯 APP，让你连接属于自己的光。</div>
  </td></tr>

  <tr><td style="background:#141E2B;border:1px solid #1F2B3A;border-radius:16px;padding:26px 26px 22px 26px;">
    <div style="margin-bottom:14px;">
      <span style="display:inline-block;background:#1B2A1B;border:1px solid #3A5220;border-radius:999px;padding:5px 12px;font-size:11.5px;letter-spacing:.5px;color:#C6F04D;">本次操作 · {action}</span>
    </div>
    <div style="font-size:17px;font-weight:600;color:#EDF3F9;margin-bottom:8px;">{title}</div>
    <div style="font-size:13.5px;line-height:1.95;color:#A7B2BF;">{lead}</div>

    <div style="font-size:12px;color:#7C8794;margin:20px 0 8px 0;letter-spacing:.5px;">验证码</div>
    <table role="presentation" width="100%" style="margin:0 0 18px 0;"><tr>
      <td align="center" style="background:#0E1621;border:1px solid #253242;border-radius:12px;padding:18px 8px;">
        <span style="font-size:32px;font-weight:700;letter-spacing:12px;color:#C6F04D;font-family:'SF Mono',Menlo,Consolas,monospace;">{code}</span>
      </td>
    </tr></table>

    <div style="font-size:12px;line-height:1.9;color:#7C8794;">
      <b style="color:#A7B2BF;">{minutes} 分钟</b>内有效，一次性使用，请勿转发给他人。<br>
      不是本人操作的话，忽略这封邮件就行，账号不会有任何变化。
    </div>
  </td></tr>

  <tr><td style="padding:20px 4px 0 4px;">
    <div style="height:1px;background:#1B2634;margin-bottom:14px;"></div>
    <div style="font-size:11px;line-height:1.9;color:#5C6874;">
      这封邮件由 {app} 系统自动发出，回信没有人看。<br>
      © {year} 版权所有 · {app} APP
    </div>
    {site_block}
  </td></tr>

</table>
</td></tr>
</table>
</body></html>`
}

var mailPurposes = []struct{ Key, Name, Action, Title, Lead string }{
	{"register", "注册验证", "注册新账号", "注册萤讯",
		"你正在注册萤讯账号。填入下面的验证码完成注册，随后设置昵称即用。"},
	{"login", "邮箱登录", "邮箱验证码登录", "邮箱登录",
		"你正在用邮箱验证码登录萤讯。填入下面的验证码即可登录，不需要输密码。"},
	{"reset", "找回密码", "找回密码", "重置登录密码",
		"你正在找回萤讯账号的密码。填入下面的验证码后，就能设置一个新密码。"},
	{"password", "修改密码", "修改登录密码", "修改登录密码",
		"你正在修改萤讯账号的登录密码。填入下面的验证码确认是本人操作。"},
	{"bind_new", "绑定新邮箱", "绑定新邮箱", "绑定邮箱",
		"你正在把这个邮箱绑定到萤讯账号。绑定后可以用它登录、找回密码。"},
	{"bind_old", "换绑·验证旧邮箱", "更换绑定邮箱", "换绑邮箱 · 验证旧邮箱",
		"你正在更换萤讯账号的绑定邮箱。这是发给旧邮箱的验证，确认是本人操作。"},
	{"device", "新设备登录", "新设备登录验证", "新设备登录",
		"你的账号在一台新设备上登录。填入下面的验证码确认是本人操作，之后这台设备就不用再验了。"},
	{"test", "测试发信", "邮局测试", "邮局配置成功",
		"看到这封邮件，说明邮局已经配好，注册、登录、找回密码都能正常发信了。"},
}

func purposeInfo(purpose string) (name, action, title, lead string) {
	for _, p := range mailPurposes {
		if p.Key == purpose {
			return p.Name, p.Action, p.Title, p.Lead
		}
	}
	return purpose, "身份验证", "验证码", "你正在验证萤讯账号，填入下面的验证码继续。"
}

// 默认模板：正文用带 {@} 的壳子，渲染时再替换
func defaultTpl(purpose string) mailTpl {
	_, _, title, _ := purposeInfo(purpose)
	return mailTpl{
		Subject: "{app} · " + title,
		Body:    shellHTML(),
	}
}

func (s *Server) mailTpl(purpose string) mailTpl {
	d := defaultTpl(purpose)
	t := mailTpl{
		Subject: s.store.SettingGet("mail_subject_"+purpose, ""),
		Body:    s.store.SettingGet("mail_body_"+purpose, ""),
	}
	if strings.TrimSpace(t.Subject) == "" {
		t.Subject = d.Subject
	}
	if strings.TrimSpace(t.Body) == "" {
		t.Body = d.Body
	}
	return t
}

func (s *Server) renderMail(purpose, code string, minutes int) (string, string) {
	return s.renderMailWith(s.mailTpl(purpose), purpose, code, minutes)
}

// 渲染：占位符替换 + 纯文本正文自动套外壳
func (s *Server) renderMailWith(tpl mailTpl, purpose, code string, minutes int) (string, string) {
	_, action, title, lead := purposeInfo(purpose)
	logo := ""
	if u := strings.TrimSpace(s.store.SettingGet("mail_logo", "")); u != "" {
		logo = `<img src="` + u + `" alt="" style="height:26px;vertical-align:-5px;margin-right:8px">`
	}
	// 官网地址后台填了才显示，没填整行不出
	site := strings.TrimSpace(s.store.SettingGet("mail_site_url", ""))
	siteBlock := ""
	if site != "" {
		href := site
		if !strings.HasPrefix(href, "http://") && !strings.HasPrefix(href, "https://") {
			href = "https://" + href
		}
		siteBlock = `<div style="margin-top:10px;font-size:11px;color:#5C6874">官网 ` +
			`<a href="` + href + `" style="color:#8FB53A;text-decoration:none">` + site + `</a></div>`
	}
	repl := strings.NewReplacer(
		"{action}", action,
		"{purpose}", action,
		"{site_block}", siteBlock,
		"{code}", code,
		"{minutes}", strconv.Itoa(minutes),
		"{app}", "萤讯",
		"{title}", title,
		"{lead}", lead,
		"{logo}", logo,
		"{year}", strconv.Itoa(time.Now().Year()),
	)
	body := tpl.Body
	// 面板上只写了纯文本的，自动套上默认外壳，省得还要手写 HTML
	if !strings.Contains(body, "<") {
		body = strings.Replace(shellHTML(), "{lead}", strings.ReplaceAll(body, "\n", "<br>"), 1)
	}
	body = repl.Replace(body)
	return repl.Replace(tpl.Subject), body
}

func b64(s string) string { return base64.StdEncoding.EncodeToString([]byte(s)) }

func logMailErr(what string, err error) {
	if err != nil {
		log.Printf("[邮件] %s 失败：%v", what, err)
	}
}
