package main

import (
	_ "embed"
	"net/http"
)

// 管理面板页面，编译进二进制，部署时不用额外带文件
//
//go:embed admin.html
var adminHTML []byte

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
