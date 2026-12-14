package main

import (
	"database/sql"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// 中转文件的存活参数。原图、原视频、文件默认长期保留，
// 什么时候清由后台的自动清理 / 手动清理说了算，不再内置定时器偷偷删。
// 确实想恢复"到点就删"的老行为，把 MEDIA_AUTO_CLEAN 设成 1。
var (
	mediaAutoClean = false              // 自动清理默认关
	mediaGrace     = 7 * 24 * time.Hour // 投递完成后 7 天删（仅开着时有效）
	mediaTTL       = 7 * 24 * time.Hour // 没人领也是 7 天删（仅开着时有效）
	cleanTicks     = 30 * time.Second   // 清理扫描间隔
)

// 一条待中转的文件记录
type MediaFile struct {
	ID          int64
	Path        string // 本地相对路径，或对象存储里的键
	Storage     string // local / cos
	Kind        string // image / video
	Name        string // 用户传上来的原始文件名，老数据可能是空的
	Role        string // thumb 表示缩略图，永不按 7 天清
	Size        int64
	UploaderID  int64
	ChatID      int64
	MessageID   int64
	CreatedAt   int64
	DeliveredAt int64
	DeletedAt   int64
}

func (s *Store) mediaMigrate() error {
	_, err := s.db.Exec(`CREATE TABLE IF NOT EXISTS media_files(
		id INTEGER PRIMARY KEY AUTOINCREMENT,
		path TEXT NOT NULL,
		kind TEXT NOT NULL,
		size INTEGER NOT NULL DEFAULT 0,
		uploader_id INTEGER NOT NULL,
		chat_id INTEGER NOT NULL DEFAULT 0,
		message_id INTEGER NOT NULL DEFAULT 0,
		created_at INTEGER NOT NULL,
		delivered_at INTEGER NOT NULL DEFAULT 0,
		deleted_at INTEGER NOT NULL DEFAULT 0,
		storage TEXT NOT NULL DEFAULT 'local'
	)`)
	if err != nil {
		return err
	}
	// 老库没有 storage 列，补上
	_, _ = s.db.Exec(`ALTER TABLE media_files ADD COLUMN storage TEXT NOT NULL DEFAULT 'local'`)
	// 老库没有 name 列，补上（老文件没有原名，只能靠扩展名判断类型）
	_, _ = s.db.Exec(`ALTER TABLE media_files ADD COLUMN name TEXT NOT NULL DEFAULT ''`)
	// 老库没有 name 列，补上。老文件当时没记名字，只能一直是空
	_, _ = s.db.Exec(`ALTER TABLE media_files ADD COLUMN name TEXT NOT NULL DEFAULT ''`)
	// 缩略图表记：thumb 的小图不参与过期清理
	_, _ = s.db.Exec(`ALTER TABLE media_files ADD COLUMN role TEXT NOT NULL DEFAULT ''`)
	_, err = s.db.Exec(`CREATE INDEX IF NOT EXISTS idx_media_created ON media_files(created_at)`)
	return err
}

// 上传完成后先占个位，此时还不知道属于哪个会话
func (s *Store) CreateMediaFile(path, storage, kind string, size, uploaderID int64, role ...string) (int64, error) {
	if storage == "" {
		storage = "local"
	}
	r := ""
	if len(role) > 0 {
		r = role[0]
	}
	res, err := s.db.Exec(`INSERT INTO media_files(path,storage,kind,size,uploader_id,role,name,created_at)
		VALUES(?,?,?,?,?,?,?,?)`, path, storage, kind, size, uploaderID, r, "", nowMS())
	if err != nil {
		return 0, err
	}
	return res.LastInsertId()
}

// 上传时记下用户原始的完整文件名，下载、展示都用它
func (s *Store) SetMediaFileName(id int64, name string) {
	name = strings.TrimSpace(name)
	if name == "" || id <= 0 {
		return
	}
	// 按字符截断，别把中文切成半个
	if r := []rune(name); len(r) > 120 {
		name = string(r[:120])
	}
	_, _ = s.db.Exec(`UPDATE media_files SET name=? WHERE id=?`, name, id)
}

// GET /api/v1/media/{id}/meta
// 气泡上要显示「这是什么文件、叫什么、多大」，不用真把文件拉下来
func (s *Server) handleMediaMeta(w http.ResponseWriter, r *http.Request, me int64) {
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil || id <= 0 {
		fail(w, 400, "参数不对")
		return
	}
	m, err := s.store.GetMediaFile(id)
	if err != nil {
		fail(w, 404, "文件不存在")
		return
	}
	if m.DeletedAt != 0 {
		fail(w, 410, "文件已被清理")
		return
	}
	if m.UploaderID != me && (m.ChatID == 0 || !s.store.IsMember(m.ChatID, me)) {
		fail(w, 403, "无权访问这个文件")
		return
	}
	ext := strings.ToLower(filepath.Ext(m.Path))
	ok(w, map[string]interface{}{
		"id":   m.ID,
		"kind": m.Kind,
		"ext":  ext,
		"name": m.Name,
		"size": m.Size,
	})
}

// 发消息时把文件和会话绑起来
func (s *Store) BindMediaFile(id, chatID, messageID, uploaderID int64) error {
	res, err := s.db.Exec(`UPDATE media_files SET chat_id=?, message_id=?
		WHERE id=? AND uploader_id=? AND deleted_at=0`, chatID, messageID, id, uploaderID)
	if err != nil {
		return err
	}
	n, _ := res.RowsAffected()
	if n == 0 {
		return errors.New("文件不存在或不属于你")
	}
	return nil
}

// 按存储位置列出附件：迁移脚本用它找出还留在本机磁盘上的那些
func (s *Store) MediaByStorage(st string) ([]*MediaFile, error) {
	rows, err := s.db.Query(`SELECT id,path,storage,kind,size,uploader_id,chat_id,
		message_id,created_at,delivered_at,deleted_at,COALESCE(role,'') FROM media_files
		WHERE storage=? AND deleted_at=0 ORDER BY id`, st)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []*MediaFile
	for rows.Next() {
		m := &MediaFile{}
		if err := rows.Scan(&m.ID, &m.Path, &m.Storage, &m.Kind, &m.Size, &m.UploaderID,
			&m.ChatID, &m.MessageID, &m.CreatedAt, &m.DeliveredAt, &m.DeletedAt, &m.Role); err != nil {
			return nil, err
		}
		out = append(out, m)
	}
	return out, rows.Err()
}

// 附件已经搬到对象存储，把记录里的存储位置改过来
func (s *Store) SetMediaStorage(id int64, st string) error {
	_, err := s.db.Exec(`UPDATE media_files SET storage=? WHERE id=?`, st, id)
	return err
}

func (s *Store) GetMediaFile(id int64) (*MediaFile, error) {
	m := &MediaFile{}
	err := s.db.QueryRow(`SELECT id,path,storage,kind,size,uploader_id,chat_id,message_id,created_at,delivered_at,deleted_at,COALESCE(role,''),COALESCE(name,'')
		FROM media_files WHERE id=?`, id).
		Scan(&m.ID, &m.Path, &m.Storage, &m.Kind, &m.Size, &m.UploaderID, &m.ChatID, &m.MessageID,
			&m.CreatedAt, &m.DeliveredAt, &m.DeletedAt, &m.Role, &m.Name)
	if err != nil {
		return nil, err
	}
	return m, nil
}



// 复制一条附件记录到新会话/新消息，磁盘上不重复保存
func (s *Store) CloneMediaFile(src *MediaFile, chatID, messageID, uploaderID int64) (int64, error) {
	res, err := s.db.Exec(`INSERT INTO media_files(path,storage,kind,size,uploader_id,role,name,chat_id,message_id,created_at)
		VALUES(?,?,?,?,?,?,?,?,?,?)`, src.Path, src.Storage, src.Kind, src.Size, uploaderID,
		"", src.Name, chatID, messageID, nowMS())
	if err != nil {
		return 0, err
	}
	return res.LastInsertId()
}

// 接收方下载完调用。只有非上传者才算"对方已收到"
func (s *Store) AckMediaFile(id, userID int64) error {
	_, err := s.db.Exec(`UPDATE media_files SET delivered_at=?
		WHERE id=? AND uploader_id<>? AND delivered_at=0 AND deleted_at=0`,
		nowMS(), id, userID)
	return err
}

// 找出一批该删的记录：已投递过了等待期，或长期没人领
func (s *Store) ExpiredMediaFiles(graceMS, ttlMS int64) ([]*MediaFile, error) {
	now := nowMS()
	rows, err := s.db.Query(`SELECT id,path,storage,kind,size,uploader_id,chat_id,message_id,created_at,delivered_at,deleted_at,COALESCE(role,'')
		FROM media_files
		WHERE deleted_at=0
		AND COALESCE(role,'')<>'thumb'
		AND path NOT IN (SELECT avatar FROM users WHERE avatar <> '')
		AND (
			(delivered_at>0 AND delivered_at < ?) OR
			(delivered_at=0 AND created_at < ?)
		) LIMIT 200`, now-graceMS, now-ttlMS)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []*MediaFile
	for rows.Next() {
		m := &MediaFile{}
		if err := rows.Scan(&m.ID, &m.Path, &m.Storage, &m.Kind, &m.Size, &m.UploaderID, &m.ChatID,
			&m.MessageID, &m.CreatedAt, &m.DeliveredAt, &m.DeletedAt, &m.Role); err != nil {
			continue
		}
		out = append(out, m)
	}
	return out, nil
}

func (s *Store) MarkMediaDeleted(id int64) {
	_, _ = s.db.Exec(`UPDATE media_files SET deleted_at=? WHERE id=?`, nowMS(), id)
}

// 删掉磁盘上的文件，同时记一笔。
// 返回 true 表示这个文件确实没了（删成功或者本来就不存在），
// 调用方只有拿到 true 才应该把 media_files 里那条记录删掉。
func (s *Server) removeMediaFile(m *MediaFile) bool {
	if m.Storage == "cos" || m.Storage == "s3" {
		return s.removeCosObject(m)
	}
	full := filepath.Join(s.uploadDir, filepath.FromSlash(m.Path))
	if err := os.Remove(full); err != nil && !os.IsNotExist(err) {
		log.Printf("[清理] 删除文件失败 %s：%v", m.Path, err)
		return false
	}
	s.store.MarkMediaDeleted(m.ID)
	return true
}

// 删掉对象存储里的对象。失败一律返回 false，让上层保留记录下次再试，
// 否则会出现「记录没了、桶里还占着」的孤儿文件。
func (s *Server) removeCosObject(m *MediaFile) bool {
	st := storeByKind(m.Storage)
	if st == nil {
		log.Printf("[清理] 存储 %s 未启用，暂不删除 %s", m.Storage, m.Path)
		return false
	}
	req, err := http.NewRequest("DELETE", st.DeleteURL(m.Path), nil)
	if err != nil {
		log.Printf("[清理] 构造删除请求失败：%v", err)
		return false
	}
	client := &http.Client{Timeout: 20 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		log.Printf("[清理] 删除对象失败 %s：%v", m.Path, err)
		return false
	}
	resp.Body.Close()
	if resp.StatusCode >= 300 && resp.StatusCode != 404 {
		log.Printf("[清理] 删除对象返回 %d：%s", resp.StatusCode, m.Path)
		return false
	}
	s.store.MarkMediaDeleted(m.ID)
	return true
}

// 后台清理：把已经送到对方手里、以及没人要的文件清掉
func (s *Server) startMediaCleaner() {
	go func() {
		for {
			time.Sleep(cleanTicks)
			files, err := s.store.ExpiredMediaFiles(int64(mediaGrace/time.Millisecond), int64(mediaTTL/time.Millisecond))
			if err != nil {
				log.Printf("[清理] 查询待删文件失败：%v", err)
				continue
			}
			for _, m := range files {
				s.removeMediaFile(m)
			}
			if len(files) > 0 {
				log.Printf("[清理] 本轮删除 %d 个中转文件", len(files))
			}
		}
	}()
}

// 下载中转文件：GET /api/v1/media/{id}
// 只有会话双方能拿，别人拿到 id 也下不了
func (s *Server) handleGetMedia(w http.ResponseWriter, r *http.Request, me int64) {
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil || id <= 0 {
		fail(w, 400, "参数不对")
		return
	}
	m, err := s.store.GetMediaFile(id)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			fail(w, 404, "文件不存在")
			return
		}
		fail(w, 500, "查询失败")
		return
	}
	if m.DeletedAt != 0 {
		fail(w, 410, "文件已被清理")
		return
	}
	// 上传者本人随时能拿；其他人必须在这个会话里。
	// 「萤讯团队」公告频道里的附件是对所有人公开的，老库升级上来的账号
	// 可能没进成员表，这里单独放行，不然公告里的安装包谁都下不了。
	if m.UploaderID != me {
		if m.ChatID == 0 {
			fail(w, 403, "无权访问这个文件")
			return
		}
		if !s.store.IsMember(m.ChatID, me) && !s.store.IsBroadcastChat(m.ChatID) {
			fail(w, 403, "无权访问这个文件")
			return
		}
	}

	// 放在对象存储上的附件：
	// 客户端点名 direct=1 时给它预签名地址自己跳过去——手机自己的网络通常
	// 能连对象存储，服务器机房不一定能出网，硬转发反而会 502。
	// 不给这个参数时仍由服务端转发，给老客户端和命令行探针兜底。
	if m.Storage == "cos" || m.Storage == "s3" {
		if st := storeByKind(m.Storage); st != nil {
			// 一律 302 让客户端自己去对象存储取：下载流量不能占服务器带宽
			http.Redirect(w, r, st.DownloadURL(m.Path, 30*time.Minute), http.StatusFound)
			return
		}
		// 那个桶停用了，只剩服务器能试一把（属于异常兜底，不是常态）
		s.relayObjectMedia(w, r, m)
		return
	}

	full := filepath.Join(s.uploadDir, filepath.FromSlash(m.Path))
	f, err := os.Open(full)
	if err != nil {
		fail(w, 410, "文件已被清理")
		return
	}
	defer f.Close()
	fi, err := f.Stat()
	if err != nil || fi.IsDir() {
		fail(w, 410, "文件已被清理")
		return
	}

	w.Header().Set("Content-Type", contentTypeOf(m.Path))
	w.Header().Set("X-Content-Type-Options", "nosniff")
	if m.Name != "" {
		w.Header().Set("X-File-Name", url.PathEscape(m.Name))
	}
	// 中转文件只此一份，不让中间层缓存
	w.Header().Set("Cache-Control", "no-store")
	http.ServeContent(w, r, filepath.Base(m.Path), fi.ModTime(), f)
}

