package main

import (
	"encoding/json"
	"log"
	"net/http"
	"sync"
	"time"

	"github.com/gorilla/websocket"
)

var upgrader = websocket.Upgrader{
	ReadBufferSize:  4096,
	WriteBufferSize: 4096,
	// 原型阶段放开 Origin，生产环境应校验白名单
	CheckOrigin: func(r *http.Request) bool { return true },
}

// 一个用户可能有多个连接（手机 + 电脑同时在线）
type wsClient struct {
	userID int64
	conn   *websocket.Conn
	send   chan []byte
	hub    *Hub
	once   sync.Once
}

func (c *wsClient) close() {
	c.once.Do(func() {
		close(c.send)
	})
}

type Hub struct {
	mu      sync.RWMutex
	clients map[int64]map[*wsClient]bool
	store   *Store
}

func NewHub(st *Store) *Hub {
	return &Hub{clients: map[int64]map[*wsClient]bool{}, store: st}
}

func (h *Hub) Online(userID int64) bool {
	h.mu.RLock()
	defer h.mu.RUnlock()
	return len(h.clients[userID]) > 0
}

func (h *Hub) add(c *wsClient) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.clients[c.userID] == nil {
		h.clients[c.userID] = map[*wsClient]bool{}
	}
	h.clients[c.userID][c] = true
}

func (h *Hub) remove(c *wsClient) bool {
	h.mu.Lock()
	defer h.mu.Unlock()
	if set, ok := h.clients[c.userID]; ok {
		delete(set, c)
		if len(set) == 0 {
			delete(h.clients, c.userID)
			return true // 该用户已完全离线
		}
	}
	return false
}

// 发送给指定用户的所有在线连接
func (h *Hub) SendTo(userID int64, ev Event) {
	payload, err := json.Marshal(ev)
	if err != nil {
		return
	}
	h.mu.RLock()
	targets := make([]*wsClient, 0, len(h.clients[userID]))
	for c := range h.clients[userID] {
		targets = append(targets, c)
	}
	h.mu.RUnlock()

	for _, c := range targets {
		select {
		case c.send <- payload:
		default:
			// 缓冲满说明客户端太慢，直接踢掉避免拖垮服务
			log.Printf("ws buffer full, drop user %d", userID)
			go c.conn.Close()
		}
	}
}

// 发送给会话内所有成员
func (h *Hub) BroadcastChat(chatID int64, ev Event, except int64) {
	members, err := h.store.ChatMembers(chatID)
	if err != nil {
		return
	}
	for _, uid := range members {
		if uid == except {
			continue
		}
		h.SendTo(uid, ev)
	}
}

// 在线状态变更只告诉"和他有共同会话的人"
func (h *Hub) BroadcastPresence(userID int64, online bool) {
	peers, err := h.store.PeersOf(userID)
	if err != nil {
		return
	}
	ev := Event{Type: "presence", Data: map[string]interface{}{
		"user_id":   userID,
		"online":    online,
		"last_seen": nowMS(),
	}}
	for _, p := range peers {
		h.SendTo(p, ev)
	}
}

// 处理连接：读写循环 + 心跳
func (h *Hub) HandleWS(w http.ResponseWriter, r *http.Request, userID int64) {
	conn, err := upgrader.Upgrade(w, r, nil)
	if err != nil {
		log.Printf("upgrade error: %v", err)
		return
	}

	c := &wsClient{userID: userID, conn: conn, send: make(chan []byte, 64), hub: h}
	first := !h.Online(userID)
	h.add(c)
	h.store.TouchLastSeen(userID)
	if first {
		h.BroadcastPresence(userID, true)
	}

	go c.writeLoop()
	h.SendTo(userID, Event{Type: "ready", Data: map[string]interface{}{"user_id": userID}})

	c.readLoop() // 阻塞直到断开

	last := h.remove(c)
	h.store.TouchLastSeen(userID)
	if last {
		h.BroadcastPresence(userID, false)
	}
	c.close()
	conn.Close()
}

func (c *wsClient) writeLoop() {
	ping := time.NewTicker(30 * time.Second)
	defer ping.Stop()
	for {
		select {
		case msg, ok := <-c.send:
			if !ok {
				return
			}
			c.conn.SetWriteDeadline(time.Now().Add(10 * time.Second))
			if err := c.conn.WriteMessage(websocket.TextMessage, msg); err != nil {
				return
			}
		case <-ping.C:
			c.conn.SetWriteDeadline(time.Now().Add(10 * time.Second))
			if err := c.conn.WriteMessage(websocket.PingMessage, nil); err != nil {
				return
			}
		}
	}
}

func (c *wsClient) readLoop() {
	c.conn.SetReadLimit(64 * 1024)
	c.conn.SetPongHandler(func(string) error {
		c.conn.SetReadDeadline(time.Now().Add(90 * time.Second))
		return nil
	})
	for {
		c.conn.SetReadDeadline(time.Now().Add(90 * time.Second))
		_, raw, err := c.conn.ReadMessage()
		if err != nil {
			return
		}
		var ev InboundEvent
		if err := json.Unmarshal(raw, &ev); err != nil {
			continue
		}
		c.hub.handleInbound(c, ev)
	}
}

func (h *Hub) handleInbound(c *wsClient, ev InboundEvent) {
	switch ev.Type {
	case "ping":
		h.SendTo(c.userID, Event{Type: "pong"})

	case "typing":
		if ev.Data.ChatID == 0 || !h.store.IsMember(ev.Data.ChatID, c.userID) {
			return
		}
		h.BroadcastChat(ev.Data.ChatID, Event{Type: "typing", Data: map[string]interface{}{
			"chat_id": ev.Data.ChatID,
			"user_id": c.userID,
		}}, c.userID)

	case "read":
		if ev.Data.ChatID == 0 || !h.store.IsMember(ev.Data.ChatID, c.userID) {
			return
		}
		if ev.Data.MessageID == 0 {
			return
		}
		_ = h.store.SetLastRead(ev.Data.ChatID, c.userID, ev.Data.MessageID)
		h.BroadcastChat(ev.Data.ChatID, Event{Type: "read", Data: map[string]interface{}{
			"chat_id":            ev.Data.ChatID,
			"user_id":            c.userID,
			"last_read_message_id": ev.Data.MessageID,
		}}, c.userID)

	case "message":
		// 兜底：允许通过 WS 直接发消息（HTTP 是主通道）
		h.sendMessageViaWS(c, ev.Data.ChatID, ev.Data.Text)
	}
}
// 当前在线人数（按用户算，一个用户多设备只算一个）
func (h *Hub) OnlineCount() int {
	h.mu.RLock()
	defer h.mu.RUnlock()
	return len(h.clients)
}

// 踢下线：先发一条通知，稍等片刻再断开，让客户端能收到原因
func (h *Hub) KickUser(userID int64, reason string) {
	h.SendTo(userID, Event{Type: "kicked", Data: map[string]string{"reason": reason}})

	h.mu.RLock()
	targets := make([]*wsClient, 0, len(h.clients[userID]))
	for c := range h.clients[userID] {
		targets = append(targets, c)
	}
	h.mu.RUnlock()

	for _, c := range targets {
		go func(conn *websocket.Conn) {
			time.Sleep(300 * time.Millisecond)
			_ = conn.Close()
		}(c.conn)
	}
}
