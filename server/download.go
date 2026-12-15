package main

import (
	"log"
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

	// 安装包放在对象存储上就直接把请求交给对象存储：手机从 CDN 拉，
	// 这台机器一个字节都不出。后台没配桶时下面的本地文件逻辑照旧。
	if loc := s.apkLocation(); loc == apkOnObject {
		if u := s.releaseCDNURL(); u != "" {
			http.Redirect(w, r, u, http.StatusFound)
			return
		}
	}

	// 后台传上来的包优先，其次才是缓存和旧位置
	candidates := []string{
		s.releaseApkPath(),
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
		// 本机没有就去拉一份存下来。客户端拿到 200 就能直接下，
		// 以后再有人更新直接命中缓存，不用再碰 GitHub
		want := s.store.GetSetting("release_version")
		if rel := s.hostedRelease(); rel != nil {
			want = rel.Version
		}
		p, err := s.ensureApkFile(name, want)
		if err != nil {
			log.Printf("[下载] 安装包拉取失败：%v", err)
			fail(w, 503, "安装包正在准备，请稍后再试")
			return
		}
		path = p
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
