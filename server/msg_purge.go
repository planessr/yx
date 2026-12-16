package main

import (
	"encoding/json"
	"log"
	"net/http"
	"strconv"
	"time"
)

// 消息删除：按某一天、按多少天前、全部。
// 文字和附件一起删 —— 数据库记录、磁盘文件、对象存储里的对象，一个不留。

// 用户在国内，日期一律按北京时间算，免得服务器跑在 UTC 上差 8 小时
var cstZone = time.FixedZone("CST", 8*3600)

// 删掉一个时间区间里的全部消息与附件。[from, to)
func (s *Server) purgeTimeRange(from, to int64) map[string]interface{} {
	_ = s.store.Checkpoint()
	before := s.store.DBSize()

	// 附件按自己的创建时间扫，比顺着消息找更全（有些图传了没发出去）
	rows, err := s.store.db.Query(`SELECT id,path,storage,kind,size,uploader_id,chat_id,message_id,
		created_at,delivered_at,deleted_at FROM media_files
		WHERE deleted_at=0 AND created_at >= ? AND created_at < ?`, from, to)
	if err != nil {
		return map[string]interface{}{"ok": false, "error": err.Error()}
	}
	files, _ := scanMediaFiles(rows)
	rows.Close()

	// 头像也是 media_files 里的一条记录（上传头像时写进去的，没有挂消息、
	// 没有 chat_id），按时间段一扫就会把它当附件删掉 —— 「删除全部」尤其致命。
	// 消息怎么删都行，头像不动。
	avatars, _ := s.store.AvatarPaths()

	deletedFiles := 0
	for _, f := range files {
		if _, isAvatar := avatars[f.Path]; isAvatar {
			continue
		}
		s.removeMediaFile(f)
		// 对象存储或磁盘都可能失败，这里按记录清掉，避免越攒越多
		_, _ = s.store.db.Exec(`DELETE FROM media_files WHERE id=?`, f.ID)
		deletedFiles++
	}

	res, err := s.store.db.Exec(`DELETE FROM messages WHERE created_at >= ? AND created_at < ?`, from, to)
	if err != nil {
		return map[string]interface{}{"ok": false, "error": err.Error()}
	}
	msgs, _ := res.RowsAffected()

	// 顺带清掉没消息的空会话，并把剩下的会话时间修正
	chats, _ := s.store.DeleteEmptyChats()
	_, _ = s.store.db.Exec(`UPDATE chats SET updated_at = COALESCE(
		(SELECT MAX(m.created_at) FROM messages m WHERE m.chat_id = chats.id), updated_at)`)

	after := s.store.Compact()
	freed := before - after
	if freed < 0 {
		freed = 0
	}

	log.Printf("[删除] %s ~ %s：消息 %d 条、附件 %d 个、空会话 %d 个，释放 %d 字节",
		time.UnixMilli(from).In(cstZone).Format("01-02 15:04"),
		time.UnixMilli(to).In(cstZone).Format("01-02 15:04"),
		msgs, deletedFiles, chats, freed)

	return map[string]interface{}{
		"deleted_messages": msgs,
		"deleted_files":    deletedFiles,
		"deleted_chats":    chats,
		"freed_bytes":      freed,
		"db_bytes":         after,
	}
}

// POST /admin/api/messages/purge
// {mode:"day", date:"2026-12-13"}  删那一天
// {mode:"before", days:30}         删 30 天以前
// {mode:"all"}                     全删
func (s *Server) handleAdminPurgeMessages(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Mode   string `json:"mode"`
		Date   string `json:"date"`
		Days   int    `json:"days"`
		Vacuum bool   `json:"vacuum"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		fail(w, 400, "参数不对")
		return
	}

	now := time.Now()
	var from, to int64
	var scope string

	switch req.Mode {
	case "day":
		if req.Date == "" {
			fail(w, 400, "请选择日期")
			return
		}
		t, err := time.ParseInLocation("2006-01-02", req.Date, cstZone)
		if err != nil {
			fail(w, 400, "日期格式不对")
			return
		}
		from = t.UnixMilli()
		to = t.AddDate(0, 0, 1).UnixMilli()
		scope = "day:" + req.Date
	case "before":
		if req.Days < 1 || req.Days > 36500 {
			fail(w, 400, "天数要在 1 到 36500 之间")
			return
		}
		from = 0
		to = now.AddDate(0, 0, -req.Days).UnixMilli()
		scope = "before:" + strconv.Itoa(req.Days) + "d"
	case "all":
		from = 0
		to = now.UnixMilli() + 86400000
		scope = "all"
	default:
		fail(w, 400, "mode 只能是 day / before / all")
		return
	}

	res := s.purgeTimeRange(from, to)
	if e, ok := res["ok"].(bool); ok && !e {
		fail(w, 500, "删除失败："+toString(res["error"]))
		return
	}
	s.store.AddCleanupLog("manual", "purge:"+scope, 0,
		toInt64(res["deleted_messages"]), toInt64(res["deleted_chats"]), toInt64(res["freed_bytes"]))
	ok(w, res)
}

func toString(v interface{}) string {
	if s, ok := v.(string); ok {
		return s
	}
	return "未知错误"
}

func toInt64(v interface{}) int64 {
	switch n := v.(type) {
	case int64:
		return n
	case int:
		return int64(n)
	case int32:
		return int64(n)
	default:
		return 0
	}
}