// 接收方确认下载完成：POST /api/v1/media/{id}/ack
func (s *Server) handleAckMedia(w http.ResponseWriter, r *http.Request, me int64) {
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil || id <= 0 {
		fail(w, 400, "参数不对")
		return
	}
	m, err := s.store.GetMediaFile(id)
	if err != nil {
		fail(w, 404, "文件不存在")
		return
	}
	if m.UploaderID != me && (m.ChatID == 0 || !s.store.IsMember(m.ChatID, me)) {
		fail(w, 403, "无权操作这个文件")
		return
	}
	if err := s.store.AckMediaFile(id, me); err != nil {
		fail(w, 500, "标记失败")
		return
	}
	// 自动清理关着的时候回 0，表示长期保留；开着才回真实倒计时
	deletedIn := 0
	if mediaAutoClean {
		deletedIn = int(mediaGrace / time.Second)
	}
	ok(w, map[string]interface{}{"deleted_in": deletedIn})
}

func contentTypeOf(name string) string {
	low := strings.ToLower(name)
	// 安装包在桶里存成 xxx.apk.zip，交给手机时仍是安装包
	if strings.HasSuffix(low, ".apk.zip") {
		return "application/vnd.android.package-archive"
	}
	if strings.HasSuffix(low, ".ipa.zip") {
		return "application/octet-stream"
	}
	// 分享直链给的是还原后的原名，这里也要认得
	if strings.HasSuffix(low, ".apk") {
		return "application/vnd.android.package-archive"
	}
	if strings.HasSuffix(low, ".ipa") {
		return "application/octet-stream"
	}
	switch strings.ToLower(filepath.Ext(name)) {
	case ".jpg", ".jpeg":
		return "image/jpeg"
	case ".png":
		return "image/png"
	case ".gif":
		return "image/gif"
	case ".webp":
		return "image/webp"
	case ".heic":
		return "image/heic"
	case ".mp4":
		return "video/mp4"
	case ".mov":
		return "video/quicktime"
	case ".m4v":
		return "video/x-m4v"
	case ".webm":
		return "video/webm"
	case ".3gp":
		return "video/3gpp"
	}
	return "application/octet-stream"
}

