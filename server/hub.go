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
	// 后台「已连接设备」用
	since time.Time
	ip    string
	ua    string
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
	calls   *CallRegistry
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

// 全员广播（节日挂件开关这类全局配置用）：发给所有在线用户的全部连接
func (h *Hub) BroadcastAll(ev Event) {
	payload, err := json.Marshal(ev)
	if err != nil {
		return
	}
	h.mu.RLock()
	targets := make([]*wsClient, 0, len(h.clients))
	for _, conns := range h.clients {
		for c := range conns {
			targets = append(targets, c)
		}
	}
	h.mu.RUnlock()
	for _, c := range targets {
		select {
		case c.send <- payload:
		default:
			log.Printf("ws buffer full, drop user %d", c.userID)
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

	c := &wsClient{userID: userID, conn: conn, send: make(chan []byte, 64), hub: h,
		since: time.Now(), ip: clientIP(r), ua: r.UserAgent()}
	first := !h.Online(userID)
	h.add(c)
	h.store.TouchLastSeen(userID)
	if first {
		h.BroadcastPresence(userID, true)
	}

	go c.writeLoop()
	h.SendTo(userID, Event{Type: "ready", Data: map[string]interface{}{"user_id": userID}})

	// 刚上线：如果正好有人打给他，补一回来电，别让呼叫白白响到超时
	if pending := h.calls.PendingFor(userID); pending != nil {
		name := ""
		if caller, err := h.store.GetUserByID(pending.Caller); err == nil && caller != nil {
			name = caller.Nickname
			if name == "" {
				name = caller.Username
			}
		}
		h.SendTo(userID, Event{Type: "call_incoming", Data: map[string]interface{}{
			"call_id":   pending.ID,
			"from":      pending.Caller,
			"from_name": name,
			"media":     pending.Media,
			"resumed":   true,
		}})
	}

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
			"chat_id":              ev.Data.ChatID,
			"user_id":              c.userID,
			"last_read_message_id": ev.Data.MessageID,
		}}, c.userID)

	case "message":
		// 兜底：允许通过 WS 直接发消息（HTTP 是主通道）
		h.sendMessageViaWS(c, ev.Data.ChatID, ev.Data.Text)

	// ---- 语音通话信令 ----
	case "call_invite":
		h.handleCallInvite(c, ev.Data.To, ev.Data.Media)

	case "call_accept":
		if sess, ok := h.calls.get(ev.Data.CallID, c.userID); !ok || sess.State != "ringing" {
			log.Printf("[通话] 收到接听但通话不存在或已不是响铃状态 call=%s user=%d", ev.Data.CallID, c.userID)
			return
		}
		log.Printf("[通话] %d 接听了 %s，通知主叫", c.userID, ev.Data.CallID)
		h.calls.MarkActive(ev.Data.CallID)
		if peer, ok := h.calls.Peer(ev.Data.CallID, c.userID); ok {
			h.SendTo(peer, Event{Type: "call_accepted", Data: map[string]interface{}{
				"call_id": ev.Data.CallID,
				"from":    c.userID,
			}})
		}

	case "call_reject":
		if _, ok := h.calls.get(ev.Data.CallID, c.userID); !ok {
			return
		}
		if peer, ok := h.calls.Peer(ev.Data.CallID, c.userID); ok {
			h.SendTo(peer, Event{Type: "call_rejected", Data: map[string]interface{}{
				"call_id": ev.Data.CallID,
				"from":    c.userID,
			}})
		}
		if sess, ok := h.calls.End(ev.Data.CallID); ok {
			h.recordCall(sess, "rejected", c.userID)
		}

	case "call_cancel":
		if _, ok := h.calls.get(ev.Data.CallID, c.userID); !ok {
			return
		}
		if peer, ok := h.calls.Peer(ev.Data.CallID, c.userID); ok {
			h.SendTo(peer, Event{Type: "call_canceled", Data: map[string]interface{}{
				"call_id": ev.Data.CallID,
				"from":    c.userID,
			}})
		}
		if sess, ok := h.calls.End(ev.Data.CallID); ok {
			h.recordCall(sess, "canceled", c.userID)
		}

	case "call_end":
		if _, ok := h.calls.get(ev.Data.CallID, c.userID); !ok {
			return
		}
		reason := ev.Data.Reason
		if reason == "" {
			reason = "hangup"
		}
		if peer, ok := h.calls.Peer(ev.Data.CallID, c.userID); ok {
			h.SendTo(peer, Event{Type: "call_ended", Data: map[string]interface{}{
				"call_id": ev.Data.CallID,
				"reason":  reason,
				"from":    c.userID,
			}})
		}
		if sess, ok := h.calls.End(ev.Data.CallID); ok {
			h.recordCall(sess, "ended", c.userID)
		}

	// ---- 媒体通道协商，原样转给对方 ----
	case "webrtc_offer", "webrtc_answer", "webrtc_ice", "webrtc_need_offer":
		sess, ok := h.calls.get(ev.Data.CallID, c.userID)
		if !ok {
			log.Printf("[通话] %s 的信令 %s 找不到通话记录，丢弃", ev.Data.CallID, ev.Type)
			return
		}
		peer, ok := h.calls.Peer(ev.Data.CallID, c.userID)
		if !ok {
			log.Printf("[通话] %s 的信令 %s 找不到对端，丢弃", ev.Data.CallID, ev.Type)
			return
		}
		// 兜底：被叫都开始发 offer 了，说明它已经接了，但接听这条信令可能
		// 在它切前后台时丢掉了。这时候补一条给主叫，别让它一直干等。
		if ev.Type == "webrtc_offer" && sess.State == "ringing" {
			h.calls.MarkActive(ev.Data.CallID)
			if caller := sess.Caller; caller != c.userID {
				h.SendTo(caller, Event{Type: "call_accepted", Data: map[string]interface{}{
					"call_id": ev.Data.CallID,
					"from":    c.userID,
				}})
				log.Printf("[通话] %s 补发接听通知给主叫 %d", ev.Data.CallID, caller)
			}
		}
		if ev.Type != "webrtc_ice" {
			log.Printf("[通话] %s 转发 %s：%d -> %d", ev.Data.CallID, ev.Type, c.userID, peer)
		}
		h.SendTo(peer, Event{Type: ev.Type, Data: map[string]interface{}{
			"call_id":         ev.Data.CallID,
			"from":            c.userID,
			"sdp":             ev.Data.SDP,
			"sdp_type":        ev.Data.SDPType,
			"candidate":       ev.Data.Candidate,
			"sdp_mid":         ev.Data.MID,
			"sdp_mline_index": ev.Data.MLine,
		}})
	}
}

