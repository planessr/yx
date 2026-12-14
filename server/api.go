package main

import (
	"encoding/json"
	"log"
	"net/http"
	"regexp"
	"strconv"
	"strings"
)

type Server struct {
	store     *Store
	hub       *Hub
	uploadDir string
}

func ok(w http.ResponseWriter, data interface{}) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	json.NewEncoder(w).Encode(map[string]interface{}{"ok": true, "data": data})
}

func fail(w http.ResponseWriter, status int, msg string) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	json.NewEncoder(w).Encode(map[string]interface{}{"ok": false, "error": msg})
}

func decode(r *http.Request, v interface{}) error {
	return json.NewDecoder(http.MaxBytesReader(nil, r.Body, 1<<20)).Decode(v)
}

var usernameRe = regexp.MustCompile(`^[a-zA-Z0-9_]{3,32}$`)

// ---------- 鉴权 ----------

func (s *Server) handleRegister(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Username string `json:"username"`
		Password string `json:"password"`
		Nickname string `json:"nickname"`
		Invite   string `json:"invite"`
	}
	if err := decode(r, &req); err != nil {
		fail(w, 400, "请求格式错误")
		return
	}
	req.Username = strings.TrimSpace(req.Username)
	req.Nickname = strings.TrimSpace(req.Nickname)
	if !usernameRe.MatchString(req.Username) {
		fail(w, 400, "用户名需为 3-32 位字母、数字或下划线")
		return
	}
	if len([]rune(req.Password)) < 6 {
		fail(w, 400, "密码至少 6 位")
		return
	}
	if req.Nickname == "" {
		req.Nickname = req.Username
	}
	if _, _, err := s.store.GetUserByUsername(req.Username); err == nil {
		fail(w, 409, "该用户名已被注册")
		return
	}
	// 有邀请码才能注册；系统里还没有任何用户时放行，方便你自己先注册
	if s.store.CountUsers() > 0 {
		if err := s.store.ConsumeInvite(req.Invite); err != nil {
			fail(w, 403, err.Error())
			return
		}
	}
	hash, err := hashPassword(req.Password)
	if err != nil {
		fail(w, 500, "密码处理失败")
		return
	}
	u, err := s.store.CreateUser(req.Username, hash, req.Nickname)
	if err != nil {
		fail(w, 500, "注册失败："+err.Error())
		return
	}
	// 新账号自动进「萤讯团队」频道
	s.store.JoinBroadcast(u.ID)
	// 系统里的第一个账号直接成为管理员，省掉单独配账号的麻烦
	if s.store.PromoteIfNoAdmin(u.ID) {
		u.IsAdmin = true
		log.Printf("[管理员] 首个注册账号 %s 已自动设为管理员", u.Username)
	}
	sid := s.newSession(u.ID)
	tok, _ := signToken(u.ID, sid)
	ok(w, map[string]interface{}{"token": tok, "user": u})
}

func (s *Server) handleLogin(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Username string `json:"username"`
		Password string `json:"password"`
	}
	if err := decode(r, &req); err != nil {
		fail(w, 400, "请求格式错误")
		return
	}
	u, hash, err := s.store.GetUserForAuth(strings.TrimSpace(req.Username))
	if err != nil || !checkPassword(hash, req.Password) {
		fail(w, 401, "用户名或密码不正确")
		return
	}
	if u.Status == "banned" {
		fail(w, 403, "账号已被封禁，请联系管理员")
		return
	}
	// 这台设备成为唯一在线的设备：先让老设备收到下场通知，再把它的 token 作废
	if s.hub.Online(u.ID) {
		s.hub.KickUser(u.ID, "你的账号在另一台设备上登录了")
	}
	sid := s.newSession(u.ID)
	tok, _ := signToken(u.ID, sid)
	// 上次把「萤讯团队」从列表里删掉的，重新登录才回来
	s.store.ShowBroadcastChats(u.ID)
	u.Online = s.hub.Online(u.ID)
	ok(w, map[string]interface{}{"token": tok, "user": u})
}

