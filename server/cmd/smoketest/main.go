package main

// 端到端冒烟测试：模拟两个用户（alice / bob）完成注册、实时收发、历史拉取、已读回执
import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"time"

	"github.com/gorilla/websocket"
)

var base = "http://localhost:8088"

type resp struct {
	OK    bool            `json:"ok"`
	Data  json.RawMessage `json:"data"`
	Error string          `json:"error"`
}

func call(method, path, token string, body interface{}) resp {
	var buf io.Reader
	if body != nil {
		b, _ := json.Marshal(body)
		buf = bytes.NewReader(b)
	}
	req, _ := http.NewRequest(method, base+path, buf)
	req.Header.Set("Content-Type", "application/json")
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	r, err := http.DefaultClient.Do(req)
	if err != nil {
		fmt.Println("请求失败:", err)
		os.Exit(1)
	}
	defer r.Body.Close()
	raw, _ := io.ReadAll(r.Body)
	var out resp
	json.Unmarshal(raw, &out)
	return out
}

func check(name string, cond bool, extra ...interface{}) {
	if cond {
		fmt.Printf("  [通过] %s\n", name)
		return
	}
	fmt.Printf("  [失败] %s %v\n", name, extra)
	os.Exit(1)
}

func readEvent(conn *websocket.Conn, want string, timeout time.Duration) map[string]interface{} {
	deadline := time.Now().Add(timeout)
	for time.Now().Before(deadline) {
		conn.SetReadDeadline(time.Now().Add(timeout))
		_, raw, err := conn.ReadMessage()
		if err != nil {
			return nil
		}
		var ev map[string]interface{}
		json.Unmarshal(raw, &ev)
		if ev["type"] == want {
			return ev
		}
	}
	return nil
}

