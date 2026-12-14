package main

import (
	"crypto/rand"
	"encoding/hex"
	"os"
	"strings"
	"sync"
	"time"
)

// 网页上的「开启中转」必须真的把中转弄起来，而不是只改一个标记。
//
// 以前是去读本机 coturn 的配置：读到了才把地址和账号发给客户端。
// 但服务端进程是普通用户，coturn 的 /etc/turnserver.conf 往往是 640 root:turnserver，
// 读不到就等于「这台机器没配中转」—— 网页上开关怎么点都没用，
// 只能去 SSH 跑 turn.sh 写环境变量再重启，这就是用户反复遇到的那件事。
//
// 现在反过来：读不到就自己配一份。安装脚本会留一个只有它能执行的助手
// /usr/local/bin/yingxun-turn-apply（sudo 白名单里），
// 服务端把公网地址和一对新账号交给它，它负责写 coturn 配置并重启服务。
// 全程不用人上 SSH。

const turnApplyHelper = "/usr/local/bin/yingxun-turn-apply"

var (
	turnProvMu   sync.Mutex
	turnProvBusy bool
	turnProvAt   time.Time
	turnProvNote = "还没试过"
)

func randToken(n int) string {
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		return ""
	}
	return hex.EncodeToString(b)
}

// 助手在不在（在说明这台机器跑过新版安装脚本 / turn.sh）
func turnHelperReady() bool {
	_, err := os.Stat(turnApplyHelper)
	return err == nil
}

// 让助手写配置并重启 coturn
func applyTurnWithHelper(host, user, pass string) (string, bool) {
	tries := [][]string{
		{"sudo", "-n", turnApplyHelper, host, user, pass},
		{turnApplyHelper, host, user, pass},
	}
	last := ""
	for _, a := range tries {
		out, err := runCmd(a[0], a[1:]...)
		last = strings.TrimSpace(out)
		if err == nil && strings.Contains(last, "OK") {
			return last, true
		}
		if strings.Contains(last, "password is required") || strings.Contains(last, "a terminal is required") {
			break
		}
	}
	return last, false
}

// 确保中转可用：能用就直接用，不能用就自己配一份。
// 返回每一步的说明（后台页面直接展示）和最终配置。
func (s *Server) ensureTurn() ([]string, *turnConf) {
	turnProvMu.Lock()
	if turnProvBusy {
		turnProvMu.Unlock()
		return []string{"正在配置中转，稍等再看"}, s.loadTurn()
	}
	if time.Since(turnProvAt) < 60*time.Second {
		turnProvMu.Unlock()
		return []string{"刚刚试过一次：" + turnProvNote}, s.loadTurn()
	}
	turnProvBusy = true
	turnProvAt = time.Now()
	turnProvMu.Unlock()
	defer func() {
		turnProvMu.Lock()
		turnProvBusy = false
		turnProvMu.Unlock()
	}()

	steps := []string{}

	if c := s.loadTurn(); c != nil {
		if c.listening() {
			turnProvNote = "已在运行"
			return append(steps, "中转已在运行（配置来自 "+c.Source+"）"), c
		}
		steps = append(steps, "读到配置（"+c.Source+"），但端口没通，先重启一次 coturn")
		if _, ok2 := restartCoturn(); ok2 {
			time.Sleep(1500 * time.Millisecond)
		}
		if c.listening() {
			turnProvNote = "重启后已恢复"
			return append(steps, "coturn 已拉起，中转可用"), c
		}
	}

	if !turnHelperReady() {
		turnProvNote = "本机没有配置助手"
		return append(steps,
			"读不到 coturn 配置，本机也没有 "+turnApplyHelper,
			"跑一次新版 turn.sh（或 install.sh 里的「配置语音通话中转」）装好之后，网页上点开关就能直接生效，再也不用上 SSH",
		), nil
	}

	host := publicIP()
	if host == "" {
		turnProvNote = "探测不到公网 IP"
		return append(steps, "探测不到本机公网 IP，中转没法生效"), nil
	}
	user := "yingxun"
	pass := randToken(9)
	steps = append(steps, "用助手写一份中转配置：turn:"+host+":3478")
	out, good := applyTurnWithHelper(host, user, pass)
	if out != "" {
		steps = append(steps, "助手返回："+out)
	}
	if !good {
		turnProvNote = "助手执行失败"
		return append(steps, "配置助手执行失败，中转没起来"), nil
	}

	time.Sleep(1500 * time.Millisecond)
	c := &turnConf{Host: host, Port: turnMinPort, User: user, Pass: pass, Source: "网页自动配置"}
	s.cacheTurn(c)
	if c.listening() {
		steps = append(steps, "3478 端口已通，中转可用")
	} else {
		steps = append(steps, "配置已写好，但 3478 端口还没通：云厂商安全组要放行 UDP 3478、UDP 49152-65535")
	}
	turnProvNote = "已自动配置"
	steps = append(steps, "中转已由网页配好，不用再跑脚本")
	return steps, c
}