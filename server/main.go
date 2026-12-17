package main

import (
	"bufio"
	"crypto/rand"
	"crypto/tls"
	"encoding/hex"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// 版本号，构建时可用 -ldflags "-X main.appVersion=x.y.z" 覆盖
var appVersion = "0.1.0"

// fixTimeZone 把进程时区钉在东八区。
// 云主机默认多半是 UTC，time.Now() 出来就是 UTC，
// 后台「发布时间」、日志时间戳、聊天里按天数的统计全都会差 8 小时。
// 显式设了 TZ 的尊重 TZ，否则尽量用 Asia/Shanghai，取不到再退回固定 +8。
func fixTimeZone() {
	if os.Getenv("TZ") != "" {
		return
	}
	if loc, err := time.LoadLocation("Asia/Shanghai"); err == nil {
		time.Local = loc
		return
	}
	time.Local = time.FixedZone("CST", 8*3600)
}

func main() {
	fixTimeZone()
	// 一启动就记下"我是谁、我是什么版本、我从哪个文件跑起来的"
	logBootIdentity()
	addr := env("ADDR", ":8080")
	dbPath := env("DB_PATH", "data/yunxin.db")

	// JWT 密钥：优先环境变量，否则本地持久化一份随机密钥
	secret := os.Getenv("JWT_SECRET")
	if secret == "" {
		secret = loadOrCreateSecret("data/.jwt_secret")
		log.Println("[提示] 未设置 JWT_SECRET，已使用本地生成的密钥")
	}
	jwtSecret = []byte(secret)

	if err := os.MkdirAll(filepath.Dir(dbPath), 0o755); err != nil {
		log.Fatalf("创建数据目录失败: %v", err)
	}
	// 消息加密密钥跟数据库放同一个目录，备份时两个一起拷走才有用
	msgKeyPath = filepath.Join(filepath.Dir(dbPath), ".msg_key")

	store, err := OpenStore(dbPath)
	if err != nil {
		log.Fatalf("打开数据库失败: %v", err)
	}
	// 老库里的明文消息补加密，后台慢慢跑，不影响启动
	go func() {
		n, err := store.EncryptPlainMessages()
		if err != nil {
			log.Printf("[加密] 历史消息补加密中断：%v", err)
		}
		if n > 0 {
			log.Printf("[加密] 已把 %d 条历史明文消息改成密文", n)
		}
	}()
	hub := NewHub(store)
	uploadDir := env("UPLOAD_DIR", "data/uploads")
	if err := os.MkdirAll(uploadDir, 0o755); err != nil {
		log.Fatalf("创建上传目录失败: %v", err)
	}
	// 通话登记表挂在实时通道上，语音流不经过服务器
	hub.calls = NewCallRegistry(store, hub)

	srv := &Server{store: store, hub: hub, uploadDir: uploadDir}

	// 对象存储配置存在库里，由管理员在后台页面填
	if err := store.initSettings(); err != nil {
		log.Printf("[存储] 配置表初始化失败：%v", err)
	}
	initCos()
	srv.applyCosFromSettings()
	srv.applyApkStorageFromSettings()
	srv.startAutoReleaseCheck()
	srv.startAutoServerCheck()

	// 好友、邀请码、资料相关的新表
	if err := store.friendMigrate(); err != nil {
		log.Printf("[好友] 建表失败：%v", err)
	}
	if err := store.inviteMigrate(); err != nil {
		log.Printf("[邀请码] 建表失败：%v", err)
	}
	if err := store.blockMigrate(); err != nil {
		log.Printf("[拉黑] 表结构检查失败：%v", err)
	}
	if err := store.profileMigrate(); err != nil {
		// 列已存在会报错，忽略即可
		log.Printf("[资料] 字段检查：%v", err)
	}
	if err := store.pinMigrate(); err != nil {
		log.Printf("[置顶] 表结构检查失败：%v", err)
	}
	if err := store.emailMigrate(); err != nil {
		log.Printf("[邮箱] 表结构检查失败：%v", err)
	}
	if err := store.emailMigrate(); err != nil {
		log.Printf("[邮箱] 表结构检查失败：%v", err)
	}
	store.migrateExistingChatsToFriends()
	store.JoinBroadcastAll()
	store.messageMigrate()

	// 附件清理：默认不自动删。当年那套"投递后 7 天 / 无人领 7 天"的定时器
	// 会把手滑发出去的图片悄悄弄成"文件已过期"，现在统一交给后台的
	// 自动清理 + 手动清理来管，想要老行为就把 MEDIA_AUTO_CLEAN 设成 1。
	if env("MEDIA_AUTO_CLEAN", "0") == "1" {
		mediaAutoClean = true
		if v := envInt("MEDIA_GRACE_SECONDS", 604800); v > 0 {
			mediaGrace = time.Duration(v) * time.Second
		}
		if v := envInt("MEDIA_TTL_HOURS", 720); v > 0 {
			mediaTTL = time.Duration(v) * time.Hour
		}
		if v := envInt("MEDIA_SCAN_SECONDS", 30); v > 0 {
			cleanTicks = time.Duration(v) * time.Second
		}
		srv.startMediaCleaner()
		log.Printf("[附件] 自动清理已开启：投递后保留 %v，无人接收 %v 后清理", mediaGrace, mediaTTL)
	} else {
		log.Printf("[附件] 自动清理已关闭，附件长期保留，由后台清理规则决定")
	}

	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", srv.handleHealth)

	mux.HandleFunc("GET /download/{name}", srv.handleDownloadApk)
	mux.HandleFunc("GET /api/v1/version", srv.handleVersion)
	mux.HandleFunc("GET /api/v1/app/history", srv.handleAppHistory)
	// 客户端上传前先问一句能传多大，别自己写死
	mux.HandleFunc("GET /api/v1/limits", func(w http.ResponseWriter, r *http.Request) {
		ok(w, srv.store.UploadLimits())
	})
	// 节日挂件开关：客户端启动时拉一下（不用登录，登录页也能提前切图标）
	mux.HandleFunc("GET /api/v1/festival", srv.handleGetFestival)

	mux.HandleFunc("POST /api/v1/auth/register", srv.handleRegister)
	mux.HandleFunc("POST /api/v1/auth/login", srv.handleLogin)
	// 邮箱验证：发码、邮箱免密登录、新设备二次验证、找回密码
	mux.HandleFunc("GET /api/v1/auth/config", srv.handleAuthConfig)
	mux.HandleFunc("POST /api/v1/auth/email/code", srv.handleEmailCode)
	mux.HandleFunc("POST /api/v1/auth/login/email", srv.handleEmailLogin)
	mux.HandleFunc("POST /api/v1/auth/login/verify", srv.handleLoginVerify)
	mux.HandleFunc("POST /api/v1/auth/password/reset", srv.handlePasswordReset)
	mux.HandleFunc("GET /api/v1/me", srv.authMiddleware(srv.handleMe))
	mux.HandleFunc("GET /api/v1/users", srv.authMiddleware(srv.handleSearchUsers))

	mux.HandleFunc("GET /api/v1/chats", srv.authMiddleware(srv.handleListChats))
	mux.HandleFunc("POST /api/v1/chats/direct", srv.authMiddleware(srv.handleCreateDirect))
	mux.HandleFunc("GET /api/v1/chats/{id}/messages", srv.authMiddleware(srv.handleListMessages))
	mux.HandleFunc("GET /api/v1/chats/{id}/search", srv.authMiddleware(srv.handleSearchMessages))
	mux.HandleFunc("GET /api/v1/chats/{id}/media", srv.authMiddleware(srv.handleChatMedia))
	mux.HandleFunc("POST /api/v1/chats/{id}/messages", srv.authMiddleware(srv.handleSendMessage))
	mux.HandleFunc("POST /api/v1/messages/{id}/forward", srv.authMiddleware(srv.handleForwardMessage))
	mux.HandleFunc("POST /api/v1/messages/{id}/edit", srv.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
		srv.handleEditMessage(w, r, uid(r))
	}))
	mux.HandleFunc("POST /api/v1/messages/{id}/delete", srv.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
		srv.handleDeleteMessage(w, r, uid(r))
	}))
	mux.HandleFunc("POST /api/v1/messages/{id}/replace", srv.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
		srv.handleReplaceMedia(w, r, uid(r))
	}))
	mux.HandleFunc("POST /api/v1/chats/{id}/read", srv.authMiddleware(srv.handleRead))
	// 消息表情回应：同一个表情再点一次取消
	mux.HandleFunc("POST /api/v1/messages/{id}/react", srv.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
		srv.handleReact(w, r, uid(r))
	}))
	// 双人小游戏的对局心跳（不落库）
	mux.HandleFunc("POST /api/v1/chats/{id}/game", srv.authMiddleware(srv.handleGameRelay))

	// 一起养的萤火虫：看状态、喂食/摸摸/逗它、改名
	mux.HandleFunc("GET /api/v1/chats/{id}/pet", srv.authMiddleware(srv.handleGetPet))
	mux.HandleFunc("POST /api/v1/chats/{id}/pet/action", srv.authMiddleware(srv.handlePetAction))
	mux.HandleFunc("POST /api/v1/chats/{id}/pet/name", srv.authMiddleware(srv.handlePetName))
	// 领养：一方申请、对方点头，两个人都同意才成
	mux.HandleFunc("POST /api/v1/chats/{id}/pet/claim", srv.authMiddleware(srv.handlePetClaim))
	mux.HandleFunc("POST /api/v1/chats/{id}/pet/claim/answer", srv.authMiddleware(srv.handlePetClaimAnswer))
	mux.HandleFunc("POST /api/v1/chats/{id}/pet/dismiss", srv.authMiddleware(srv.handlePetDismiss))

	// 连麦配置：走不走自建中转服由这里决定
	mux.HandleFunc("GET /api/v1/ice", srv.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
		srv.handleICE(w, r, uid(r))
	}))
	// 通话进度上报（只写日志，方便排查接不通）
	mux.HandleFunc("POST /api/v1/call/diag", srv.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
		srv.handleCallDiag(w, r, uid(r))
	}))

	// 好友
	mux.HandleFunc("GET /api/v1/friends", srv.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
		srv.handleFriendList(w, r, uid(r))
	}))
	mux.HandleFunc("GET /api/v1/friends/requests", srv.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
		srv.handleFriendRequests(w, r, uid(r))
	}))
	mux.HandleFunc("GET /api/v1/friends/history", srv.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
		srv.handleFriendHistory(w, r, uid(r))
	}))
	mux.HandleFunc("POST /api/v1/friends/remark", srv.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
		srv.handleFriendRemark(w, r, uid(r))
	}))
	mux.HandleFunc("POST /api/v1/friends/request", srv.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
		srv.handleFriendRequest(w, r, uid(r))
	}))
	mux.HandleFunc("POST /api/v1/friends/respond", srv.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
		srv.handleFriendRespond(w, r, uid(r))
	}))
	mux.HandleFunc("POST /api/v1/friends/remove", srv.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
		srv.handleFriendRemove(w, r, uid(r))
	}))
	mux.HandleFunc("POST /api/v1/friends/block", srv.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
		srv.handleBlockUser(w, r, uid(r))
	}))
	mux.HandleFunc("GET /api/v1/friends/relation", srv.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
		srv.handleFriendRelation(w, r, uid(r))
	}))
	mux.HandleFunc("POST /api/v1/friends/unblock", srv.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
		srv.handleUnblockUser(w, r, uid(r))
	}))
	// 置顶 / 取消置顶
	mux.HandleFunc("POST /api/v1/chats/{id}/pin", srv.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
		srv.handlePinChat(w, r, uid(r))
	}))
	// 清空我这边的聊天记录
	mux.HandleFunc("POST /api/v1/chats/{id}/clear", srv.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
		srv.handleClearChat(w, r, uid(r))
	}))

	// 资料
	mux.HandleFunc("POST /api/v1/me/profile", srv.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
		srv.handleUpdateProfile(w, r, uid(r))
	}))
	mux.HandleFunc("POST /api/v1/me/avatar", srv.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
		srv.handleUploadAvatar(w, r, uid(r))
	}))
	mux.HandleFunc("POST /api/v1/me/password", srv.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
		srv.handleChangePassword(w, r, uid(r))
	}))
	// 账号与安全：邮箱、新设备验证开关、登录设备
	mux.HandleFunc("POST /api/v1/me/email/code", srv.authMiddleware(srv.handleMeEmailCode))
	mux.HandleFunc("POST /api/v1/me/email/bind", srv.authMiddleware(srv.handleBindEmail))
	mux.HandleFunc("POST /api/v1/me/security", srv.authMiddleware(srv.handleSecuritySwitch))
	mux.HandleFunc("GET /api/v1/me/devices", srv.authMiddleware(srv.handleListDevices))
	mux.HandleFunc("POST /api/v1/me/devices/remove", srv.authMiddleware(srv.handleRemoveDevice))
	mux.HandleFunc("POST /api/v1/me/username", srv.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
		srv.handleUpdateUsername(w, r, uid(r))
	}))
	mux.HandleFunc("GET /api/v1/avatar/{id}", srv.handleAvatar)

	// 手机直传对象存储：先要地址，传完回报
	mux.HandleFunc("POST /api/v1/media/presign", srv.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
		srv.handleMediaPresign(w, r, uid(r))
	}))
	mux.HandleFunc("POST /api/v1/media/{id}/commit", srv.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
		srv.handleMediaCommit(w, r, uid(r))
	}))
	mux.HandleFunc("POST /api/v1/upload", srv.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
		srv.handleUpload(w, r, uid(r))
	}))
	// 中转文件：鉴权后下载，接收完成即通知服务端删除
	mux.HandleFunc("GET /api/v1/media/{id}/meta", srv.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
		srv.handleMediaMeta(w, r, uid(r))
	}))
	mux.HandleFunc("POST /api/v1/media/{id}/share", srv.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
		srv.handleShareMedia(w, r, uid(r))
	}))
	// 分享直链：浏览器里没有登录态，靠链接自带的签名放行
	mux.HandleFunc("GET /s/{token}", srv.handleShareOpen)
	mux.HandleFunc("GET /api/v1/media/{id}", srv.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
		srv.handleGetMedia(w, r, uid(r))
	}))
	mux.HandleFunc("POST /api/v1/media/{id}/ack", srv.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
		srv.handleAckMedia(w, r, uid(r))
	}))

	mux.HandleFunc("/ws", srv.handleWS)

	// ---------- 管理面板 ----------
	mux.HandleFunc("GET /admin", srv.handleAdminPage)
	mux.HandleFunc("GET /admin/{$}", srv.handleAdminPage)
	mux.HandleFunc("GET /favicon.ico", srv.handleFavicon)
	mux.HandleFunc("GET /favicon.png", srv.handleFavicon)
	mux.HandleFunc("GET /admin/api/status", srv.handleAdminStatus)
	mux.HandleFunc("POST /admin/api/login", srv.handleAdminLogin)
	mux.HandleFunc("GET /admin/api/overview", srv.adminAuth(srv.handleAdminOverview))
	mux.HandleFunc("GET /admin/api/sys/state", srv.adminAuth(srv.handleAdminSysState))
	mux.HandleFunc("POST /admin/api/sys/check", srv.adminAuth(srv.handleAdminSysCheck))
	mux.HandleFunc("POST /admin/api/sys/auto", srv.adminAuth(srv.handleAdminSysAuto))
	mux.HandleFunc("POST /admin/api/sys/apply", srv.adminAuth(srv.handleAdminSysApply))
	mux.HandleFunc("GET /admin/api/sys/apply", srv.adminAuth(srv.handleAdminSysApplyProgress))
	mux.HandleFunc("GET /admin/api/sys/update-log", srv.adminAuth(srv.handleAdminUpdateLog))
	mux.HandleFunc("GET /admin/api/sys/net", srv.adminAuth(srv.handleAdminSysNet))
	mux.HandleFunc("POST /admin/api/sys/path", srv.adminAuth(srv.handleAdminSetPath))
	mux.HandleFunc("POST /admin/api/sys/account", srv.adminAuth(srv.handleAdminAccount))
	mux.HandleFunc("POST /admin/api/media/to-object", srv.adminAuth(srv.handleAdminMigrateMedia))
	mux.HandleFunc("GET /admin/api/media/probe", srv.adminAuth(srv.handleAdminProbeMedia))
	mux.HandleFunc("GET /admin/api/media/limits", srv.adminAuth(srv.handleAdminGetLimits))
	mux.HandleFunc("POST /admin/api/media/limits", srv.adminAuth(srv.handleAdminSetLimits))
	mux.HandleFunc("GET /admin/api/festival", srv.adminAuth(srv.handleAdminGetFestival))
	mux.HandleFunc("POST /admin/api/festival", srv.adminAuth(srv.handleAdminSetFestival))
	mux.HandleFunc("GET /admin/api/sys/turn", srv.adminAuth(srv.handleAdminGetTurn))
	mux.HandleFunc("POST /admin/api/sys/turn", srv.adminAuth(srv.handleAdminSetTurn))
	mux.HandleFunc("POST /admin/api/sys/turn/repair", srv.adminAuth(srv.handleAdminRepairTurn))
	mux.HandleFunc("GET /admin/api/sys/guard", srv.adminAuth(srv.handleAdminGetGuard))
	mux.HandleFunc("POST /admin/api/sys/guard", srv.adminAuth(srv.handleAdminSetGuard))
	mux.HandleFunc("GET /admin/api/users", srv.adminAuth(srv.handleAdminUsers))
	mux.HandleFunc("POST /admin/api/logout", srv.handleAdminLogout)
	mux.HandleFunc("POST /admin/api/user/status", srv.adminAuth(srv.handleAdminSetStatus))
	mux.HandleFunc("POST /admin/api/user/password", srv.adminAuth(srv.handleAdminResetPassword))
	mux.HandleFunc("POST /admin/api/user/delete", srv.adminAuth(srv.handleAdminDeleteUser))
	mux.HandleFunc("POST /admin/api/user/admin", srv.adminAuth(srv.handleAdminSetAdmin))
	mux.HandleFunc("POST /admin/api/user/profile", srv.adminAuth(srv.handleAdminUpdateUser))
	mux.HandleFunc("GET /admin/api/mail", srv.adminAuth(srv.handleAdminMailGet))
	mux.HandleFunc("POST /admin/api/mail", srv.adminAuth(srv.handleAdminMailSave))
	mux.HandleFunc("POST /admin/api/mail/test", srv.adminAuth(srv.handleAdminMailTest))
	mux.HandleFunc("GET /admin/api/mail/templates", srv.adminAuth(srv.handleAdminMailTemplates))
	mux.HandleFunc("POST /admin/api/mail/templates", srv.adminAuth(srv.handleAdminMailTemplateSave))
	mux.HandleFunc("POST /admin/api/mail/preview", srv.adminAuth(srv.handleAdminMailPreview))
	mux.HandleFunc("GET /admin/api/invites", srv.adminAuth(srv.handleAdminInvites))
	mux.HandleFunc("POST /admin/api/invites", srv.adminAuth(srv.handleAdminCreateInvite))
	mux.HandleFunc("POST /admin/api/invites/delete", srv.adminAuth(srv.handleAdminDeleteInvite))
	mux.HandleFunc("GET /admin/api/storage", srv.adminAuth(srv.handleAdminGetStorage))
	mux.HandleFunc("POST /admin/api/storage", srv.adminAuth(srv.handleAdminSetStorage))
	mux.HandleFunc("POST /admin/api/storage/test", srv.adminAuth(srv.handleAdminTestStorage))
	mux.HandleFunc("GET /admin/api/release", srv.adminAuth(srv.handleAdminGetRelease))
	mux.HandleFunc("GET /admin/api/release/storage", srv.adminAuth(srv.handleAdminApkStorage))
	mux.HandleFunc("POST /admin/api/release/storage", srv.adminAuth(srv.handleAdminSetApkStorage))
	mux.HandleFunc("POST /admin/api/release/storage/test", srv.adminAuth(srv.handleAdminTestApkStorage))
	mux.HandleFunc("POST /admin/api/release/auto", srv.adminAuth(srv.handleAdminSetAutoCheck))
	mux.HandleFunc("POST /admin/api/release/check", srv.adminAuth(srv.handleAdminReleaseCheck))
	mux.HandleFunc("POST /admin/api/release/repush", srv.adminAuth(srv.handleAdminReleaseRepush))
	mux.HandleFunc("POST /admin/api/release/pull", srv.adminAuth(srv.handleAdminReleasePull))
	mux.HandleFunc("GET /admin/api/release/pull", srv.adminAuth(srv.handleAdminReleasePullProgress))
	mux.HandleFunc("POST /admin/api/release/upload", srv.adminAuth(srv.handleAdminReleaseUpload))
	mux.HandleFunc("POST /admin/api/release/meta", srv.adminAuth(srv.handleAdminReleaseMeta))
	mux.HandleFunc("POST /admin/api/release/clear", srv.adminAuth(srv.handleAdminReleaseClear))
	mux.HandleFunc("GET /admin/api/update", srv.adminAuth(srv.handleAdminGetUpdate))
	mux.HandleFunc("POST /admin/api/update", srv.adminAuth(srv.handleAdminSetUpdate))
	mux.HandleFunc("GET /admin/api/cleanup/config", srv.adminAuth(srv.handleAdminGetCleanup))
	mux.HandleFunc("POST /admin/api/cleanup/config", srv.adminAuth(srv.handleAdminSetCleanup))
	mux.HandleFunc("POST /admin/api/messages/purge", srv.adminAuth(srv.handleAdminPurgeMessages))
	mux.HandleFunc("POST /admin/api/message/delete", srv.adminAuth(srv.handleAdminDeleteMessage))
	mux.HandleFunc("POST /admin/api/chat/purge", srv.adminAuth(srv.handleAdminPurgeChat))
	mux.HandleFunc("POST /admin/api/media/purge", srv.adminAuth(srv.handleAdminPurgeMedia))
	mux.HandleFunc("POST /admin/api/media/orphans", srv.adminAuth(srv.handleAdminScanOrphans))
	mux.HandleFunc("POST /admin/api/media/orphans/purge", srv.adminAuth(srv.handleAdminPurgeOrphans))
	mux.HandleFunc("POST /admin/api/cleanup/run", srv.adminAuth(srv.handleAdminRunCleanup))
	mux.HandleFunc("POST /admin/api/cleanup/user", srv.adminAuth(srv.handleAdminCleanupUser))
	mux.HandleFunc("POST /admin/api/cleanup/history/delete", srv.adminAuth(srv.handleAdminCleanupLogDelete))
	mux.HandleFunc("POST /admin/api/view/toggle", srv.adminAuth(srv.handleAdminToggleView))
	mux.HandleFunc("GET /admin/api/chats", srv.adminAuth(srv.handleAdminChats))
	mux.HandleFunc("GET /admin/api/pets", srv.adminAuth(srv.handleAdminPets))
	mux.HandleFunc("POST /admin/api/pet/grant", srv.adminAuth(srv.handleAdminPetGrant))
	mux.HandleFunc("GET /admin/api/messages", srv.adminAuth(srv.handleAdminMessages))

	// 首次启动创建管理员，并启动定时清理
	ensureAdmin(store)
	startCleanupScheduler(srv)
	// 通话中转守护：配置在、端口不通就自己把 coturn 拉起来
	go srv.watchTurn()

	// 后台入口路径：可在后台「系统」页改，忘了就看 data/admin_path.txt
	dataRoot = filepath.Dir(dbPath)
	ap := initAdminPath(store)

	// 简易 CORS，方便用浏览器/调试工具直接调
	handler := logging(srv.adminPathRewrite(cors(mux)))

	// TLS：证书放在 data/tls/ 下就自动开加密，没有证书则全班走明文。
	// 自签证书只发给自己这台服务器的 App，不需要域名，也不涉及备案。
	// 同一个端口既收 http 也收 https（靠首字节区分），这样老 App 和新 App
	// 谁先更新都不会断，升级顺序不用讲究。
	tlsDir := env("TLS_DIR", filepath.Join(filepath.Dir(dbPath), "tls"))
	certFile := env("TLS_CERT", filepath.Join(tlsDir, "server.crt"))
	keyFile := env("TLS_KEY", filepath.Join(tlsDir, "server.key"))

	var tlsConf *tls.Config
	if fileExists(certFile) && fileExists(keyFile) {
		cert, err := tls.LoadX509KeyPair(certFile, keyFile)
		if err != nil {
			log.Fatalf("[TLS] 证书加载失败（%s）：%v", certFile, err)
		}
		tlsConf = &tls.Config{
			Certificates: []tls.Certificate{cert},
			MinVersion:   tls.VersionTLS12,
		}
		log.Printf("[TLS] 已启用加密传输，证书：%s", certFile)
	} else {
		log.Printf("[TLS] 未找到证书（%s），当前只支持明文传输", certFile)
	}

	ln, err := net.Listen("tcp", addr)
	if err != nil {
		log.Fatalf("监听 %s 失败: %v", addr, err)
	}
	if tlsConf != nil {
		log.Printf("萤讯服务已启动：https://localhost%s  (wss: /ws，同端口兼容 http/ws)", addr)
		log.Printf("管理面板：https://localhost%s%s", addr, ap)
	} else {
		log.Printf("萤讯服务已启动：http://localhost%s  (ws: /ws)", addr)
		log.Printf("管理面板：http://localhost%s%s", addr, ap)
	}
	if ap != "/admin" {
		log.Printf("提示：/admin 这个旧地址已经关闭，只能用 %s 进后台", ap)
	}
	if err := serveMixed(ln, handler, tlsConf); err != nil {
		log.Fatal(err)
	}
}

