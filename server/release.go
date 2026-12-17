package main

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

// 后台托管发布。
//
// 之前更新包全靠 GitHub + 一堆国内加速源，时通时不通，用户那边永远是 0%。
// 现在管理员在后台把 apk 直接传到这台服务器，客户端检查更新和下载都只跟
// 服务器打交道，一条内网直连的线路，快而且稳定。

const relApkName = "yingxun.apk"

// 25MB 的包留足余量
const maxApkBytes = 300 << 20

func (s *Server) releaseDir() string {
	return filepath.Join("data", "release")
}

func (s *Server) releaseApkPath() string {
	return filepath.Join(s.releaseDir(), relApkName)
}

// 后台发布出去的版本信息
type hostedRelease struct {
	Version string   `json:"version"`
	Date    string   `json:"date"`
	Notes   []string `json:"notes"`
	Size    int64    `json:"size"`
	Apk     string   `json:"apk"`
	Sha     string   `json:"sha"`
	// 对象存储里的对象名，空了就说明只在本机
	Key string `json:"key"`
}

// 服务器上真正有一份能发的包，才认这个版本
func (s *Server) hostedRelease() *hostedRelease {
	v := strings.TrimSpace(s.store.GetSetting("release_version"))
	if v == "" {
		return nil
	}
	st, err := os.Stat(s.releaseApkPath())
	if err != nil || st.IsDir() || st.Size() < 1024*1024 {
		return nil
	}
	return &hostedRelease{
		Version: v,
		Date:    s.store.GetSetting("release_date"),
		Notes:   splitNotes(s.store.GetSetting("release_notes")),
		Size:    st.Size(),
		Apk:     relApkName,
		Sha:     s.store.GetSetting("release_sha"),
		Key:     s.store.GetSetting("release_key"),
	}
}

func splitNotes(raw string) []string {
	out := []string{}
	for _, l := range strings.Split(strings.ReplaceAll(raw, "\r", ""), "\n") {
		v := strings.TrimSpace(l)
		if v != "" {
			out = append(out, v)
		}
	}
	return out
}

// GET /admin/api/release
func (s *Server) handleAdminGetRelease(w http.ResponseWriter, r *http.Request) {
	ok(w, map[string]interface{}{
		"release": s.hostedRelease(),
		"mirrors": s.store.GetSetting("update_mirrors"),
		"builtin": ghMirrors,
		"github":  s.store.GetSetting("release_version") == "",
		// 自动检查的状态，后台直接显示
		"auto_off":    s.store.GetSetting("release_auto_off") == "1",
		"auto_hours":  s.autoCheckHours(),
		"last_check":  s.store.GetSetting("release_last_check"),
		"last_note":   s.store.GetSetting("release_last_note"),
		"apk_storage": apkObj != nil && apkObj.IsOn(),
	})
}

// POST /admin/api/release/upload  表单：file / version / notes
func (s *Server) handleAdminReleaseUpload(w http.ResponseWriter, r *http.Request) {
	r.Body = http.MaxBytesReader(w, r.Body, maxApkBytes)
	if err := r.ParseMultipartForm(16 << 20); err != nil {
		fail(w, 400, "上传失败："+err.Error())
		return
	}
	file, _, err := r.FormFile("file")
	if err != nil {
		fail(w, 400, "没有选到安装包")
		return
	}
	defer file.Close()

	version := strings.TrimSpace(r.FormValue("version"))
	if version == "" {
		version = time.Now().Format("0102-1504")
	}
	notes := r.FormValue("notes")

	if err := os.MkdirAll(s.releaseDir(), 0o755); err != nil {
		fail(w, 500, "建目录失败")
		return
	}

	tmp := s.releaseApkPath() + ".part"
	f, err := os.Create(tmp)
	if err != nil {
		fail(w, 500, "写文件失败")
		return
	}
	h := sha256.New()
	n, err := io.Copy(io.MultiWriter(f, h), file)
	closeErr := f.Close()
	if err == nil {
		err = closeErr
	}
	if err != nil {
		_ = os.Remove(tmp)
		fail(w, 500, "保存失败："+err.Error())
		return
	}
	if n < 1024*1024 {
		_ = os.Remove(tmp)
		fail(w, 400, "文件太小，看起来不是安装包")
		return
	}
	if err := os.Rename(tmp, s.releaseApkPath()); err != nil {
		_ = os.Remove(tmp)
		fail(w, 500, "替换旧包失败")
		return
	}

	sha := hex.EncodeToString(h.Sum(nil))[:16]

	// 顺手推到对象存储，之后手机就从 CDN 拉，不再占本机带宽
	key := ""
	if apkObj != nil && apkObj.IsOn() {
		k, err := s.pushApkToObjectStore(s.releaseApkPath(), version)
		if err != nil {
			log.Printf("[发布] 推对象存储失败，改为服务器直发：%v", err)
		} else {
			key = k
		}
	}

	s.saveRelease(version, notes, sha, key, n)
	ok(w, map[string]interface{}{
		"version": version, "size": n, "sha": sha, "key": key,
	})
}

