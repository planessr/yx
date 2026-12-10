package main

import (
	"crypto/rand"
	"encoding/hex"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"
)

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
	store, err := OpenStore(dbPath)
	if err != nil {
		log.Fatalf("打开数据库失败: %v", err)
	}
	hub := NewHub(store)
	srv := &Server{store: store, hub: hub}

	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", srv.handleHealth)

	mux.HandleFunc("POST /api/v1/auth/register", srv.handleRegister)
	mux.HandleFunc("POST /api/v1/auth/login", srv.handleLogin)
	mux.HandleFunc("GET /api/v1/me", authMiddleware(srv.handleMe))
	mux.HandleFunc("GET /api/v1/users", authMiddleware(srv.handleSearchUsers))

	mux.HandleFunc("GET /api/v1/chats", authMiddleware(srv.handleListChats))
	mux.HandleFunc("POST /api/v1/chats/direct", authMiddleware(srv.handleCreateDirect))
	mux.HandleFunc("GET /api/v1/chats/{id}/messages", authMiddleware(srv.handleListMessages))
	mux.HandleFunc("POST /api/v1/chats/{id}/messages", authMiddleware(srv.handleSendMessage))
	mux.HandleFunc("POST /api/v1/chats/{id}/read", authMiddleware(srv.handleRead))

	mux.HandleFunc("/ws", srv.handleWS)

	// 简易 CORS，方便用浏览器/调试工具直接调
	handler := cors(logging(mux))

	h := &http.Server{
		Addr:              addr,
		Handler:           handler,
		ReadHeaderTimeout: 10 * time.Second,
	}
	log.Printf("萤讯服务已启动：http://localhost%s  (ws: /ws)", addr)
	if err := h.ListenAndServe(); err != nil {
		log.Fatal(err)
	}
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