// 发起呼叫：查对方是否在线、是否忙，再把来电推过去
func (h *Hub) handleCallInvite(c *wsClient, to int64, media string) {
	target, err := h.store.GetUserByID(to)
	if err != nil || target == nil {
		h.SendTo(c.userID, Event{Type: "call_failed", Data: map[string]interface{}{
			"reason": "对方不存在",
		}})
		return
	}
	if h.store.HasBlocked(c.userID, to) {
		h.SendTo(c.userID, Event{Type: "call_failed", Data: map[string]interface{}{
			"reason": "你已把对方拉黑，请解除拉黑",
		}})
		return
	}
	if h.store.HasBlocked(to, c.userID) {
		h.SendTo(c.userID, Event{Type: "call_failed", Data: map[string]interface{}{
			"reason": "对方已将你拉黑",
		}})
		return
	}
	callID, reason := h.calls.Invite(c.userID, to, media)
	if callID == "" {
		h.SendTo(c.userID, Event{Type: "call_failed", Data: map[string]interface{}{
			"reason": reason,
		}})
		return
	}

	name := ""
	if me, err := h.store.GetUserByID(c.userID); err == nil && me != nil {
		name = me.Nickname
		if name == "" {
			name = me.Username
		}
	}

	log.Printf("[通话] %d 呼叫 %d，通话号 %s", c.userID, to, callID)
	h.SendTo(to, Event{Type: "call_incoming", Data: map[string]interface{}{
		"call_id":   callID,
		"from":      c.userID,
		"from_name": name,
		"media":     media,
	}})
	// 给主叫回执，确认已经拨出去了
	h.SendTo(c.userID, Event{Type: "call_ringing", Data: map[string]interface{}{
		"call_id": callID,
	}})
}

// 一条在线连接，给后台看的
type DeviceConn struct {
	UserID     int64  `json:"user_id"`
	Nickname   string `json:"nickname"`
	Username   string `json:"username"`
	IP         string `json:"ip"`
	UA         string `json:"ua"`
	Since      int64  `json:"since"`
	ConnCount  int    `json:"conn_count"`
	AppVersion string `json:"app_version"`
	AppOS      string `json:"app_os"`
}

// 当前所有在线连接，带昵称和客户端上报的版本
func (h *Hub) Snapshot() []DeviceConn {
	h.mu.RLock()
	list := make([]DeviceConn, 0, len(h.clients))
	for uid, set := range h.clients {
		d := DeviceConn{UserID: uid, ConnCount: len(set)}
		var earliest time.Time
		for c := range set {
			if earliest.IsZero() || c.since.Before(earliest) {
				earliest = c.since
			}
			if d.IP == "" {
				d.IP = c.ip
			}
			if d.UA == "" {
				d.UA = c.ua
			}
		}
		if !earliest.IsZero() {
			d.Since = earliest.UnixMilli()
		}
		list = append(list, d)
	}
	h.mu.RUnlock()

	// 昵称和版本另外查，别在锁里做数据库 IO
	for i := range list {
		_ = h.store.db.QueryRow(`SELECT COALESCE(nickname,''),username,
			COALESCE(app_version,''),COALESCE(app_os,'') FROM users WHERE id=?`, list[i].UserID).
			Scan(&list[i].Nickname, &list[i].Username, &list[i].AppVersion, &list[i].AppOS)
	}
	return list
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

// 昵称或头像变了，通知所有跟他有会话的人刷新
func (h *Hub) BroadcastProfile(userID int64, nickname, avatar string) {
	data := map[string]interface{}{
		"user_id":  userID,
		"nickname": nickname,
		"avatar":   avatar,
	}
	// 资料卡的年龄段、地区、性别也跟着刷新
	if u, err := h.store.GetUserByID(userID); err == nil && u != nil {
		data["age"] = u.Age
		data["region"] = u.Region
		data["gender"] = u.Gender
	}
	ev := Event{Type: "profile_changed", Data: data}
	for _, peer := range h.store.ChatPeerIDs(userID) {
		h.SendTo(peer, ev)
	}
	h.SendTo(userID, ev)
}