func (s *Server) handleMe(w http.ResponseWriter, r *http.Request) {
	u, err := s.store.GetUserByID(uid(r))
	if err != nil {
		fail(w, 404, "用户不存在")
		return
	}
	u.Online = s.hub.Online(u.ID)
	ok(w, u)
}

// ---------- 用户 ----------

func (s *Server) handleSearchUsers(w http.ResponseWriter, r *http.Request) {
	q := strings.TrimSpace(r.URL.Query().Get("q"))
	limit := 20
	list, err := s.store.SearchUsers(q, uid(r), limit)
	if err != nil {
		fail(w, 500, "搜索失败")
		return
	}
	for _, u := range list {
		u.Online = s.hub.Online(u.ID)
	}
	ok(w, list)
}

// ---------- 会话 ----------

func (s *Server) handleListChats(w http.ResponseWriter, r *http.Request) {
	list, err := s.store.ListChats(uid(r))
	if err != nil {
		fail(w, 500, "读取会话失败")
		return
	}
	for _, c := range list {
		if c.Peer != nil {
			c.Peer.Online = s.hub.Online(c.Peer.ID)
		}
	}
	ok(w, list)
}

func (s *Server) handleCreateDirect(w http.ResponseWriter, r *http.Request) {
	var req struct {
		PeerID int64 `json:"peer_id"`
	}
	if err := decode(r, &req); err != nil || req.PeerID == 0 {
		fail(w, 400, "缺少 peer_id")
		return
	}
	me := uid(r)
	if req.PeerID == me {
		fail(w, 400, "不能和自己建立会话")
		return
	}
	if _, err := s.store.GetUserByID(req.PeerID); err != nil {
		fail(w, 404, "对方用户不存在")
		return
	}
	// 必须是好友才能开聊，跟微信一个规矩
	if !s.store.IsFriend(me, req.PeerID) {
		fail(w, 403, "还不是好友，先发个好友申请")
		return
	}
	chatID, err := s.store.GetOrCreateDirectChat(me, req.PeerID)
	if err != nil {
		fail(w, 500, "创建会话失败")
		return
	}
	chat, err := s.store.GetChat(me, chatID)
	if err != nil {
		fail(w, 500, "读取会话失败")
		return
	}
	ok(w, chat)
}

func chatIDFromPath(r *http.Request) int64 {
	id, _ := strconv.ParseInt(r.PathValue("id"), 10, 64)
	return id
}

func (s *Server) handleListMessages(w http.ResponseWriter, r *http.Request) {
	chatID := chatIDFromPath(r)
	me := uid(r)
	if chatID == 0 || !s.store.IsMember(chatID, me) {
		fail(w, 403, "无权访问该会话")
		return
	}
	beforeID, _ := strconv.ParseInt(r.URL.Query().Get("before_id"), 10, 64)
	limit := 30
	if v := r.URL.Query().Get("limit"); v != "" {
		if n, err := strconv.Atoi(v); err == nil && n > 0 {
			if n > 100 {
				n = 100
			}
			limit = n
		}
	}
	since := s.store.ClearedAt(chatID, me)
	if afterID, _ := strconv.ParseInt(r.URL.Query().Get("after_id"), 10, 64); afterID > 0 {
		list, err := s.store.ListMessagesAfter(chatID, afterID, 300, since)
		if err != nil {
			fail(w, 500, "读取消息失败")
			return
		}
		// 只回增量，客户端拼到本地那份前面就够了
		ok(w, map[string]interface{}{
			"messages":       list,
			"has_more":       false,
			"incremental":    true,
			"my_last_read":   s.store.LastReadOf(chatID, me),
			"peer_last_read": s.store.PeerLastRead(chatID, me),
		})
		return
	}
	msgs, err := s.store.ListMessages(chatID, beforeID, limit+1, since)
	if err != nil {
		fail(w, 500, "读取消息失败")
		return
	}
	hasMore := false
	if len(msgs) > limit {
		hasMore = true
		msgs = msgs[len(msgs)-limit:]
	}
	if msgs == nil {
		msgs = []*Message{}
	}
	ok(w, map[string]interface{}{
		"messages":       msgs,
		"has_more":       hasMore,
		"my_last_read":   s.store.LastReadOf(chatID, me),
		"peer_last_read": s.store.PeerLastRead(chatID, me),
	})
}

