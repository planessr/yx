package main

// 附件诊断：后台点一下，就能看到「这份附件在对象存储那边到底是什么状态」。
// 直传能成功、下载却报 403/404 的时候，光看客户端提示猜不出原因，
// 这里直接把 HEAD/GET 的状态码和对象存储回的原话摊出来。

import (
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"
)

func probeURL(method, u string) (int, string) {
	req, err := http.NewRequest(method, u, nil)
	if err != nil {
		return 0, err.Error()
	}
	if method == "GET" {
		req.Header.Set("Range", "bytes=0-0")
	}
	resp, err := (&http.Client{Timeout: 15 * time.Second}).Do(req)
	if err != nil {
		return 0, err.Error()
	}
	defer resp.Body.Close()
	b, _ := io.ReadAll(io.LimitReader(resp.Body, 300))
	return resp.StatusCode, strings.TrimSpace(string(b))
}

func (s *Server) handleAdminProbeMedia(w http.ResponseWriter, r *http.Request) {
	limit := 8
	if v := r.URL.Query().Get("limit"); v != "" {
		if n, err := strconv.Atoi(v); err == nil && n > 0 && n <= 30 {
			limit = n
		}
	}
	var list []*MediaFile
	for _, st := range []string{"cos", "s3", "local"} {
		ms, err := s.store.MediaByStorage(st)
		if err != nil {
			continue
		}
		list = append(list, ms...)
	}
	sort.Slice(list, func(i, j int) bool { return list[i].ID > list[j].ID })
	if len(list) > limit {
		list = list[:limit]
	}
	out := []map[string]interface{}{}
	for _, m := range list {
		row := map[string]interface{}{
			"id":      m.ID,
			"path":    m.Path,
			"storage": m.Storage,
			"size":    m.Size,
			"msg":     m.MessageID,
		}
		switch m.Storage {
		case "cos", "s3":
			st := storeByKind(m.Storage)
			if st == nil {
				row["error"] = "记录里的 " + m.Storage + " 桶现在没启用"
				break
			}
			code, body := probeURL("HEAD", st.HeadURL(m.Path, 10*time.Minute))
			row["head"] = code
			if code != 200 {
				row["head_body"] = body
			}
			code2, body2 := probeURL("GET", st.DownloadURL(m.Path, 10*time.Minute))
			row["get"] = code2
			if code2 != 200 && code2 != 206 {
				row["get_body"] = body2
			}
		default:
			full := filepath.Join(s.uploadDir, filepath.FromSlash(m.Path))
			if _, err := os.Stat(full); err != nil {
				row["error"] = "服务器本地也没有这份文件"
			} else {
				row["local"] = "在"
			}
		}
		out = append(out, row)
	}
	ok(w, map[string]interface{}{
		"items": out,
		"tip":   fmt.Sprintf("列出了最近 %d 份附件在存储那边的真实状态", len(out)),
	})
}