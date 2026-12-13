package main

import (
	"encoding/json"
	"log"
	"net/http"
	"sort"
	"strings"
)

// maxListPages 单次扫描最多翻多少页，每页 500 条，够挡住异常巨大的桶
const maxListPages = 40

// 对象前缀，统一带尾部斜杠，避免 media/ 误伤 mediaXxx/
func orphanPrefix() string {
	p := strings.Trim(storagePrefix(), "/")
	if p == "" {
		return ""
	}
	return p + "/"
}

// 扫桶：找出桶里存在、但数据库里没有任何记录引用的对象。
// 这种文件不会再有代码去删它，只能靠这里捞出来。
func (s *Server) handleAdminScanOrphans(w http.ResponseWriter, r *http.Request) {
	if obj == nil || !obj.IsOn() {
		fail(w, 400, "当前没有启用对象存储，桶里没有东西可查")
		return
	}
	prefix := orphanPrefix()
	known, err := s.store.AllMediaPaths()
	if err != nil {
		fail(w, 500, "读取附件记录失败")
		return
	}

	var items []ObjItem
	orphanCount := 0
	var orphanBytes int64
	scanned := 0
	marker := ""
	truncated := false

	for page := 0; page < maxListPages; page++ {
		list, next, err := obj.List(prefix, marker, 500)
		if err != nil {
			fail(w, 500, "读桶失败："+err.Error())
			return
		}
		for _, it := range list {
			scanned++
			if strings.HasSuffix(it.Key, "/") {
				continue
			}
			if _, ok := known[it.Key]; ok {
				continue
			}
			orphanCount++
			orphanBytes += it.Size
			if len(items) < 300 {
				items = append(items, it)
			}
		}
		if next == "" || next == marker {
			break
		}
		marker = next
		if page == maxListPages-1 {
			truncated = true
		}
	}
	sort.Slice(items, func(i, j int) bool { return items[i].Modified.After(items[j].Modified) })

	log.Printf("[孤儿] 扫描完成：共 %d 个对象，发现 %d 个无人认领，合计 %d 字节", scanned, orphanCount, orphanBytes)
	ok(w, map[string]interface{}{
		"scanned":      scanned,
		"orphan_count": orphanCount,
		"orphan_bytes": orphanBytes,
		"prefix":       prefix,
		"truncated":    truncated,
		"items":        items,
	})
}

// 删掉指定的孤儿对象。只允许删当前存储前缀下的，防止路径被构造越界
func (s *Server) handleAdminPurgeOrphans(w http.ResponseWriter, r *http.Request) {
	if obj == nil || !obj.IsOn() {
		fail(w, 400, "当前没有启用对象存储")
		return
	}
	var req struct {
		Keys []string `json:"keys"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil || len(req.Keys) == 0 {
		fail(w, 400, "没有指定要删的对象")
		return
	}
	prefix := orphanPrefix()
	deleted, failed := 0, 0
	for _, k := range req.Keys {
		if prefix != "" && !strings.HasPrefix(k, prefix) {
			failed++
			continue
		}
		if strings.Contains(k, "..") {
			failed++
			continue
		}
		if s.removeCosObject(&MediaFile{Path: k}) {
			deleted++
		} else {
			failed++
		}
	}
	if deleted > 0 {
		log.Printf("[孤儿] 已删除 %d 个无人认领的对象，失败 %d 个", deleted, failed)
		s.store.AddCleanupLog("manual", "media:orphan", 0, 0, int64(deleted), 0)
	}
	ok(w, map[string]interface{}{
		"deleted": deleted,
		"failed":  failed,
	})
}
