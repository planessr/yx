package main

import (
	"crypto/rand"
	"encoding/hex"
	"sync"
	"time"
)

// 通话信令：服务端只负责牵线和对状态把关，声音走两端直连，不占服务器带宽。

const (
	callRingTimeout = 60 * time.Second // 无人接听多久自动挂断
)

type callSession struct {
	ID        string
	Caller    int64
	Callee    int64
	Media     string // audio / video
	State     string // ringing / active
	CreatedAt time.Time
}

type CallRegistry struct {
	mu     sync.Mutex
	calls  map[string]*callSession
	byUser map[int64]string // 每个用户同时只允许一通
	store  *Store
	hub    *Hub
	stopCh chan struct{}
}

func NewCallRegistry(st *Store, h *Hub) *CallRegistry {
	r := &CallRegistry{
		calls:  map[string]*callSession{},
		byUser: map[int64]string{},
		store:  st,
		hub:    h,
		stopCh: make(chan struct{}),
	}
	go r.watchdog()
	return r
}

func newCallID() string {
	b := make([]byte, 8)
	_, _ = rand.Read(b)
	return hex.EncodeToString(b)
}

// 发起呼叫。返回错误说明为什么打不通
func (r *CallRegistry) Invite(caller int64, to int64, media string) (string, string) {
	if to == 0 || to == caller {
		return "", "对方不存在"
	}
	if media == "" {
		media = "audio"
	}

	r.mu.Lock()
	defer r.mu.Unlock()

	if id, ok := r.byUser[caller]; ok {
		if c := r.calls[id]; c != nil && c.State == "active" {
			return "", "你正在通话中"
		}
		return "", "你已经有一通电话在呼叫中"
	}
	if _, ok := r.byUser[to]; ok {
		return "", "对方正在通话中"
	}
	if !r.hub.Online(to) {
		return "", "对方不在线"
	}

	id := newCallID()
	r.calls[id] = &callSession{
		ID: id, Caller: caller, Callee: to, Media: media,
		State: "ringing", CreatedAt: time.Now(),
	}
	r.byUser[caller] = id
	r.byUser[to] = id
	return id, ""
}

func (r *CallRegistry) get(id string, userID int64) (*callSession, bool) {
	r.mu.Lock()
	defer r.mu.Unlock()
	c := r.calls[id]
	if c == nil {
		return nil, false
	}
	// 只有通话双方能碰这个通话
	if c.Caller != userID && c.Callee != userID {
		return nil, false
	}
	return c, true
}

// 接听 / 挂断 / 拒绝后更新状态
func (r *CallRegistry) MarkActive(id string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if c := r.calls[id]; c != nil {
		c.State = "active"
	}
}

// 结束通话，返回对方 id 供通知
func (r *CallRegistry) End(id string) (other int64, ok bool) {
	r.mu.Lock()
	defer r.mu.Unlock()
	c := r.calls[id]
	if c == nil {
		return 0, false
	}
	delete(r.calls, id)
	delete(r.byUser, c.Caller)
	delete(r.byUser, c.Callee)
	return c.Caller, true
}

func (r *CallRegistry) Peer(id string, userID int64) (int64, bool) {
	r.mu.Lock()
	defer r.mu.Unlock()
	c := r.calls[id]
	if c == nil {
		return 0, false
	}
	if c.Caller == userID {
		return c.Callee, true
	}
	if c.Callee == userID {
		return c.Caller, true
	}
	return 0, false
}

// 客户端重新上线时，如果正好有人还在打给他，把来电补推一次
func (r *CallRegistry) PendingFor(userID int64) *callSession {
	r.mu.Lock()
	defer r.mu.Unlock()
	id, ok := r.byUser[userID]
	if !ok {
		return nil
	}
	c := r.calls[id]
	if c == nil || c.State != "ringing" || c.Callee != userID {
		return nil
	}
	return c
}

// 没人接就一直响到超时，到点双方都收一条结束通知
func (r *CallRegistry) watchdog() {
	t := time.NewTicker(5 * time.Second)
	defer t.Stop()
	for {
		select {
		case <-r.stopCh:
			return
		case <-t.C:
			now := time.Now()
			var expired []*callSession
			r.mu.Lock()
			for id, c := range r.calls {
				if c.State == "ringing" && now.Sub(c.CreatedAt) > callRingTimeout {
					expired = append(expired, c)
					delete(r.calls, id)
					delete(r.byUser, c.Caller)
					delete(r.byUser, c.Callee)
				}
			}
			r.mu.Unlock()
			for _, c := range expired {
				for _, uid := range []int64{c.Caller, c.Callee} {
					r.hub.SendTo(uid, Event{Type: "call_ended", Data: map[string]interface{}{
						"call_id": c.ID,
						"reason":  "timeout",
					}})
				}
			}
		}
	}
}