// POST /admin/api/release/meta  只改版本号和说明，不换包
func (s *Server) handleAdminReleaseMeta(w http.ResponseWriter, r *http.Request) {
	if s.hostedRelease() == nil {
		fail(w, 400, "还没有上传安装包")
		return
	}
	var req struct {
		Version string `json:"version"`
		Notes   string `json:"notes"`
	}
	if err := decode(r, &req); err != nil {
		fail(w, 400, "请求格式错误")
		return
	}
	v := strings.TrimSpace(req.Version)
	if v == "" {
		fail(w, 400, "版本号不能为空")
		return
	}
	s.store.SetSetting("release_version", v)
	s.store.SetSetting("release_notes", req.Notes)
	s.store.SetSetting("release_date", time.Now().Format("2006-01-02 15:04"))
	s.appendReleaseHistory(releaseHistoryItem{
		Version: v,
		Notes:   splitNotes(req.Notes),
		Sha:     s.store.GetSetting("release_sha"),
	})

	manifestMu.Lock()
	manifestCache = nil
	manifestFetched = timeZero()
	manifestMu.Unlock()

	ok(w, map[string]interface{}{"version": v})
}

// POST /admin/api/release/clear  撤掉托管发布，回退到 GitHub 那条路
func (s *Server) handleAdminReleaseClear(w http.ResponseWriter, r *http.Request) {
	_ = os.Remove(s.releaseApkPath())
	for _, k := range []string{"release_version", "release_notes", "release_date", "release_sha", "release_key"} {
		s.store.SetSetting(k, "")
	}
	manifestMu.Lock()
	manifestCache = nil
	manifestFetched = timeZero()
	manifestMu.Unlock()
	log.Printf("[发布] 已撤销托管发布，回退 GitHub 源")
	ok(w, map[string]interface{}{"cleared": true})
}

var (
	verMu   sync.Mutex
	verLast = map[int64]verReport{}

	// 一次只允许一个拉取任务，避免管理员连点把带宽打满
	pullMu sync.Mutex
)

var _ = pullMu

// 客户端版本上报的节流记录：同一个人同一版本，十分钟内不重复写库
type verReport struct {
	version string
	at      time.Time
}

// 把客户端带上来的版本号记进用户表，后台就能看到谁在用哪个包
func (s *Server) noteClientVersion(id int64, r *http.Request) {
	v := strings.TrimSpace(r.Header.Get("X-App-Version"))
	if v == "" || id <= 0 {
		return
	}
	osName := strings.TrimSpace(r.Header.Get("X-App-OS"))
	if osName == "" {
		osName = "android"
	}

	verMu.Lock()
	prev, seen := verLast[id]
	if seen && prev.version == v && time.Since(prev.at) < 10*time.Minute {
		verMu.Unlock()
		return
	}
	verLast[id] = verReport{version: v, at: time.Now()}
	verMu.Unlock()

	if err := s.store.SetAppVersion(id, v, osName); err != nil {
		log.Printf("[版本] 记录用户 %d 版本失败：%v", id, err)
	}
}

func (s *Server) releaseInfoText() string {
	rel := s.hostedRelease()
	if rel == nil {
		return ""
	}
	return fmt.Sprintf("%s · %.1f MB", rel.Version, float64(rel.Size)/1024/1024)
}

// ---------- 推对象存储：让手机从 CDN 拉，不占这台机器的带宽 ----------