// serveMixed 在同一端口上分流明文和 TLS 连接
func serveMixed(ln net.Listener, handler http.Handler, tlsConf *tls.Config) error {
	for {
		c, err := ln.Accept()
		if err != nil {
			return err
		}
		go handleMixed(c, handler, tlsConf)
	}
}

// handleMixed 看第一个字节：0x16 是 TLS 握手，否则按明文 HTTP 处理
func handleMixed(c net.Conn, handler http.Handler, tlsConf *tls.Config) {
	defer func() {
		if r := recover(); r != nil {
			_ = c.Close()
		}
	}()

	br := bufio.NewReader(c)
	_ = c.SetReadDeadline(time.Now().Add(10 * time.Second))
	first, err := br.Peek(1)
	if err != nil {
		_ = c.Close()
		return
	}
	_ = c.SetReadDeadline(time.Time{})

	var conn net.Conn = &peekedConn{Conn: c, r: br}
	if tlsConf != nil && first[0] == 0x16 {
		conn = tls.Server(conn, tlsConf)
	}
	srv := &http.Server{Handler: handler, ReadHeaderTimeout: 10 * time.Second}
	_ = srv.Serve(&singleConnListener{conn: conn})
}

// peekedConn 让 bufio 已经读走的那一个字节还能被正常读到
type peekedConn struct {
	net.Conn
	r *bufio.Reader
}