func main() {
	suffix := fmt.Sprintf("%d", time.Now().UnixNano()%100000)
	uA, uB := "alice"+suffix, "bob"+suffix

	fmt.Println("1. 注册两个用户")
	ra := call("POST", "/api/v1/auth/register", "", map[string]string{"username": uA, "password": "123456", "nickname": "爱丽丝"})
	check("alice 注册成功", ra.OK, ra.Error)
	var authA struct {
		Token string `json:"token"`
		User  struct {
			ID int64 `json:"id"`
		} `json:"user"`
	}
	json.Unmarshal(ra.Data, &authA)

	rb := call("POST", "/api/v1/auth/register", "", map[string]string{"username": uB, "password": "123456", "nickname": "鲍勃"})
	check("bob 注册成功", rb.OK, rb.Error)
	var authB struct {
		Token string `json:"token"`
		User  struct {
			ID int64 `json:"id"`
		} `json:"user"`
	}
	json.Unmarshal(rb.Data, &authB)
	fmt.Printf("     alice id=%d, bob id=%d\n", authA.User.ID, authB.User.ID)

	fmt.Println("2. 登录校验")
	rl := call("POST", "/api/v1/auth/login", "", map[string]string{"username": uA, "password": "123456"})
	check("正确密码登录成功", rl.OK, rl.Error)
	rl2 := call("POST", "/api/v1/auth/login", "", map[string]string{"username": uA, "password": "wrong"})
	check("错误密码被拒绝", !rl2.OK, rl2)

	fmt.Println("3. 建立 WebSocket 长连接（两人同时在线）")
	hdr := http.Header{}
	cA, _, err := websocket.DefaultDialer.Dial("ws://localhost:8088/ws?token="+authA.Token, hdr)
	check("alice WS 已连接", err == nil, err)
	cB, _, err := websocket.DefaultDialer.Dial("ws://localhost:8088/ws?token="+authB.Token, hdr)
	check("bob WS 已连接", err == nil, err)
	defer cA.Close()
	defer cB.Close()
	check("alice 收到 ready", readEvent(cA, "ready", 3*time.Second) != nil)

	fmt.Println("4. 创建私聊会话")
	rc := call("POST", "/api/v1/chats/direct", authA.Token, map[string]interface{}{"peer_id": authB.User.ID})
	check("会话创建成功", rc.OK, rc.Error)
	var chat struct {
		ID    int64  `json:"id"`
		Title string `json:"title"`
	}
	json.Unmarshal(rc.Data, &chat)
	check("会话标题是对方昵称", chat.Title == "鲍勃", chat.Title)
	fmt.Printf("     chat_id=%d\n", chat.ID)

	fmt.Println("5. 发消息 + 实时推送")
	rm := call("POST", fmt.Sprintf("/api/v1/chats/%d/messages", chat.ID), authA.Token,
		map[string]string{"client_msg_id": "c-1", "text": "在吗？测试一下"})
	check("alice 发送成功", rm.OK, rm.Error)

	ev := readEvent(cB, "message.new", 5*time.Second)
	check("bob 实时收到消息", ev != nil)
	if ev != nil {
		d := ev["data"].(map[string]interface{})
		check("消息内容正确", d["text"] == "在吗？测试一下", d["text"])
	}

	// 幂等：同一个 client_msg_id 再发一次，不应产生两条
	rm2 := call("POST", fmt.Sprintf("/api/v1/chats/%d/messages", chat.ID), authA.Token,
		map[string]string{"client_msg_id": "c-1", "text": "在吗？测试一下"})
	var m1, m2 struct {
		ID int64 `json:"id"`
	}
	json.Unmarshal(rm.Data, &m1)
	json.Unmarshal(rm2.Data, &m2)
	check("重复发送被幂等去重", m1.ID == m2.ID, m1.ID, m2.ID)

	fmt.Println("6. 对方回复")
	call("POST", fmt.Sprintf("/api/v1/chats/%d/messages", chat.ID), authB.Token,
		map[string]string{"client_msg_id": "c-b1", "text": "在的，收到"})
	ev = readEvent(cA, "message.new", 5*time.Second)
	check("alice 实时收到回复", ev != nil)

	fmt.Println("7. 拉取历史消息")
	rh := call("GET", fmt.Sprintf("/api/v1/chats/%d/messages?limit=20", chat.ID), authA.Token, nil)
	check("历史消息拉取成功", rh.OK, rh.Error)
	var hist struct {
		Messages []struct {
			Text string `json:"text"`
		} `json:"messages"`
	}
	json.Unmarshal(rh.Data, &hist)
	check("历史消息按时间正序且有 2 条", len(hist.Messages) == 2 && hist.Messages[0].Text == "在吗？测试一下", len(hist.Messages))

	fmt.Println("8. 已读回执 + 未读数")
	call("POST", fmt.Sprintf("/api/v1/chats/%d/read", chat.ID), authB.Token, map[string]interface{}{"message_id": m1.ID})
	evRead := readEvent(cA, "read", 5*time.Second)
	check("alice 收到 bob 的已读回执", evRead != nil)

	rlst := call("GET", "/api/v1/chats", authA.Token, nil)
	var chats []struct {
		UnreadCount int `json:"unread_count"`
	}
	json.Unmarshal(rlst.Data, &chats)
	check("alice 未读数为 1", len(chats) == 1 && chats[0].UnreadCount == 1, chats)

	fmt.Println("9. 在线状态")
	rsu := call("GET", "/api/v1/users?q="+uB, authA.Token, nil)
	var users []struct {
		Online bool `json:"online"`
	}
	json.Unmarshal(rsu.Data, &users)
	check("bob 显示为在线", len(users) == 1 && users[0].Online, users)

	fmt.Println("10. 越权访问拦截")
	rForbid := call("GET", fmt.Sprintf("/api/v1/chats/%d/messages", chat.ID), "bad-token", nil)
	check("无效 token 被拒绝", !rForbid.OK)

	fmt.Println("\n全部用例通过：注册 / 登录 / 建会话 / 实时收发 / 幂等 / 历史 / 已读 / 未读 / 在线 / 鉴权")
}
