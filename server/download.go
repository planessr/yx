package main

import (
	"net/http"
	"os"
	"path/filepath"
	"strings"
)

// GET /download/{name}
// 手机检查更新后直接从这台服务器下安装包，国内线路几秒就下完，
// 不用再绕 GitHub 那些时通时不通的加速源。
func (s *Server) handleDownloadApk(w http.ResponseWriter, r *http.Request) {
	name := filepath.Base(r.PathValue("name"))
	if name == "" || name == "." || name == "/" {
		fail(w, 400, "文件名为空")
		return
	}
	// 只放行 apk，免得把数据目录里的别的东西下载出去
	if !strings.HasSuffix(strings.ToLower(name), ".apk") {
		fail(w, 403, "只提供安装包下载")
		return
	}

	// 两个位置都找：数据根目录和 data 目录
	candidates := []string{
		filepath.Join(s.uploadDir, "..", name),
		filepath.Join(s.uploadDir, name),
		filepath.Join(".", name),
	}
	var path string
	for _, c := range candidates {
		if st, err := os.Stat(c); err == nil && !st.IsDir() {
			path = c
			break
		}
	}
	if path == "" {
		fail(w, 404, "服务器上还没有更新包")
		return
	}

	f, err := os.Open(path)
	if err != nil {
		fail(w, 500, "打不开文件")
		return
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil {
		fail(w, 500, "读不到文件信息")
		return
	}

	w.Header().Set("Content-Type", "application/vnd.android.package-archive")
	w.Header().Set("Content-Disposition", "attachment; filename=\""+name+"\"")
	w.Header().Set("Cache-Control", "public, max-age=300")
	// ServeContent 自带 Range 支持，断点续传和下载器都认
	http.ServeContent(w, r, name, st.ModTime(), f)
}