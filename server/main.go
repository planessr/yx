package main

import (
	"crypto/rand"
	"encoding/hex"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// 版本号，构建时可用 -ldflags "-X main.appVersion=x.y.z" 覆盖
var appVersion = "0.1.0"

func main() {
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
	store.migrateExistingChatsToFriends()
	store.messageMigrate()

	// 中转文件保留时长，可按需调整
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
	log.Printf("[附件] 投递后保留 %v，无人接收 %v 后清理", mediaGrace, mediaTTL)

	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", srv.handleHealth)

	mux.HandleFunc("GET /download/{name}", srv.handleDownloadApk)
	mux.HandleFunc("GET /api/v1/version", srv.handleVersion)

	mux.HandleFunc("POST /api/v1/auth/register", srv.handleRegister)
	mux.HandleFunc("POST /api/v1/auth/login", srv.handleLogin)
	mux.HandleFunc("GET /api/v1/me", srv.authMiddleware(srv.handleMe))
	mux.HandleFunc("GET /api/v1/users", srv.authMiddleware(srv.handleSearchUsers))

	mux.HandleFunc("GET /api/v1/chats", srv.authMiddleware(srv.handleListChats))
	mux.HandleFunc("POST /api/v1/chats/direct", srv.authMiddleware(srv.handleCreateDirect))
	mux.HandleFunc("GET /api/v1/chats/{id}/messages", srv.authMiddleware(srv.handleListMessages))
	mux.HandleFunc("POST /api/v1/chats/{id}/messages", srv.authMiddleware(srv.handleSendMessage))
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

	// 连麦配置：走不走自建中转服由这里决定
	mux.HandleFunc("GET /api/v1/ice", srv.authMiddleware(srv.handleICE))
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
	mux.HandleFunc("POST /api/v1/friends/unblock", srv.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
		srv.handleUnblockUser(w, r, uid(r))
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
	mux.HandleFunc("GET /admin/api/sys/net", srv.adminAuth(srv.handleAdminSysNet))
	mux.HandleFunc("GET /admin/api/users", srv.adminAuth(srv.handleAdminUsers))
	mux.HandleFunc("POST /admin/api/logout", srv.handleAdminLogout)
	mux.HandleFunc("POST /admin/api/user/status", srv.adminAuth(srv.handleAdminSetStatus))
	mux.HandleFunc("POST /admin/api/user/password", srv.adminAuth(srv.handleAdminResetPassword))
	mux.HandleFunc("POST /admin/api/user/delete", srv.adminAuth(srv.handleAdminDeleteUser))
	mux.HandleFunc("POST /admin/api/user/admin", srv.adminAuth(srv.handleAdminSetAdmin))
	mux.HandleFunc("POST /admin/api/user/profile", srv.adminAuth(srv.handleAdminUpdateUser))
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
	mux.HandleFunc("POST /admin/api/cleanup/run", srv.adminAuth(srv.handleAdminRunCleanup))
	mux.HandleFunc("POST /admin/api/cleanup/user", srv.adminAuth(srv.handleAdminCleanupUser))
	mux.HandleFunc("POST /admin/api/view/toggle", srv.adminAuth(srv.handleAdminToggleView))
	mux.HandleFunc("GET /admin/api/chats", srv.adminAuth(srv.handleAdminChats))
	mux.HandleFunc("GET /admin/api/messages", srv.adminAuth(srv.handleAdminMessages))

	// 首次启动创建管理员，并启动定时清理
	ensureAdmin(store)
	startCleanupScheduler(srv)

	// 简易 CORS，方便用浏览器/调试工具直接调
	handler := cors(logging(mux))

	h := &http.Server{
		Addr:              addr,
		Handler:           handler,
		ReadHeaderTimeout: 10 * time.Second,
	}
	log.Printf("萤讯服务已启动：http://localhost%s  (ws: /ws)", addr)
	log.Printf("管理面板：http://localhost%s/admin", addr)
	if err := h.ListenAndServe(); err != nil {
		log.Fatal(err)
	}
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