func (s *Server) handleSendMessage(w http.ResponseWriter, r *http.Request) {
	chatID := chatIDFromPath(r)
	me := uid(r)
	if chatID == 0 || !s.store.IsMember(chatID, me) {
		fail(w, 403, "无权访问该会话")
		return
	}
	var req struct {
		ClientMsgID string `json:"client_msg_id"`
		Type        string `json:"type"`
		Text        string `json:"text"`
		ReplyTo     int64  `json:"reply_to"`
		Media       *Media `json:"media"`
	}
	if err := decode(r, &req); err != nil {
		fail(w, 400, "请求格式错误")
		return
	}
	req.Type = strings.TrimSpace(req.Type)
	if req.Type == "" {
		req.Type = "text"
	}
	// 私聊里：被拉黑就别再发；不是好友也不发（删好友、拉黑都会断在这里）
	if peer, ok := s.store.DirectPeer(chatID, me); ok {
		// 两个方向分开说：是我拉黑了他，还是他拉黑了我
		if s.store.HasBlocked(me, peer) {
			fail(w, 403, "你已把对方拉黑，请解除拉黑")
			return
		}
		if s.store.HasBlocked(peer, me) {
			fail(w, 403, "对方已将你拉黑")
			return
		}
		if !s.store.IsFriend(me, peer) {
			fail(w, 403, "你们还不是好友，加个好友再聊")
			return
		}
	}
	// 「萤讯团队」是公告频道：只有管理员能发言，别人只能看
	if s.store.IsBroadcastChat(chatID) && !s.store.IsAdminUser(me) {
		fail(w, 403, "「"+broadcastTitle+"」只有管理员能发言")
		return
	}
	if req.Type == "text" && strings.TrimSpace(req.Text) == "" {
		fail(w, 400, "消息内容不能为空")
		return
	}
	if len([]rune(req.Text)) > 5000 {
		fail(w, 400, "消息过长")
		return
	}
	// 图片、视频、语音、文件都必须带上上传时拿到的文件编号
	if req.Type == "image" || req.Type == "video" || req.Type == "audio" || req.Type == "file" {
		if req.Media == nil || req.Media.ID <= 0 {
			fail(w, 400, "缺少附件")
			return
		}
		// 确认这个文件确实是你传的、还没被清理
		f, err := s.store.GetMediaFile(req.Media.ID)
		if err != nil || f.DeletedAt != 0 {
			fail(w, 400, "附件不存在或已失效")
			return
		}
		if f.UploaderID != me {
			fail(w, 403, "附件不属于你")
			return
		}
		if f.Size > s.store.UploadLimitBytes(normKind(f.Kind)) {
			fail(w, 413, "附件过大")
			return
		}
		req.Media.Size = f.Size
		req.Media.URL = ""
		// 缩略图也要是自己传的、还在的，否则直接丢掉
		if req.Media.ThumbID > 0 {
			tf, terr := s.store.GetMediaFile(req.Media.ThumbID)
			if terr != nil || tf.DeletedAt != 0 || tf.UploaderID != me {
				req.Media.ThumbID = 0
			}
		}
	} else {
		req.Media = nil
	}
	if req.ReplyTo != 0 && !s.store.MessageExists(req.ReplyTo) {
		req.ReplyTo = 0
	}
	// 这条对话之前被删掉了，有人说话就重新回到双方列表里
	_ = s.store.UnhideChat(chatID)
	msg, err := s.deliverMessage(chatID, me, req.ClientMsgID, req.Type, req.Text, req.ReplyTo, req.Media)
	if err != nil {
		fail(w, 500, "发送失败")
		return
	}
	if req.Media != nil && req.Media.ID > 0 {
		if err := s.store.BindMediaFile(req.Media.ID, chatID, msg.ID, me); err != nil {
			log.Printf("[附件] 绑定会话失败 #%d：%v", req.Media.ID, err)
		}
	}
	if req.Media != nil && req.Media.ThumbID > 0 {
		if err := s.store.BindMediaFile(req.Media.ThumbID, chatID, msg.ID, me); err != nil {
			log.Printf("[附件] 缩略图绑定失败 #%d：%v", req.Media.ThumbID, err)
		}
	}
	ok(w, msg)
}

