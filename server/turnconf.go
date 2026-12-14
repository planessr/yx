package main

// 通话中转（TURN）配置：服务端自己去读，不再靠环境变量那三行。
//
// 以前地址和账号密码是 turn.sh 写进 /etc/yingxun/yingxun.env 的，
// 一旦配置文件被重写、或者中转机重新跑了一次脚本换了密码，
// 两边就对不上：后台显示「已开启」，实际电话打不通，非要人再跑一遍脚本。
//
// 现在按 环境变量 → 本机 coturn 配置（多个可能路径都试）→ 数据库里缓存的那份 的顺序解析，
// 每次请求都重新读文件：改完配置不用重启，也不会随升级丢失。
// 读不到时会把「试过哪些路径、各自报什么错」一起交出来，后台能直接看见卡在哪。

import (
	"crypto/hmac"
	"crypto/sha1"
	"encoding/base64"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	turnConfPath = "/etc/turnserver.conf"
	turnMinPort  = 3478
)

type turnConf struct {
	Host   string // 对外地址（IPv4 或域名）
	Port   int    // 信令端口，默认 3478
	User   string // 静态账号
	Pass   string // 静态密码
	Secret string // 临时凭据用的密钥（coturn: use-auth-secret + static-auth-secret）
	Source string // 配置来源，后台给人看的
}

// 可能放 coturn 配置的地方，按可能性排序
func turnConfPaths() []string {
	var out []string
	if v := strings.TrimSpace(os.Getenv("TURN_CONF")); v != "" {
		out = append(out, v) // 自定义路径，主要给测试用
	}
	out = append(out,
		"/etc/yingxun/turn.conf", // 安装脚本顺手写的一份（权限放宽，服务端一定读得到）
		turnConfPath,
		"/etc/coturn/turnserver.conf",
		"/usr/local/etc/turnserver.conf",
	)
	return out
}

// 一行 key=value。value 里可能带 =（比如密码），所以只切第一个 =
func confLine(line string) (string, string, bool) {
	line = strings.TrimSpace(line)
	if line == "" || strings.HasPrefix(line, "#") {
		return "", "", false
	}
	i := strings.Index(line, "=")
	if i <= 0 {
		return "", "", false
	}
	return strings.TrimSpace(line[:i]), strings.TrimSpace(line[i+1:]), true
}

func parseTurnConf(text, src string) *turnConf {
	c := &turnConf{Port: turnMinPort, Source: src}
	for _, line := range strings.Split(text, "\n") {
		k, v, ok := confLine(line)
		if !ok {
			continue
		}
		switch k {
		case "listening-port":
			if n, err := strconv.Atoi(v); err == nil && n > 0 {
				c.Port = n
			}
		case "external-ip":
			// 可能写成 1.2.3.4/10.0.0.5（公网/内网各一个），取公网那个
			if i := strings.Index(v, "/"); i > 0 {
				v = v[:i]
			}
			c.Host = strings.TrimSpace(v)
		case "static-auth-secret":
			c.Secret = v
		case "user":
			// user=账号:密码；后面的选项不要
			if i := strings.Index(v, ":"); i > 0 {
				c.User = v[:i]
				rest := v[i+1:]
				if j := strings.Index(rest, ":"); j > 0 {
					rest = rest[:j]
				}
				c.Pass = rest
			}
		}
	}
	return c
}

func readTurnConfFile(path string) (*turnConf, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	c := parseTurnConf(string(b), path)
	// 既没账号也没密钥的，等于没配
	if c.User == "" && c.Secret == "" {
		return nil, fmt.Errorf("文件里没有 user= 也没有 static-auth-secret=")
	}
	if c.Host == "" {
		// 没写对外地址：拿本机公网 IP 补上，多半是同一台机器
		if ip := publicIP(); ip != "" {
			c.Host = ip
		} else {
			return nil, fmt.Errorf("文件里没有 external-ip=，也探测不到本机公网地址")
		}
	}
	return c, nil
}

