package main

import (
	"encoding/json"
	"log"
	"net/http"
	"strconv"
	"strings"
	"time"
)

// 对象存储配置存在数据库里，由管理员在后台页面上填，
// 不写环境变量、不改配置文件，填完立刻生效。
// 支持三种：本地磁盘、腾讯 COS、通用 S3 兼容（AWS / MinIO / R2 / 七牛 / OSS）。

func (s *Store) initSettings() error {
	_, err := s.db.Exec(`CREATE TABLE IF NOT EXISTS settings(
		key TEXT PRIMARY KEY,
		value TEXT NOT NULL DEFAULT ''
	)`)
	return err
}

func (s *Store) GetSetting(key string) string {
	var v string
	_ = s.db.QueryRow(`SELECT value FROM settings WHERE key=?`, key).Scan(&v)
	return v
}

func (s *Store) SetSetting(key, value string) error {
	_, err := s.db.Exec(`INSERT INTO settings(key,value) VALUES(?,?)
		ON CONFLICT(key) DO UPDATE SET value=excluded.value`, key, value)
	return err
}

// 从数据库读取配置并生效，后台每次保存后都会调一次
func (s *Server) applyCosFromSettings() {
	provider := strings.ToLower(strings.TrimSpace(s.store.GetSetting("storage_provider")))
	// 启动时用环境变量配的 COS 先记一份，数据库里没填就不覆盖它
	envCos := cosStore

	// 腾讯 COS
	c := &CosStorage{
		SecretID:  strings.TrimSpace(s.store.GetSetting("cos_secret_id")),
		SecretKey: strings.TrimSpace(s.store.GetSetting("cos_secret_key")),
		Bucket:    strings.TrimSpace(s.store.GetSetting("cos_bucket")),
		Region:    strings.TrimSpace(s.store.GetSetting("cos_region")),
		Prefix:    strings.TrimSpace(s.store.GetSetting("cos_prefix")),
	}
	if c.Prefix == "" {
		c.Prefix = "media"
	}
	c.Prefix = strings.Trim(c.Prefix, "/")
	if c.SecretID == "" && c.SecretKey == "" && c.Bucket == "" && envCos != nil && envCos.SecretID != "" {
		c = envCos
		if provider == "" {
			provider = "cos"
		}
	}
	c.Enabled = (provider == "cos" || provider == "dual") &&
		c.SecretID != "" && c.SecretKey != "" && c.Bucket != "" && c.Region != ""
	cosStore = c

	// 通用 S3
	s3 := &S3Storage{
		Endpoint:  strings.TrimSpace(s.store.GetSetting("s3_endpoint")),
		Region:    strings.TrimSpace(s.store.GetSetting("s3_region")),
		Bucket:    strings.TrimSpace(s.store.GetSetting("s3_bucket")),
		AccessKey: strings.TrimSpace(s.store.GetSetting("s3_access_key")),
		SecretKey: strings.TrimSpace(s.store.GetSetting("s3_secret_key")),
		Prefix:    strings.TrimSpace(s.store.GetSetting("s3_prefix")),
		PathStyle: s.store.GetSetting("s3_path_style") == "1",
	}
	if s3.Prefix == "" {
		s3.Prefix = "media"
	}
	s3.Prefix = strings.Trim(s3.Prefix, "/")
	s3.Enabled = (provider == "s3" || provider == "dual") && s3.Endpoint != "" && s3.Bucket != "" &&
		s3.AccessKey != "" && s3.SecretKey != ""
	s3Store = s3
	dualMode = provider == "dual"

	switch {
	case dualMode:
		// 分桶：图片视频 COS，文件 S3
		switch {
		case s3.Enabled:
			obj = s3
		case c.Enabled:
			obj = c
		default:
			obj = nil
		}
		log.Printf("[存储] 分桶模式：图片视频 → COS(启用=%v %s)，文件 → S3(启用=%v %s)",
			c.Enabled, c.Bucket, s3.Enabled, s3.Bucket)
	case c.Enabled:
		obj = c
		log.Printf("[存储] 腾讯 COS 已启用：%s / %s", c.Bucket, c.Region)
	case s3.Enabled:
		obj = s3
		log.Printf("[存储] S3 兼容存储已启用：%s / %s / %s", s3.Endpoint, s3.Bucket, s3.Region)
	default:
		obj = nil
		log.Printf("[存储] 使用本地磁盘")
	}
}