func (p *peekedConn) Read(b []byte) (int, error) { return p.r.Read(b) }

// singleConnListener 把一个已有连接伪装成 listener，交给 http.Server 处理
type singleConnListener struct {
	conn net.Conn
	done bool
}

func (l *singleConnListener) Accept() (net.Conn, error) {
	if l.done {
		return nil, io.EOF
	}
	l.done = true
	return l.conn, nil
}

func (l *singleConnListener) Close() error   { return nil }
func (l *singleConnListener) Addr() net.Addr { return l.conn.LocalAddr() }

// fileExists 判断是不是一个普通文件
func fileExists(p string) bool {
	st, err := os.Stat(p)
	return err == nil && st.Mode().IsRegular()
}

func envInt(k string, def int) int {
	if v := os.Getenv(k); v != "" {
		if n, err := strconv.Atoi(v); err == nil {
			return n
		}
	}
	return def
}

func env(k, def string) string {
	if v := strings.TrimSpace(os.Getenv(k)); v != "" {
		return v
	}
	return def
}

func loadOrCreateSecret(path string) string {
	if b, err := os.ReadFile(path); err == nil && len(b) >= 32 {
		return strings.TrimSpace(string(b))
	}
	buf := make([]byte, 32)
	_, _ = rand.Read(buf)
	s := hex.EncodeToString(buf)
	_ = os.MkdirAll(filepath.Dir(path), 0o755)
	_ = os.WriteFile(path, []byte(s), 0o600)
	return s
}

func cors(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Access-Control-Allow-Origin", "*")
		w.Header().Set("Access-Control-Allow-Methods", "GET,POST,PUT,DELETE,OPTIONS")
		w.Header().Set("Access-Control-Allow-Headers", "Content-Type,Authorization")
		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		next.ServeHTTP(w, r)
	})
}