// 从 turn:1.2.3.4:3478?transport=udp 这种地址里抠出主机和端口
func splitTurnURL(u string) (string, int) {
	host := strings.TrimSpace(u)
	host = strings.TrimPrefix(host, "turn:")
	host = strings.TrimPrefix(host, "turns:")
	port := turnMinPort
	if i := strings.Index(host, "?"); i >= 0 {
		host = host[:i]
	}
	if i := strings.LastIndex(host, ":"); i > 0 {
		if n, err := strconv.Atoi(host[i+1:]); err == nil {
			port = n
			host = host[:i]
		}
	}
	return strings.TrimSpace(host), port
}

var (
	publicIPMu   sync.Mutex
	publicIPCach string
	publicIPAt   time.Time
)

// 本机公网地址，10 分钟内只问一次
func publicIP() string {
	publicIPMu.Lock()
	defer publicIPMu.Unlock()
	if time.Since(publicIPAt) < 10*time.Minute && publicIPCach != "" {
		return publicIPCach
	}
	for _, u := range []string{"https://api.ipify.org", "https://ifconfig.me/ip"} {
		req, err := http.NewRequest("GET", u, nil)
		if err != nil {
			continue
		}
		cli := &http.Client{Timeout: 3 * time.Second}
		resp, err := cli.Do(req)
		if err != nil {
			continue
		}
		b, _ := io.ReadAll(io.LimitReader(resp.Body, 64))
		resp.Body.Close()
		ip := strings.TrimSpace(string(b))
		if net.ParseIP(ip) != nil {
			publicIPCach = ip
			publicIPAt = time.Now()
			return ip
		}
	}
	return ""
}

// 当前生效的中转配置。没有就返回 nil，表示这台机器没配中转。
func (s *Server) loadTurn() *turnConf {
	// 1) 老配置：环境变量里写死的地址，仍然认
	if raw := strings.TrimSpace(os.Getenv("TURN_URL")); raw != "" {
		host, port := splitTurnURL(strings.Split(raw, ",")[0])
		if host != "" {
			c := &turnConf{
				Host:   host,
				Port:   port,
				User:   strings.TrimSpace(os.Getenv("TURN_USER")),
				Pass:   strings.TrimSpace(os.Getenv("TURN_PASS")),
				Secret: strings.TrimSpace(os.Getenv("TURN_SECRET")),
				Source: "环境变量",
			}
			s.cacheTurn(c)
			return c
		}
	}

	// 2) 本机装着 coturn 就读它的配置：地址、账号、密钥全在这里，天然一致
	for _, p := range turnConfPaths() {
		c, err := readTurnConfFile(p)
		if err != nil || c == nil {
			continue
		}
		s.cacheTurn(c)
		return c
	}

	// 3) 都读不到时才用数据库里缓存的那份（上次成功读到的）
	if s.store != nil {
		if raw := strings.TrimSpace(s.store.SettingGet("turn_cache_url", "")); raw != "" {
			host, port := splitTurnURL(raw)
			if host != "" {
				return &turnConf{
					Host:   host,
					Port:   port,
					User:   s.store.SettingGet("turn_cache_user", ""),
					Pass:   s.store.SettingGet("turn_cache_pass", ""),
					Secret: s.store.SettingGet("turn_cache_secret", ""),
					Source: "上次读到的（缓存）",
				}
			}
		}
		// 4) 后台手填的
		if raw := strings.TrimSpace(s.store.SettingGet("turn_url", "")); raw != "" {
			host, port := splitTurnURL(strings.Split(raw, ",")[0])
			if host != "" {
				return &turnConf{
					Host:   host,
					Port:   port,
					User:   strings.TrimSpace(s.store.SettingGet("turn_user", "")),
					Pass:   strings.TrimSpace(s.store.SettingGet("turn_pass", "")),
					Secret: strings.TrimSpace(s.store.SettingGet("turn_secret", "")),
					Source: "后台设置",
				}
			}
		}
	}
	return nil
}