// 统一发送：落库 + 推送给会话内所有在线成员（含自己的其它设备，实现多端同步）
func (s *Server) deliverMessage(chatID, senderID int64, clientMsgID, typ, text string, replyTo int64, media *Media) (*Message, error) {
	if clientMsgID == "" {
		clientMsgID = strconv.FormatInt(nowMS(), 10) + "-" + strconv.FormatInt(senderID, 10)
	}
	msg, err := s.store.InsertMessage(chatID, senderID, clientMsgID, typ, text, replyTo, media)
	if err != nil {
		return nil, err
	}
	// 带上发送者昵称，客户端在后台收到推送时直接用于通知标题
	if u, err := s.store.GetUserByID(senderID); err == nil {
		msg.SenderNickname = u.Nickname
		msg.SenderAvatar = u.Avatar
	}
	s.hub.BroadcastChat(chatID, Event{Type: "message.new", Data: msg}, 0)
	return msg, nil
}

func (h *Hub) sendMessageViaWS(c *wsClient, chatID int64, text string) {
	if chatID == 0 || !h.store.IsMember(chatID, c.userID) {
		return
	}
	msg, err := h.store.InsertMessage(chatID, c.userID, "", "text", text, 0, nil)
	if err != nil {
		return
	}
	h.BroadcastChat(chatID, Event{Type: "message.new", Data: msg}, 0)
}

func (s *Server) handleRead(w http.ResponseWriter, r *http.Request) {
	chatID := chatIDFromPath(r)
	me := uid(r)
	if chatID == 0 || !s.store.IsMember(chatID, me) {
		fail(w, 403, "无权访问该会话")
		return
	}
	var req struct {
		MessageID int64 `json:"message_id"`
	}
	if err := decode(r, &req); err != nil || req.MessageID == 0 {
		fail(w, 400, "缺少 message_id")
		return
	}
	_ = s.store.SetLastRead(chatID, me, req.MessageID)
	s.hub.BroadcastChat(chatID, Event{Type: "read", Data: map[string]interface{}{
		"chat_id":              chatID,
		"user_id":              me,
		"last_read_message_id": req.MessageID,
	}}, me)
	ok(w, map[string]bool{"done": true})
}

func (s *Server) handleWS(w http.ResponseWriter, r *http.Request) {
	token := tokenFromRequest(r)
	userID, sid, err := parseTokenFull(token)
	if err != nil {
		fail(w, 401, "未登录")
		return
	}
	if !s.sessionValid(userID, sid) {
		fail(w, 401, "账号已在另一台设备登录")
		return
	}
	if u, err := s.store.GetUserByID(userID); err == nil && u.Status == "banned" {
		fail(w, 403, "账号已被封禁")
		return
	}
	s.hub.HandleWS(w, r, userID)
}

func (s *Server) handleHealth(w http.ResponseWriter, r *http.Request) {
	ok(w, map[string]interface{}{"status": "up", "time": nowMS()})
}

func logging(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !strings.HasPrefix(r.URL.Path, "/ws") {
			log.Printf("%s %s", r.Method, r.URL.Path)
		}
		next.ServeHTTP(w, r)
	})
}
