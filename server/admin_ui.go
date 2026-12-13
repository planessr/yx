package main

import (
	_ "embed"
	"net/http"
)

// 管理面板页面，编译进二进制，部署时不用额外带文件
//
//go:embed admin.html
var adminHTML []byte

// 应用图标，后台页签和左上角品牌位都用它，省得再塞一份 base64 进页面
//
//go:embed static/icon.png
var appIconPNG []byte

func (s *Server) handleAdminPage(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path != "/admin" && r.URL.Path != "/admin/" {
		http.NotFound(w, r)
		return
	}
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	_, _ = w.Write(adminHTML)
}

// 浏览器页签图标：/favicon.ico 与 /favicon.png 都给同一张图
func (s *Server) handleFavicon(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "image/png")
	w.Header().Set("Cache-Control", "public, max-age=86400")
	_, _ = w.Write(appIconPNG)
}
