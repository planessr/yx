package main

import (
	"bufio"
	"crypto/tls"
	"encoding/base64"
	"net"
	"os"
	"strconv"
	"strings"
	"testing"
	"time"
)

// 假邮局：只提供 LOGIN 认证，用来验证我们在只有 LOGIN 的邮局上也能登进去
type fakeSMTP struct {
	ln       net.Listener
	tlsCfg   *tls.Config // 非空就支持 STARTTLS
	mechs    string      // 声明支持的认证机制
	user     string
	pass     string
	data     string
	gotUser  string
	gotPass  string
	quitted  chan struct{}
	rejected bool
}

func newFakeSMTP(t *testing.T, mechs string, user, pass string) *fakeSMTP {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("开监听失败：%v", err)
	}
	f := &fakeSMTP{ln: ln, mechs: mechs, user: user, pass: pass, quitted: make(chan struct{})}
	go f.serve()
	return f
}

func (f *fakeSMTP) port() int {
	return f.ln.Addr().(*net.TCPAddr).Port
}

func (f *fakeSMTP) serve() {
	conn, err := f.ln.Accept()
	if err != nil {
		return
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(10 * time.Second))
	r := bufio.NewReader(conn)
	w := func(s string) { _, _ = conn.Write([]byte(s + "\r\n")) }

	w("220 fake.local ESMTP")
	authed := false
	for {
		line, err := r.ReadString('\n')
		if err != nil {
			return
		}
		line = strings.TrimRight(line, "\r\n")
		up := strings.ToUpper(line)
		switch {
		case strings.HasPrefix(up, "EHLO"):
			w("250-fake.local")
			if f.tlsCfg != nil {
				w("250-STARTTLS")
			}
			w("250-AUTH " + f.mechs)
			w("250 OK")
		case up == "STARTTLS":
			if f.tlsCfg == nil {
				w("502 5.5.1 not supported")
				continue
			}
			w("220 2.0.0 Ready to start TLS")
			tc := tls.Server(conn, f.tlsCfg)
			if err := tc.Handshake(); err != nil {
				return
			}
			conn = tc
			r = bufio.NewReader(conn)
		case strings.HasPrefix(up, "HELO"):
			w("250 fake.local")
		case strings.HasPrefix(up, "AUTH LOGIN"):
			w("334 " + base64.StdEncoding.EncodeToString([]byte("Username:")))
			u, _ := r.ReadString('\n')
			f.gotUser = decodeB64(u)
			w("334 " + base64.StdEncoding.EncodeToString([]byte("Password:")))
			p, _ := r.ReadString('\n')
			f.gotPass = decodeB64(p)
			if f.gotUser == f.user && f.gotPass == f.pass {
				authed = true
				w("235 2.7.0 Authentication successful")
			} else {
				w("535 5.7.8 Authentication credentials invalid")
			}
		case strings.HasPrefix(up, "AUTH PLAIN"):
			// 客户端可能把账号密码一并带在命令行里
			parts := strings.Fields(line)
			var raw string
			if len(parts) >= 3 {
				raw = decodeB64(parts[2])
			}
			segs := strings.Split(raw, "\x00")
			if len(segs) >= 3 {
				f.gotUser, f.gotPass = segs[1], segs[2]
			}
			if f.gotUser == f.user && f.gotPass == f.pass {
				authed = true
				w("235 2.7.0 Authentication successful")
			} else {
				w("535 5.7.8 Authentication credentials invalid")
			}
		case strings.HasPrefix(up, "MAIL FROM"):
			if !authed {
				w("530 5.7.0 Authentication required")
				continue
			}
			w("250 2.1.0 Ok")
		case strings.HasPrefix(up, "RCPT TO"):
			w("250 2.1.5 Ok")
		case up == "DATA":
			w("354 End data with <CR><LF>.<CR><LF>")
			var sb strings.Builder
			for {
				l, err := r.ReadString('\n')
				if err != nil {
					return
				}
				if l == ".\r\n" {
					break
				}
				sb.WriteString(l)
			}
			f.data = sb.String()
			w("250 2.0.0 Ok: queued")
		case up == "QUIT":
			w("221 2.0.0 Bye")
			close(f.quitted)
			return
		default:
			w("250 OK")
		}
	}
}