// 安装包专用的那套对象存储。
// 和消息里图片、文件用的那套完全分开：两边桶不一样、密钥不一样，
// 各填各的，改一边不会影响另一边。
var apkObj ObjectStore

// 从数据库读取安装包存储配置并生效
func (s *Server) applyApkStorageFromSettings() {
	provider := strings.ToLower(strings.TrimSpace(s.store.GetSetting("apk_storage_provider")))

	c := &CosStorage{
		SecretID:  strings.TrimSpace(s.store.GetSetting("apk_cos_secret_id")),
		SecretKey: strings.TrimSpace(s.store.GetSetting("apk_cos_secret_key")),
		Bucket:    strings.TrimSpace(s.store.GetSetting("apk_cos_bucket")),
		Region:    strings.TrimSpace(s.store.GetSetting("apk_cos_region")),
		Prefix:    strings.Trim(defaultStr(strings.TrimSpace(s.store.GetSetting("apk_cos_prefix")), "apk"), "/"),
	}
	c.Enabled = provider == "cos" && c.SecretID != "" && c.SecretKey != "" && c.Bucket != "" && c.Region != ""

	s3 := &S3Storage{
		Endpoint:  strings.TrimRight(strings.TrimSpace(s.store.GetSetting("apk_s3_endpoint")), "/"),
		Region:    strings.TrimSpace(s.store.GetSetting("apk_s3_region")),
		Bucket:    strings.TrimSpace(s.store.GetSetting("apk_s3_bucket")),
		AccessKey: strings.TrimSpace(s.store.GetSetting("apk_s3_access_key")),
		SecretKey: strings.TrimSpace(s.store.GetSetting("apk_s3_secret_key")),
		Prefix:    strings.Trim(defaultStr(strings.TrimSpace(s.store.GetSetting("apk_s3_prefix")), "apk"), "/"),
		PathStyle: s.store.GetSetting("apk_s3_path_style") == "1",
	}
	s3.Enabled = provider == "s3" && s3.Endpoint != "" && s3.Bucket != "" &&
		s3.AccessKey != "" && s3.SecretKey != ""

	switch {
	case c.Enabled:
		apkObj = c
		log.Printf("[发布] 安装包走腾讯 COS：%s / %s", c.Bucket, c.Region)
	case s3.Enabled:
		apkObj = s3
		log.Printf("[发布] 安装包走 S3：%s / %s", s3.Endpoint, s3.Bucket)
	default:
		apkObj = nil
		log.Printf("[发布] 安装包由服务器直发")
	}
}

// 后台读配置（密钥打码）
func (s *Server) handleAdminApkStorage(w http.ResponseWriter, r *http.Request) {
	provider := strings.ToLower(strings.TrimSpace(s.store.GetSetting("apk_storage_provider")))
	if provider == "" {
		provider = "local"
	}
	cfg := map[string]interface{}{
		"provider":   provider,
		"enabled":    apkObj != nil && apkObj.IsOn(),
		"kind":       "",
		"bucket":     s.store.GetSetting("apk_cos_bucket"),
		"region":     s.store.GetSetting("apk_cos_region"),
		"secret_id":  maskTail(s.store.GetSetting("apk_cos_secret_id")),
		"has_key":    s.store.GetSetting("apk_cos_secret_key") != "",
		"endpoint":   s.store.GetSetting("apk_s3_endpoint"),
		"access_key": maskTail(s.store.GetSetting("apk_s3_access_key")),
		"has_secret": s.store.GetSetting("apk_s3_secret_key") != "",
		"s3_bucket":  s.store.GetSetting("apk_s3_bucket"),
		"s3_region":  s.store.GetSetting("apk_s3_region"),
		"s3_prefix":  s.store.GetSetting("apk_s3_prefix"),
		"path_style": s.store.GetSetting("apk_s3_path_style") == "1",
	}
	if apkObj != nil && apkObj.IsOn() {
		cfg["kind"] = apkObj.Kind()
	}
	ok(w, cfg)
}

