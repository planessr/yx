package main

// 附件大小上限：后台可改，改完立即生效，不用重启。
// 后台不填就用默认值（图片 20MB、视频 50MB、语音 8MB、文件 20MB）。

import (
	"encoding/json"
	"fmt"
	"net/http"
	"strconv"
	"strings"
)

var uploadLimitDefaults = map[string]int64{
	"image": 20,
	"video": 50,
	"audio": 8,
	"file":  20,
}

var uploadLimitNames = map[string]string{
	"image": "图片",
	"video": "视频",
	"audio": "语音",
	"file":  "文件",
}

func limitKey(kind string) string { return "limit_" + kind + "_mb" }

// 这个类型允许多大（字节）
func (s *Store) UploadLimitBytes(kind string) int64 {
	mb := uploadLimitDefaults[kind]
	if s != nil {
		if v := strings.TrimSpace(s.SettingGet(limitKey(kind), "")); v != "" {
			if n, err := strconv.Atoi(v); err == nil && n > 0 && n <= 2048 {
				mb = int64(n)
			}
		}
	}
	return mb << 20
}

// 后台展示用：每一种都换算成 MB
func (s *Store) UploadLimits() map[string]int64 {
	out := map[string]int64{}
	for k, d := range uploadLimitDefaults {
		mb := d
		if v := strings.TrimSpace(s.SettingGet(limitKey(k), "")); v != "" {
			if n, err := strconv.Atoi(v); err == nil && n > 0 && n <= 2048 {
				mb = int64(n)
			}
		}
		out[k] = mb
	}
	return out
}

// 超限时给一句人话，数字按后台设置来说
func limitMessage(kind string, mb int64) string {
	switch kind {
	case "video":
		return fmt.Sprintf("视频不能超过 %dMB", mb)
	case "audio":
		return "语音太长"
	case "file":
		return fmt.Sprintf("文件不能超过 %dMB", mb)
	default:
		return fmt.Sprintf("图片不能超过 %dMB", mb)
	}
}

func (s *Server) handleAdminGetLimits(w http.ResponseWriter, r *http.Request) {
	ok(w, s.store.UploadLimits())
}

func (s *Server) handleAdminSetLimits(w http.ResponseWriter, r *http.Request) {
	var req map[string]json.Number
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		fail(w, 400, "参数不对")
		return
	}
	for k, v := range req {
		if _, ok2 := uploadLimitDefaults[k]; !ok2 {
			continue
		}
		n, err := v.Int64()
		if err != nil || n <= 0 || n > 2048 {
			fail(w, 400, "每一项填 1 到 2048 之间的整数（单位 MB）")
			return
		}
		if err := s.store.SettingSet(limitKey(k), strconv.FormatInt(n, 10)); err != nil {
			fail(w, 500, "保存失败")
			return
		}
	}
	ok(w, s.store.UploadLimits())
}

// 记录里的 kind 可能带别的写法，统一成四档
func normKind(k string) string {
	switch strings.TrimSpace(k) {
	case "image", "video", "audio", "file":
		return k
	case "":
		return "file"
	}
	return "file"
}