type storageForm struct {
	Provider string `json:"provider"`
	// 腾讯 COS
	SecretID  string `json:"secret_id"`
	SecretKey string `json:"secret_key"`
	Bucket    string `json:"bucket"`
	Region    string `json:"region"`
	Prefix    string `json:"prefix"`
	// 通用 S3
	Endpoint  string `json:"endpoint"`
	AccessKey string `json:"access_key"`
	S3Secret  string `json:"access_secret"`
	S3Bucket  string `json:"s3_bucket"`
	S3Region  string `json:"s3_region"`
	S3Prefix  string `json:"s3_prefix"`
	PathStyle bool   `json:"path_style"`
}

// 读取配置，密钥只回显尾巴几位
func (s *Server) handleAdminGetStorage(w http.ResponseWriter, r *http.Request) {
	c := cosStore
	s3 := s3Store
	provider := strings.ToLower(strings.TrimSpace(s.store.GetSetting("storage_provider")))
	if provider == "" {
		provider = "local"
	}
	cfg := map[string]interface{}{
		"provider":   provider,
		"enabled":    obj != nil && obj.IsOn(),
		"kind":       "",
		"bucket":     "",
		"region":     "",
		"prefix":     "media",
		"secret_id":  "",
		"has_key":    false,
		"endpoint":   "",
		"access_key": "",
		"has_secret": false,
		"s3_bucket":  "",
		"s3_region":  "",
		"s3_prefix":  "media",
		"path_style":  false,
		"dual":        dualMode,
		"cos_enabled": cosStore != nil && cosStore.IsOn(),
		"s3_enabled":  s3Store != nil && s3Store.IsOn(),
	}
	if obj != nil && obj.IsOn() {
		cfg["kind"] = obj.Kind()
	}
	if c != nil {
		cfg["bucket"] = c.Bucket
		cfg["region"] = c.Region
		cfg["prefix"] = c.Prefix
		if c.SecretID != "" {
			cfg["secret_id"] = maskTail(c.SecretID)
		}
		cfg["has_key"] = c.SecretKey != ""
	}
	if s3 != nil {
		cfg["endpoint"] = s3.Endpoint
		cfg["s3_bucket"] = s3.Bucket
		cfg["s3_region"] = s3.Region
		cfg["s3_prefix"] = s3.Prefix
		cfg["path_style"] = s3.PathStyle
		if s3.AccessKey != "" {
			cfg["access_key"] = maskTail(s3.AccessKey)
		}
		cfg["has_secret"] = s3.SecretKey != ""
	}
	ok(w, cfg)
}

func maskTail(s string) string {
	if len(s) <= 8 {
		return "****"
	}
	return s[:4] + "****" + s[len(s)-4:]
}