// 后台保存配置
func (s *Server) handleAdminSetApkStorage(w http.ResponseWriter, r *http.Request) {
	var f storageForm
	if err := json.NewDecoder(r.Body).Decode(&f); err != nil {
		fail(w, 400, "参数不对")
		return
	}
	provider := strings.ToLower(strings.TrimSpace(f.Provider))
	if provider != "cos" && provider != "s3" {
		provider = "local"
	}

	// 打码或留空都表示沿用原来的密钥
	if strings.Contains(f.SecretID, "****") {
		f.SecretID = s.store.GetSetting("apk_cos_secret_id")
	}
	if strings.TrimSpace(f.SecretKey) == "" {
		f.SecretKey = s.store.GetSetting("apk_cos_secret_key")
	}
	if strings.Contains(f.AccessKey, "****") {
		f.AccessKey = s.store.GetSetting("apk_s3_access_key")
	}
	if strings.TrimSpace(f.S3Secret) == "" {
		f.S3Secret = s.store.GetSetting("apk_s3_secret_key")
	}

	pairs := map[string]string{
		"apk_storage_provider": provider,
		"apk_cos_secret_id":    strings.TrimSpace(f.SecretID),
		"apk_cos_secret_key":   strings.TrimSpace(f.SecretKey),
		"apk_cos_bucket":       strings.TrimSpace(f.Bucket),
		"apk_cos_region":       strings.TrimSpace(f.Region),
		"apk_cos_prefix":       strings.Trim(defaultStr(strings.TrimSpace(f.Prefix), "apk"), "/"),
		"apk_s3_endpoint":      strings.TrimRight(strings.TrimSpace(f.Endpoint), "/"),
		"apk_s3_access_key":    strings.TrimSpace(f.AccessKey),
		"apk_s3_secret_key":    strings.TrimSpace(f.S3Secret),
		"apk_s3_bucket":        strings.TrimSpace(f.S3Bucket),
		"apk_s3_region":        strings.TrimSpace(f.S3Region),
		"apk_s3_prefix":        strings.Trim(defaultStr(strings.TrimSpace(f.S3Prefix), "apk"), "/"),
		"apk_s3_path_style":    "0",
	}
	if f.PathStyle {
		pairs["apk_s3_path_style"] = "1"
	}
	for k, v := range pairs {
		if err := s.store.SetSetting(k, v); err != nil {
			fail(w, 500, "保存失败")
			return
		}
	}
	s.applyApkStorageFromSettings()
	ok(w, map[string]interface{}{
		"provider": provider,
		"enabled":  apkObj != nil && apkObj.IsOn(),
	})
}

// 测试这套配置能不能真写进去
func (s *Server) handleAdminTestApkStorage(w http.ResponseWriter, r *http.Request) {
	if apkObj == nil || !apkObj.IsOn() {
		fail(w, 400, "还没填完整，或者选的是服务器直发")
		return
	}
	key := "apk/.selftest"
	body := strings.NewReader("yingxun-apk-storage-test")
	req, err := http.NewRequest("PUT", apkObj.UploadURL(key, 5*time.Minute), body)
	if err != nil {
		fail(w, 500, "构造请求失败")
		return
	}
	client := &http.Client{Timeout: 25 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		fail(w, 502, "连不上对象存储："+err.Error())
		return
	}
	resp.Body.Close()
	if resp.StatusCode >= 300 {
		fail(w, 502, fmt.Sprintf("写入被拒绝，状态码 %d", resp.StatusCode))
		return
	}
	ok(w, map[string]interface{}{"key": key})
}

// 把本地的包 PUT 到对象存储，返回对象 key
func (s *Server) pushApkToObjectStore(path, version string) (string, error) {
	if apkObj == nil || !apkObj.IsOn() {
		return "", fmt.Errorf("没有配置安装包对象存储")
	}
	f, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil {
		return "", err
	}

	// 带上版本号，避免覆盖同名对象后 CDN 还在发旧包
	key := "apk/yingxun-" + version + ".apk"
	req, err := http.NewRequest("PUT", apkObj.UploadURL(key, 30*time.Minute), f)
	if err != nil {
		return "", err
	}
	req.ContentLength = st.Size()
	req.Header.Set("Content-Type", "application/vnd.android.package-archive")

	client := &http.Client{Timeout: 10 * time.Minute}
	resp, err := client.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(io.LimitReader(resp.Body, 4096))
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return "", fmt.Errorf("对象存储返回 %d：%s", resp.StatusCode, strings.TrimSpace(string(body)))
	}
	log.Printf("[发布] 已推送对象存储：%s", key)
	// 推完顺手把太老的包清掉，桶里只留最近几个，不然每发一版就多 17MB 一直堆着
	pruneOldApkObjects(key)
	return key, nil
}