func decodeB64(s string) string {
	s = strings.TrimSpace(s)
	b, err := base64.StdEncoding.DecodeString(s)
	if err != nil {
		return ""
	}
	return string(b)
}

// 只有 LOGIN 的邮局（Postal 就常这样）也要能发出去
func TestSmtpDeliverLoginOnly(t *testing.T) {
	f := newFakeSMTP(t, "LOGIN", "postal/abc123", "smtp-key-xyz")
	cfg := MailConfig{
		Host: "localhost",
		Port: f.port(),
		TLS:  "none",
		User: "postal/abc123",
		Pass: "smtp-key-xyz",
		From: "notify@test.local",
	}
	if err := smtpDeliver(cfg, "user@example.com", "Subject: hi\r\n\r\nhello"); err != nil {
		t.Fatalf("发信失败：%v", err)
	}
	if f.gotUser != cfg.User || f.gotPass != cfg.Pass {
		t.Fatalf("用户名密码传丢了：%q / %q", f.gotUser, f.gotPass)
	}
	if !strings.Contains(f.data, "hello") {
		t.Fatalf("正文没送到：%q", f.data)
	}
}

// 25/2525 这种先连再升级的邮局（Postal 就这家）：STARTTLS + LOGIN 都要能用
func TestSmtpDeliverStartTLS(t *testing.T) {
	cert, err := tls.LoadX509KeyPair("/tmp/testsmtp/srv.pem", "/tmp/testsmtp/srv.key")
	if err != nil {
		t.Skip("没有测试证书：", err)
	}
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("开监听失败：%v", err)
	}
	f := &fakeSMTP{
		ln:      ln,
		tlsCfg:  &tls.Config{Certificates: []tls.Certificate{cert}},
		mechs:   "PLAIN LOGIN",
		user:    "postal/abc123",
		pass:    "smtp-key-xyz",
		quitted: make(chan struct{}),
	}
	go f.serve()

	cfg := MailConfig{
		Host: "localhost",
		Port: f.port(),
		TLS:  "starttls",
		User: "postal/abc123",
		Pass: "smtp-key-xyz",
		From: "notify@test.local",
	}
	if err := smtpDeliver(cfg, "user@example.com", "Subject: hi\r\n\r\nhello tls"); err != nil {
		t.Fatalf("STARTTLS 发信失败：%v", err)
	}
	if !strings.Contains(f.data, "hello tls") {
		t.Fatalf("正文没送到：%q", f.data)
	}
}

// 声明了 PLAIN 的邮局走 PLAIN
func TestSmtpDeliverPlain(t *testing.T) {
	f := newFakeSMTP(t, "PLAIN LOGIN", "u1", "p1")
	cfg := MailConfig{
		Host: "localhost",
		Port: f.port(),
		TLS:  "none",
		User: "u1",
		Pass: "p1",
		From: "notify@test.local",
	}
	if err := smtpDeliver(cfg, "user@example.com", "Subject: hi\r\n\r\nbody"); err != nil {
		t.Fatalf("发信失败：%v", err)
	}
	if f.gotUser != "u1" || f.gotPass != "p1" {
		t.Fatalf("用户名密码传丢了：%q / %q", f.gotUser, f.gotPass)
	}
}

// 端口 465 默认按隐式 SSL，其它端口默认 STARTTLS
func TestMailMode(t *testing.T) {
	cases := []struct {
		tls  string
		port int
		want string
	}{
		{"ssl", 465, "ssl"},
		{"starttls", 2525, "starttls"},
		{"none", 25, "none"},
		{"", 465, "ssl"},
		{"", 2525, "starttls"},
		{"TLS", 2525, "starttls"},
		{"465", 1234, "ssl"},
	}
	for _, c := range cases {
		got := mailMode(MailConfig{TLS: c.tls, Port: c.port})
		if got != c.want {
			t.Errorf("mailMode(%q,%d)=%s，想 %s", c.tls, c.port, got, c.want)
		}
	}
}

var _ = strconv.Itoa
var _ = os.Getenv