func (s *Server) handleAdminSetStorage(w http.ResponseWriter, r *http.Request) {
	var f storageForm
	if err := json.NewDecoder(r.Body).Decode(&f); err != nil {
		fail(w, 400, "参数不对")
		return
	}
	provider := strings.ToLower(strings.TrimSpace(f.Provider))
	if provider != "cos" && provider != "s3" && provider != "dual" {
		provider = "local"
	}

	// 密钥留空或打码表示不修改，避免打码后又被存回去
	if strings.Contains(f.SecretID, "****") {
		f.SecretID = s.store.GetSetting("cos_secret_id")
	}
	if strings.TrimSpace(f.SecretKey) == "" {
		f.SecretKey = s.store.GetSetting("cos_secret_key")
	}
	if strings.Contains(f.AccessKey, "****") {
		f.AccessKey = s.store.GetSetting("s3_access_key")
	}
	if strings.TrimSpace(f.S3Secret) == "" {
		f.S3Secret = s.store.GetSetting("s3_secret_key")
	}

	pairs := map[string]string{
		"storage_provider": provider,
		"cos_secret_id":    strings.TrimSpace(f.SecretID),
		"cos_bucket":       strings.TrimSpace(f.Bucket),
		"cos_region":       strings.TrimSpace(f.Region),
		"cos_prefix":       strings.Trim(defaultStr(strings.TrimSpace(f.Prefix), "media"), "/"),
		"s3_endpoint":      strings.TrimRight(strings.TrimSpace(f.Endpoint), "/"),
		"s3_access_key":    strings.TrimSpace(f.AccessKey),
		"s3_bucket":        strings.TrimSpace(f.S3Bucket),
		"s3_region":        strings.TrimSpace(f.S3Region),
		"s3_prefix":        strings.Trim(defaultStr(strings.TrimSpace(f.S3Prefix), "media"), "/"),
		"s3_path_style":    "0",
	}
	if f.PathStyle {
		pairs["s3_path_style"] = "1"
	}
	if strings.TrimSpace(f.SecretKey) != "" {
		pairs["cos_secret_key"] = strings.TrimSpace(f.SecretKey)
	}
	if strings.TrimSpace(f.S3Secret) != "" {
		pairs["s3_secret_key"] = strings.TrimSpace(f.S3Secret)
	}
	for k, v := range pairs {
		if err := s.store.SetSetting(k, v); err != nil {
			fail(w, 500, "保存失败")
			return
		}
	}
	s.applyCosFromSettings()
	ok(w, map[string]interface{}{
		"provider":    provider,
		"enabled":     obj != nil && obj.IsOn(),
		"dual":        dualMode,
		"cos_enabled": cosStore != nil && cosStore.IsOn(),
		"s3_enabled":  s3Store != nil && s3Store.IsOn(),
	})
}

func defaultStr(v, d string) string {
	if v == "" {
		return d
	}
	return v
}

// 测试能不能真的读写：传一个小文件再删掉
func (s *Server) handleAdminTestStorage(w http.ResponseWriter, r *http.Request) {
	stores := activeStores()
	if len(stores) == 0 {
		fail(w, 400, "还没填完配置，或者当前选的是本地磁盘")
		return
	}
	msgs := []string{}
	for _, st := range stores {
		if msg := testOneStore(st); msg != "" {
			msgs = append(msgs, st.Kind()+"（"+prefixOf(st)+"）："+msg)
		}
	}
	if len(msgs) > 0 {
		fail(w, 502, strings.Join(msgs, "；"))
		return
	}
	names := []string{}
	for _, st := range stores {
		names = append(names, st.Kind())
	}
	ok(w, map[string]interface{}{"message": "读写都正常", "kind": strings.Join(names, "+")})
}

// 单个桶的读写自检，返回空串表示没问题
func testOneStore(st ObjectStore) string {
	key := cosKey(prefixOf(st), ".test")
	body := strings.NewReader("yingxun-storage-test")

	req, err := http.NewRequest("PUT", st.UploadURL(key, 5*time.Minute), body)
	if err != nil {
		return "构造请求失败"
	}
	client := &http.Client{Timeout: 25 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		return "连不上，检查地址和网络"
	}
	resp.Body.Close()
	if resp.StatusCode >= 300 {
		return "写入被拒绝，状态码 " + itoa(resp.StatusCode)
	}

	// 读回来看看
	greq, _ := http.NewRequest("GET", st.DownloadURL(key, 5*time.Minute), nil)
	gresp, gerr := client.Do(greq)
	if gerr == nil {
		gresp.Body.Close()
	}
	// 删掉测试文件
	dreq, _ := http.NewRequest("DELETE", st.DeleteURL(key), nil)
	if dresp, derr := client.Do(dreq); derr == nil {
		dresp.Body.Close()
	}
	if gerr != nil {
		return "写入成功但读不回来，检查桶权限"
	}
	return ""
}

func itoa(n int) string { return strconv.Itoa(n) }