// 桶里的安装包只留最近 keep 个（含当前这个），更老的删掉。
// 保守处理：列表拉不到、或者对象没带修改时间，就跳过本次清理，宁可不删。
func pruneOldApkObjects(keepKey string) {
	const keep = 3
	if apkObj == nil || !apkObj.IsOn() {
		return
	}
	var all []ObjItem
	marker := ""
	for page := 0; page < 20; page++ {
		items, next, err := apkObj.List("apk/", marker, 200)
		if err != nil {
			log.Printf("[发布] 列桶失败，这次不清理旧包：%v", err)
			return
		}
		for _, it := range items {
			if strings.HasPrefix(it.Key, "apk/") && strings.HasSuffix(it.Key, ".apk") {
				all = append(all, it)
			}
		}
		if next == "" || len(items) == 0 {
			break
		}
		marker = next
	}
	if len(all) <= keep {
		return
	}
	for _, it := range all {
		if it.Modified.IsZero() {
			log.Printf("[发布] 桶里的对象没带修改时间，为安全起见跳过一次清理")
			return
		}
	}
	sort.Slice(all, func(i, j int) bool { return all[i].Modified.After(all[j].Modified) })

	// 当前在用的那个无论如何保住，再按时间留够数量
	keepSet := map[string]bool{}
	if keepKey != "" {
		keepSet[keepKey] = true
	}
	for _, it := range all {
		if len(keepSet) >= keep {
			break
		}
		keepSet[it.Key] = true
	}

	client := &http.Client{Timeout: 30 * time.Second}
	deleted := 0
	for _, it := range all {
		if keepSet[it.Key] {
			continue
		}
		req, err := http.NewRequest("DELETE", apkObj.DeleteURL(it.Key), nil)
		if err != nil {
			continue
		}
		resp, err := client.Do(req)
		if err != nil {
			log.Printf("[发布] 删旧包失败 %s：%v", it.Key, err)
			continue
		}
		_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 2048))
		resp.Body.Close()
		if resp.StatusCode >= 200 && resp.StatusCode < 300 {
			deleted++
		} else {
			log.Printf("[发布] 删旧包返回 %d：%s", resp.StatusCode, it.Key)
		}
	}
	if deleted > 0 {
		log.Printf("[发布] 已清理 %d 个旧安装包，桶里只留最近 %d 个", deleted, keep)
	}
}

// 客户端要下包时给一个现签的地址，45 分钟够下完了
func (s *Server) releaseCDNURL() string {
	key := s.store.GetSetting("release_key")
	if key == "" || apkObj == nil || !apkObj.IsOn() {
		return ""
	}
	return apkObj.DownloadURL(key, 45*time.Minute)
}

// 版本流水的一条
type releaseHistoryItem struct {
	Version string   `json:"version"`
	Date    string   `json:"date"`
	Notes   []string `json:"notes"`
	Size    int64    `json:"size"`
	Sha     string   `json:"sha"`
}

// 每发一版往流水里压一条，客户端「版本与更新」页照着它画时间线。
// 同一个版本重复发（换了个包）就顶掉旧的，只留最新那条。
func (s *Server) appendReleaseHistory(it releaseHistoryItem) {
	if it.Version == "" {
		return
	}
	if it.Date == "" {
		it.Date = time.Now().Format("2006-01-02 15:04")
	}
	var list []releaseHistoryItem
	if raw := s.store.GetSetting("release_history"); raw != "" {
		_ = json.Unmarshal([]byte(raw), &list)
	}
	out := []releaseHistoryItem{it}
	for _, old := range list {
		if old.Version == it.Version {
			continue
		}
		out = append(out, old)
		if len(out) >= 40 {
			break
		}
	}
	if b, err := json.Marshal(out); err == nil {
		s.store.SetSetting("release_history", string(b))
	}
}