// 读到就记一份到数据库：万一哪天配置文件读不到了，通话也不会断
func (s *Server) cacheTurn(c *turnConf) {
	if s.store == nil || c == nil || c.Host == "" {
		return
	}
	_ = s.store.SettingSet("turn_cache_url", c.urls()[0])
	_ = s.store.SettingSet("turn_cache_user", c.User)
	_ = s.store.SettingSet("turn_cache_pass", c.Pass)
	_ = s.store.SettingSet("turn_cache_secret", c.Secret)
}

// 中转服的地址列表，客户端拿这个连
func (c *turnConf) urls() []string {
	base := fmt.Sprintf("turn:%s:%d", c.Host, c.Port)
	return []string{base + "?transport=udp", base + "?transport=tcp"}
}

// 探测用的 stun 地址：和中转同机同端口
func (c *turnConf) stunURL() string {
	return fmt.Sprintf("stun:%s:%d", c.Host, c.Port)
}

// 生成连中转用的账号密码。
// 配了 static-auth-secret 就用「时效临时密码」（coturn 的 use-auth-secret），
// 一小时一换，泄露了也没用；否则退回配置里的固定账号。
func (c *turnConf) credential(userID int64) (string, string) {
	if c.Secret != "" {
		user := fmt.Sprintf("%d:%d", time.Now().Add(time.Hour).Unix(), userID)
		mac := hmac.New(sha1.New, []byte(c.Secret))
		mac.Write([]byte(user))
		return user, base64.StdEncoding.EncodeToString(mac.Sum(nil))
	}
	return c.User, c.Pass
}

// coturn 到底在不在跑：连一下它的 TCP 端口，连得上就算活着。
// 先试本机（中转装在同一台机器上最常见），再试配置里的对外地址。
func (c *turnConf) listening() bool {
	port := strconv.Itoa(c.Port)
	seen := map[string]bool{}
	for _, h := range []string{"127.0.0.1", c.Host} {
		if h == "" || seen[h] {
			continue
		}
		seen[h] = true
		conn, err := net.DialTimeout("tcp", net.JoinHostPort(h, port), 1200*time.Millisecond)
		if err == nil {
			conn.Close()
			return true
		}
	}
	return false
}

// 把「为什么读不到中转配置」讲清楚：每个路径的读取结果
func (s *Server) turnDiag() map[string]interface{} {
	var tries []string
	var okPath string
	for _, p := range turnConfPaths() {
		c, err := readTurnConfFile(p)
		if err != nil {
			tries = append(tries, p+"："+err.Error())
			continue
		}
		kind := c.User
		if c.Secret != "" {
			kind = "临时密钥"
		}
		tries = append(tries, p+"：可用（"+kind+"）")
		okPath = p
		break
	}
	out := map[string]interface{}{
		"env_turn_url": os.Getenv("TURN_URL") != "",
		"tried":        tries,
		"ok_path":      okPath,
	}
	if c := s.loadTurn(); c != nil {
		out["host"] = c.Host
		out["port"] = c.Port
		out["source"] = c.Source
		out["listening"] = c.listening()
	}
	return out
}

// 后台要看的状态
func (s *Server) turnState() map[string]interface{} {
	c := s.loadTurn()
	out := map[string]interface{}{
		"enabled": s.store.TurnEnabled(),
	}
	out["diag"] = s.turnDiag()
	if c == nil {
		out["configured"] = false
		out["hint"] = "这台机器上没找到可用的中转配置，下面列了每个路径的读取结果"
		return out
	}
	out["configured"] = true
	out["host"] = c.Host
	out["port"] = c.Port
	out["urls"] = strings.Join(c.urls(), ",")
	out["source"] = c.Source
	out["credential"] = map[bool]string{true: "临时密码", false: "固定账号"}[c.Secret != ""]
	out["running"] = c.listening()
	if !out["running"].(bool) {
		out["hint"] = "配置读到了，但本机这个端口连不上，中转服务没在运行"
	}
	return out
}