// 统计用：还有多少个中转文件占着地方
func (s *Store) MediaStats() (count int64, bytes int64) {
	_ = s.db.QueryRow(`SELECT COUNT(*), COALESCE(SUM(size),0) FROM media_files WHERE deleted_at=0`).
		Scan(&count, &bytes)
	return
}

func (m *MediaFile) String() string {
	return fmt.Sprintf("media#%d", m.ID)
}

// 把对象存储里的文件转发给客户端。
// 支持 Range，断点续传和播放器拖动都能用；Content-Length 原样带出去，
// 客户端才能算出真实进度。
func (s *Server) relayObjectMedia(w http.ResponseWriter, r *http.Request, m *MediaFile) {
	st := storeByKind(m.Storage)
	if st == nil {
		fail(w, 410, "文件已过期")
		return
	}
	req, err := http.NewRequestWithContext(r.Context(), http.MethodGet,
		st.DownloadURL(m.Path, 30*time.Minute), nil)
	if err != nil {
		fail(w, 500, "生成下载地址失败")
		return
	}
	if rg := r.Header.Get("Range"); rg != "" {
		req.Header.Set("Range", rg)
	}
	resp, err := (&http.Client{Timeout: 10 * time.Minute}).Do(req)
	if err != nil {
		log.Printf("[附件] 取对象存储失败 #%d：%v", m.ID, err)
		fail(w, 502, "从存储端取文件失败")
		return
	}
	defer resp.Body.Close()
	if resp.StatusCode == http.StatusNotFound {
		fail(w, 410, "文件已被清理")
		return
	}
	if resp.StatusCode >= 300 && resp.StatusCode != http.StatusPartialContent {
		// 把上游状态和一小段返回体贴进日志，排查时不用再猜
		head, _ := io.ReadAll(io.LimitReader(resp.Body, 300))
		log.Printf("[附件] 对象存储返回 %d #%d %s：%s", resp.StatusCode, m.ID,
			m.Path, strings.TrimSpace(string(head)))
		switch resp.StatusCode {
		case 403, 404:
			// 对象存储认不出这份文件了：密钥轮换过、链接过期、桶权限改过都可能。
			// 这种文件确实救不回来，统一按「已过期」回，客户端直接提示重发。
			fail(w, 410, "文件已过期")
		default:
			fail(w, 502, fmt.Sprintf("存储端返回 %d，稍后再试", resp.StatusCode))
		}
		return
	}

	w.Header().Set("Content-Type", contentTypeOf(m.Path))
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Cache-Control", "no-store")
	if m.Name != "" {
		w.Header().Set("X-File-Name", url.PathEscape(m.Name))
	}
	if cl := resp.Header.Get("Content-Length"); cl != "" {
		w.Header().Set("Content-Length", cl)
	}
	if cr := resp.Header.Get("Content-Range"); cr != "" {
		w.Header().Set("Content-Range", cr)
	}
	if ar := resp.Header.Get("Accept-Ranges"); ar != "" {
		w.Header().Set("Accept-Ranges", ar)
	}
	w.WriteHeader(resp.StatusCode)
	if _, err := io.Copy(w, resp.Body); err != nil {
		log.Printf("[附件] 转发中断 #%d：%v", m.ID, err)
	}
}