// GET /api/v1/app/history  版本历史（公开，客户端更新页直接用）
func (s *Server) handleAppHistory(w http.ResponseWriter, r *http.Request) {
	var items []releaseHistoryItem
	if raw := s.store.GetSetting("release_history"); raw != "" {
		_ = json.Unmarshal([]byte(raw), &items)
	}
	// 当前托管版本没进流水（老版本发布的）也补在第一条，页面才完整
	if rel := s.hostedRelease(); rel != nil {
		found := false
		for _, it := range items {
			if it.Version == rel.Version {
				found = true
				break
			}
		}
		if !found {
			items = append([]releaseHistoryItem{{
				Version: rel.Version,
				Date:    rel.Date,
				Notes:   rel.Notes,
				Size:    rel.Size,
				Sha:     rel.Sha,
			}}, items...)
		}
	}
	ok(w, map[string]interface{}{"items": items})
}

// 落库并作废清单缓存
func (s *Server) saveRelease(version, notes, apkSha, key string, size int64) {
	s.appendReleaseHistory(releaseHistoryItem{
		Version: version,
		Date:    time.Now().Format("2006-01-02 15:04"),
		Notes:   splitNotes(notes),
		Size:    size,
		Sha:     apkSha,
	})
	s.store.SetSetting("release_version", version)
	s.store.SetSetting("release_notes", notes)
	s.store.SetSetting("release_date", time.Now().Format("2006-01-02 15:04"))
	s.store.SetSetting("release_sha", apkSha)
	s.store.SetSetting("release_key", key)
	manifestMu.Lock()
	manifestCache = nil
	manifestFetched = timeZero()
	manifestMu.Unlock()
	log.Printf("[发布] 版本 %s 生效，%.1f MB，对象存储 %s", version, float64(size)/1024/1024, key)
}

// 拉最新包并发布。调用方负责 pullMu
func (s *Server) publishLatestLocked() (map[string]interface{}, error) {
	return s.publishLatestWithJob(nil)
}

func (s *Server) publishLatestWithJob(j *Job) (map[string]interface{}, error) {
	if j != nil {
		j.set("manifest", "正在读取版本信息…")
	}
	m := fetchManifest(s.mirrorList())
	if m == nil {
		return nil, fmt.Errorf("连不上 GitHub，拿不到版本信息")
	}
	apk := m.Apk
	if apk == "" {
		apk = "yingxun.apk"
	}

	dest := s.releaseApkPath()
	need := true
	if v := s.store.GetSetting("release_version"); v == m.Version {
		if st, err := os.Stat(dest); err == nil && st.Size() > 1024*1024 {
			need = false
		}
	}
	if need {
		if err := os.MkdirAll(s.releaseDir(), 0o755); err != nil {
			return nil, fmt.Errorf("建目录失败")
		}
		direct := ghReleaseBase + apk
		srcs := []string{
			direct,
			"https://hub.gitmirror.com/" + direct,
			"https://ghfast.top/" + direct,
			"https://gh-proxy.com/" + direct,
		}
		client := &http.Client{Timeout: 8 * time.Minute}
		var lastErr error
		okPull := false
		for _, u := range srcs {
			if j != nil {
				j.set("download", "正在下载安装包…")
				j.message("从 " + shortHost(u) + " 下载")
			}
			if err := fetchToFileProgress(client, u, dest, j); err != nil {
				lastErr = err
				continue
			}
			okPull = true
			break
		}
		if !okPull {
			return nil, fmt.Errorf("拉取安装包失败：%v", lastErr)
		}
	}

	st, err := os.Stat(dest)
	if err != nil {
		return nil, fmt.Errorf("读不到安装包")
	}
	sha := fileSha16(dest)
	notes := strings.Join(m.Notes, "\n")

	if j != nil {
		j.set("push", "正在推到对象存储…")
		j.percent(92)
	}
	key := ""
	if apkObj != nil && apkObj.IsOn() {
		k, err := s.pushApkToObjectStore(dest, m.Version)
		if err != nil {
			log.Printf("[发布] 推对象存储失败，改为服务器直发：%v", err)
		} else {
			key = k
		}
	}

	s.saveRelease(m.Version, notes, sha, key, st.Size())
	return map[string]interface{}{
		"version": m.Version,
		"size":    st.Size(),
		"sha":     sha,
		"key":     key,
		"pulled":  need,
	}, nil
}

