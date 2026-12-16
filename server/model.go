package main

// 用户
type User struct {
	ID       int64  `json:"id"`
	Username string `json:"username"`
	Nickname string `json:"nickname"`
	Avatar   string `json:"avatar"`
	// 资料卡上的补充信息，没填就不下发
	Age       int    `json:"age,omitempty"`
	Region    string `json:"region,omitempty"`
	Gender    string `json:"gender,omitempty"`
	CreatedAt int64  `json:"created_at"`
	LastSeen  int64  `json:"last_seen"`
	// 拍一拍后缀：对方双击我头像时显示「拍了拍我的___」
	PokeSuffix string `json:"poke_suffix,omitempty"`
	// 好友备注名：只对设置备注的那个人下发，没设就是空
	Remark string `json:"remark,omitempty"`
	Online bool   `json:"online"`
	// 账号状态：active 正常 / banned 已封禁
	Status  string `json:"status,omitempty"`
	IsAdmin bool   `json:"is_admin,omitempty"`
	// 仅管理面板返回，普通接口不带
	MessageCount int64 `json:"message_count,omitempty"`
	// 客户端上报的版本，只有管理面板会用到
	AppVersion string `json:"app_version,omitempty"`
	AppOS      string `json:"app_os,omitempty"`
	ChatCount  int    `json:"chat_count,omitempty"`
	// 邮箱：对外只给脱敏后的地址，明文留在 emailRaw 里给后端逻辑用
	Email       string `json:"email,omitempty"`
	EmailBound  bool   `json:"email_bound"`
	SecureLogin bool   `json:"secure_login"`
	// 仅管理面板返回，明文邮箱方便排查
	AdminEmail string `json:"admin_email,omitempty"`

	emailRaw      string
	emailVerified bool
}

// 把明文邮箱折叠成 ab***@qq.com 这种形式
func (u *User) fillEmail() {
	u.emailRaw = normEmail(u.emailRaw)
	u.EmailBound = u.emailRaw != "" && u.emailVerified
	if u.EmailBound {
		u.Email = maskEmail(u.emailRaw)
	} else {
		u.Email = ""
	}
}

// 消息
type Message struct {
	ID          int64  `json:"id"`
	ChatID      int64  `json:"chat_id"`
	SenderID    int64  `json:"sender_id"`
	ClientMsgID string `json:"client_msg_id"`
	Type        string `json:"type"` // text / image / file / system
	Text        string `json:"text"`
	ReplyTo     int64  `json:"reply_to"`
	CreatedAt   int64  `json:"created_at"`
	EditedAt    int64  `json:"edited_at"`
	// 表情回应，原样下发 JSON：{"❤️":[1],"😂":[2]}
	Reactions string `json:"reactions,omitempty"`
	Deleted   bool   `json:"deleted,omitempty"`
	// 图片/视频消息的附件信息
	Media *Media `json:"media,omitempty"`
	// 仅实时推送时填充，供客户端通知栏显示"谁发的"
	SenderNickname string `json:"sender_nickname,omitempty"`
	// 通知栏大图用：发送者的头像（相对路径或完整地址）
	SenderAvatar string `json:"sender_avatar,omitempty"`
}

// 附件（图片或视频）
type Media struct {
	ID       int64  `json:"id,omitempty"` // 中转文件编号，下载和确认都靠它
	URL      string `json:"url"`
	Width    int    `json:"width,omitempty"`
	Height   int    `json:"height,omitempty"`
	Size     int64  `json:"size,omitempty"`
	Duration int    `json:"duration,omitempty"` // 视频或语音时长，秒
	ThumbID  int64  `json:"thumb_id,omitempty"` // 缩略图文件编号，列表里先显示它
	Original bool   `json:"original,omitempty"` // 是否按原图发送
	Name     string `json:"name,omitempty"`     // 原始文件名，文件消息用
}

// 会话（列表项）
type Chat struct {
	ID          int64    `json:"id"`
	Type        string   `json:"type"` // direct / group
	Title       string   `json:"title"`
	Peer        *User    `json:"peer,omitempty"`
	LastMessage *Message `json:"last_message,omitempty"`
	UnreadCount int      `json:"unread_count"`
	UpdatedAt   int64    `json:"updated_at"`
	Pinned      bool     `json:"pinned"`
}

// 推送事件统一外壳
type Event struct {
	Type string      `json:"type"`
	Data interface{} `json:"data,omitempty"`
}

// 客户端上行事件
type InboundEvent struct {
	Type string `json:"type"`
	Data struct {
		ChatID    int64  `json:"chat_id"`
		MessageID int64  `json:"message_id"`
		Text      string `json:"text"`

		// 通话相关
		CallID    string `json:"call_id"`
		To        int64  `json:"to"`
		From      int64  `json:"from"`
		Media     string `json:"media"`
		SDP       string `json:"sdp"`
		SDPType   string `json:"sdp_type"`
		Candidate string `json:"candidate"`
		MID       string `json:"sdp_mid"`
		MLine     int    `json:"sdp_mline_index"`
		Reason    string `json:"reason"`
	} `json:"data"`
}
