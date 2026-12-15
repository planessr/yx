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
	Host      string `json:"host"`
	Port      int    `json:"port"`
	TLS       string `json:"tls"` // ssl / starttls / none
	User      string `json:"user"`
	Pass      string `json:"pass"`
	From      string `json:"from"`
	FromName  string `json:"from_name"`
	DailyLimit int   `json:"daily_limit"`
}

func (s *Server) mailConfig() MailConfig {
	port, _ := strconv.Atoi(s.store.SettingGet("smtp_port", "465"))
	limit, _ := strconv.Atoi(s.store.SettingGet("mail_daily_limit", "500"))
	cfg := MailConfig{
		Host:       s.store.SettingGet("smtp_host", ""),
		Port:       port,
		TLS:        s.store.SettingGet("smtp_tls", "ssl"),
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

	addr := net.JoinHostPort(cfg.Host, strconv.Itoa(cfg.Port))
	var auth smtp.Auth
	if cfg.User != "" {
		auth = smtp.PlainAuth("", cfg.User, cfg.Pass, cfg.Host)
	}

	switch strings.ToLower(cfg.TLS) {
	case "ssl":
		conn, err := tls.DialWithDialer(&net.Dialer{Timeout: 12 * time.Second},
			"tcp", addr, &tls.Config{ServerName: cfg.Host, MinVersion: tls.VersionTLS12})
		if err != nil {
			return fmt.Errorf("连不上邮局：%v", err)
		}
		c, err := smtp.NewClient(conn, cfg.Host)
		if err != nil {
			_ = conn.Close()
			return fmt.Errorf("握手失败：%v", err)
		}
		defer func() { _ = c.Quit(); _ = conn.Close() }()
		if auth != nil {
			if err := c.Auth(auth); err != nil {
				return fmt.Errorf("账号密码不对：%v", err)
			}
		}
		if err := c.Mail(from); err != nil {
			return err
		}
		if err := c.Rcpt(to); err != nil {
			return fmt.Errorf("收件人被拒：%v", err)
		}
		w, err := c.Data()
		if err != nil {
			return err
		}
		if _, err := w.Write([]byte(sb.String())); err != nil {
			return err
		}
		if err := w.Close(); err != nil {
			return err
		}
		s.mailCountOne()
		return nil
	default: // starttls / none
		c, err := smtp.Dial(addr)
		if err != nil {
			return fmt.Errorf("连不上邮局：%v", err)
		}
		defer func() { _ = c.Quit() }()
		if ok, _ := c.Extension("STARTTLS"); ok && strings.ToLower(cfg.TLS) != "none" {
			if err := c.StartTLS(&tls.Config{ServerName: cfg.Host}); err != nil {
				return fmt.Errorf("STARTTLS 失败：%v", err)
			}
		}
		if auth != nil {
			if ok, _ := c.Extension("AUTH"); ok {
				if err := c.Auth(auth); err != nil {
					return fmt.Errorf("账号密码不对：%v", err)
				}
			}
		}
		if err := c.Mail(from); err != nil {
			return err
		}
		if err := c.Rcpt(to); err != nil {
			return fmt.Errorf("收件人被拒：%v", err)
		}
		w, err := c.Data()
		if err != nil {
			return err
		}
		if _, err := w.Write([]byte(sb.String())); err != nil {
			return err
		}
		if err := w.Close(); err != nil {
			return err
		}
		s.mailCountOne()
		return nil
	}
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