// POST /admin/api/release/pull  从 GitHub 拉最新安装包并发布（后台跑，前台看进度）
func (s *Server) handleAdminReleasePull(w http.ResponseWriter, r *http.Request) {
	if !pullMu.TryLock() {
		fail(w, 409, "正在处理上一次的拉取，稍等")
		return
	}
	if !beginJob("release", "准备拉取") {
		pullMu.Unlock()
		fail(w, 409, "上一次拉取还没结束")
		return
	}
	go func() {
		defer pullMu.Unlock()
		j := jobOf("release")
		j.percent(5)
		res, err := s.publishLatestWithJob(j)
		s.markChecked(err)
		if err != nil {
			j.fail(err)
			appendUpdateLog("拉取安装包失败：%v", err)
			return
		}
		if v, ok2 := res["version"].(string); ok2 {
			j.version(v)
		}
		msg := "已发布 " + fmt.Sprint(res["version"])
		if res["key"] != nil && fmt.Sprint(res["key"]) != "" {
			msg += " · 已推对象存储"
		} else {
			msg += " · 服务器直发"
		}
		j.done(msg)
	}()
	ok(w, map[string]interface{}{"started": true})
}

// GET /admin/api/release/pull  当前拉取进度
func (s *Server) handleAdminReleasePullProgress(w http.ResponseWriter, r *http.Request) {
	ok(w, jobView("release"))
}

// POST /admin/api/release/check  只看看有没有新版本，不动线上
func (s *Server) handleAdminReleaseCheck(w http.ResponseWriter, r *http.Request) {
	m := fetchManifest(s.mirrorList())
	if m == nil {
		fail(w, 502, "连不上 GitHub，稍后再试")
		return
	}
	cur := s.store.GetSetting("release_version")
	note := cur
	if note == "" {
		note = "还没发布"
	}
	s.store.SetSetting("release_last_check", time.Now().Format("2006-01-02 15:04"))
	s.store.SetSetting("release_last_note", "手动检查：线上 "+note+"，最新 "+m.Version)
	ok(w, map[string]interface{}{
		"remote":  m.Version,
		"current": cur,
		"has_new": m.Version != cur,
		"notes":   m.Notes,
	})
}

// 记录一次检查结果，后台能看到上次什么时候查的
func (s *Server) markChecked(err error) {
	s.store.SetSetting("release_last_check", time.Now().Format("2006-01-02 15:04"))
	if err != nil {
		s.store.SetSetting("release_last_note", "失败："+err.Error())
		return
	}
	s.store.SetSetting("release_last_note", "已发布 "+s.store.GetSetting("release_version"))
}

// ---------- 每天自动查一次 ----------

func (s *Server) autoCheckHours() int {
	raw := strings.TrimSpace(s.store.GetSetting("release_auto_hours"))
	v, err := strconv.Atoi(raw)
	if err != nil || v < 1 || v > 720 {
		return 24
	}
	return v
}

// 启动后先等一分钟（别跟开机抢带宽），之后按间隔循环
func (s *Server) startAutoReleaseCheck() {
	go func() {
		time.Sleep(90 * time.Second)
		for {
			s.autoCheckOnce()
			time.Sleep(time.Duration(s.autoCheckHours()) * time.Hour)
		}
	}()
}

