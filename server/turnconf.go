package main

// 通话中转（TURN）配置：服务端自己去读，不再靠环境变量那三行。
//
// 以前地址和账号密码是 turn.sh 写进 /etc/yingxun/yingxun.env 的，
// 一旦配置文件被重写、或者中转机重新跑了一次脚本换了密码，
// 两边就对不上：后台显示「已开启」，实际电话打不通，非要人再跑一遍脚本。
//
// 现在按 env → 后台填的 → 本机 coturn 配置 的顺序解析，
// 而且每次请求都重新读文件：改完配置不用重启，也不会随升级丢失。

import (
	"crypto/hmac"
	"crypto/sha1"
	"encoding/base64"
	"fmt"
	"net"
	"os"
	"strconv"
	"strings"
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

func readTurnConfFile(path string) *turnConf {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil
	}
	c := &turnConf{Port: turnMinPort, Source: path}
	for _, line := range strings.Split(string(b), "\n") {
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
			// user=账号:密码
			if i := strings.Index(v, ":"); i > 0 {
				c.User = v[:i]
				c.Pass = v[i+1:]
			}
		}
	}
	return c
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

// 当前生效的中转配置。没有就返回 nil，表示这台机器没配中转。
func (s *Server) loadTurn() *turnConf {
	// 1) 老配置：环境变量里写死的地址，仍然认
	if raw := strings.TrimSpace(os.Getenv("TURN_URL")); raw != "" {
		first := strings.Split(raw, ",")[0]
		host, port := splitTurnURL(first)
		if host != "" {
			c := &turnConf{
				Host:   host,
				Port:   port,
				User:   strings.TrimSpace(os.Getenv("TURN_USER")),
				Pass:   strings.TrimSpace(os.Getenv("TURN_PASS")),
				Secret: strings.TrimSpace(os.Getenv("TURN_SECRET")),
				Source: "环境变量",
			}
			return c
		}
	}

	// 2) 后台手填的地址（存在数据库里，升级不会丢）
	if s.store != nil {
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

	// 3) 本机装着 coturn 就读它的配置：地址、账号、密钥全在这里，天然一致
	path := turnConfPath
	if v := strings.TrimSpace(os.Getenv("TURN_CONF")); v != "" {
		path = v // 自定义路径，主要给测试和小众发行版用
	}
	if c := readTurnConfFile(path); c != nil && c.Host != "" {
		return c
	}
	return nil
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
	for _, h := range []string{"127.0.0.1", c.Host} {
		if h == "" {
			continue
		}
		conn, err := net.DialTimeout("tcp", net.JoinHostPort(h, port), 900*time.Millisecond)
		if err == nil {
			conn.Close()
			return true
		}
	}
	return false
}

// 后台要看的状态
func (s *Server) turnState() map[string]interface{} {
	c := s.loadTurn()
	out := map[string]interface{}{
		"enabled": s.store.TurnEnabled(),
	}
	if c == nil {
		out["configured"] = false
		out["hint"] = "这台机器上没找到可用的中转配置。在服务器上跑一次 turn.sh 就有了"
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
		out["hint"] = "配置读到了，但本机这个端口连不上，中转服务可能没启动"
	}
	return out
}