func (s *Server) autoCheckOnce() {
	if s.store.GetSetting("release_auto_off") == "1" {
		return
	}
	if !pullMu.TryLock() {
		return
	}
	defer pullMu.Unlock()

	m := fetchManifest(s.mirrorList())
	if m == nil {
		log.Printf("[自动检查] 连不上 GitHub，下次再试")
		s.store.SetSetting("release_last_check", time.Now().Format("2006-01-02 15:04"))
		s.store.SetSetting("release_last_note", "自动检查失败：连不上 GitHub")
		return
	}

	cur := s.store.GetSetting("release_version")
	if m.Version == cur {
		s.store.SetSetting("release_last_check", time.Now().Format("2006-01-02 15:04"))
		s.store.SetSetting("release_last_note", "自动检查：已是最新 "+cur)
		// 版本没变，但对象存储里还没这份（比如刚配好），顺手补推
		if s.store.GetSetting("release_key") == "" && apkObj != nil && apkObj.IsOn() {
			if key, err := s.pushApkToObjectStore(s.releaseApkPath(), cur); err == nil {
				s.store.SetSetting("release_key", key)
				s.store.SetSetting("release_last_note", "自动补推对象存储 "+key)
			}
		}
		return
	}

	log.Printf("[自动检查] 发现新版本 %s（线上 %s），开始发布", m.Version, cur)
	res, err := s.publishLatestLocked()
	s.markChecked(err)
	if err != nil {
		log.Printf("[自动检查] 发布失败：%v", err)
		return
	}
	log.Printf("[自动检查] 已发布 %v", res["version"])
}

func fileSha16(path string) string {
	f, err := os.Open(path)
	if err != nil {
		return ""
	}
	defer f.Close()
	h := sha256.New()
	if _, err := io.Copy(h, f); err != nil {
		return ""
	}
	return hex.EncodeToString(h.Sum(nil))[:16]
}

// prepareAsync：把某个版本准备好 —— 去 GitHub 加速代理拉包，推到对象存储，
// 之后所有客户端都从对象存储下，服务器只签名。
//
// 同一个版本只做一次；已经推好的直接跳过，不会反复去 GitHub 拉。
var prepMu sync.Mutex

func (s *Server) prepareAsync(version, apk string, notes []string) {
	if version == "" {
		return
	}
	if s.store.GetSetting("release_version") == version && s.store.GetSetting("release_key") != "" {
		return
	}

	go func() {
		if !prepMu.TryLock() {
			return
		}
		defer prepMu.Unlock()

		// 排队的时候别人可能已经做完了
		if s.store.GetSetting("release_version") == version && s.store.GetSetting("release_key") != "" {
			return
		}

		path, err := s.ensureApkFile(apk, version)
		if err != nil {
			log.Printf("[发布] 拉取 %s 失败：%v", version, err)
			return
		}
		st, err := os.Stat(path)
		if err != nil {
			return
		}
		sha := fileSha16(path)

		key := ""
		if apkObj != nil && apkObj.IsOn() {
			k, err := s.pushApkToObjectStore(path, version)
			if err != nil {
				log.Printf("[发布] 推对象存储失败，暂时服务器直发：%v", err)
			} else {
				key = k
			}
		}

		s.saveRelease(version, strings.Join(notes, "\n"), sha, key, st.Size())
	}()
}

// POST /admin/api/release/repush
// 对象存储刚配好、或者上次推送失败了，把服务器上这份重新推一次
func (s *Server) handleAdminReleaseRepush(w http.ResponseWriter, r *http.Request) {
	rel := s.hostedRelease()
	if rel == nil {
		fail(w, 400, "服务器上还没有可发布的安装包")
		return
	}
	if apkObj == nil || !apkObj.IsOn() {
		fail(w, 400, "安装包的对象存储还没填完整")
		return
	}
	pullMu.Lock()
	defer pullMu.Unlock()

	key, err := s.pushApkToObjectStore(s.releaseApkPath(), rel.Version)
	if err != nil {
		fail(w, 502, "推送失败："+err.Error())
		return
	}
	if err := s.store.SetSetting("release_key", key); err != nil {
		fail(w, 500, "保存失败")
		return
	}
	ok(w, map[string]interface{}{"key": key, "version": rel.Version})
}

// POST /admin/api/release/auto  开关与检查间隔
func (s *Server) handleAdminSetAutoCheck(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Off   bool `json:"off"`
		Hours int  `json:"hours"`
	}
	if err := decode(r, &req); err != nil {
		fail(w, 400, "请求格式错误")
		return
	}
	if req.Hours < 1 || req.Hours > 720 {
		req.Hours = 24
	}
	if req.Off {
		s.store.SetSetting("release_auto_off", "1")
	} else {
		s.store.SetSetting("release_auto_off", "0")
	}
	s.store.SetSetting("release_auto_hours", strconv.Itoa(req.Hours))
	ok(w, map[string]interface{}{"off": req.Off, "hours": req.Hours})
}
