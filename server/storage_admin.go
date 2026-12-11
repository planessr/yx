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
	c.Enabled = c.SecretID != "" && c.SecretKey != "" && c.Bucket != "" && c.Region != ""
	cosStore = c
	if c.Enabled {
		log.Printf("[存储] 对象存储已启用：%s / %s", c.Bucket, c.Region)
	} else {
		log.Printf("[存储] 使用本地磁盘")
	}
}

type storageForm struct {
	SecretID  string `json:"secret_id"`
	SecretKey string `json:"secret_key"`
	Bucket    string `json:"bucket"`
	Region    string `json:"region"`
	Prefix    string `json:"prefix"`
}

// 读取配置，密钥只回显尾巴几位
func (s *Server) handleAdminGetStorage(w http.ResponseWriter, r *http.Request) {
	c := cosStore
	cfg := map[string]interface{}{
		"enabled":   c != nil && c.Enabled,
		"bucket":    "",
		"region":    "",
		"prefix":    "media",
		"secret_id": "",
		"has_key":   false,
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
	// 密钥留空表示不修改，避免打码后又被存回去
	if strings.Contains(f.SecretID, "****") {
		f.SecretID = s.store.GetSetting("cos_secret_id")
	}
	if strings.TrimSpace(f.SecretKey) == "" {
		f.SecretKey = s.store.GetSetting("cos_secret_key")
	}

	pairs := map[string]string{
		"cos_secret_id":  strings.TrimSpace(f.SecretID),
		"cos_bucket":     strings.TrimSpace(f.Bucket),
		"cos_region":     strings.TrimSpace(f.Region),
		"cos_prefix":     strings.Trim(defaultStr(strings.TrimSpace(f.Prefix), "media"), "/"),
	}
	if strings.TrimSpace(f.SecretKey) != "" {
		pairs["cos_secret_key"] = strings.TrimSpace(f.SecretKey)
	}
	for k, v := range pairs {
		if err := s.store.SetSetting(k, v); err != nil {
			fail(w, 500, "保存失败")
			return
		}
	}
	s.applyCosFromSettings()
	ok(w, map[string]interface{}{"enabled": cosStore.Enabled})
}

func defaultStr(v, d string) string {
	if v == "" {
		return d
	}
	return v
}

// 测试能不能真的读写：传一个小文件再删掉
func (s *Server) handleAdminTestStorage(w http.ResponseWriter, r *http.Request) {
	if cosStore == nil || !cosStore.Enabled {
		fail(w, 400, "还没填完配置")
		return
	}
	key := cosKey(cosStore.Prefix, ".test")
	body := strings.NewReader("yingxun-storage-test")

	req, err := http.NewRequest("PUT", cosStore.UploadURL(key, 5*time.Minute), body)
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
		fail(w, 502, "写入被拒绝，状态码 "+itoa(resp.StatusCode))
		return
	}

	// 读回来看看
	greq, _ := http.NewRequest("GET", cosStore.DownloadURL(key, 5*time.Minute), nil)
	gresp, err := client.Do(greq)
	if err == nil {
		gresp.Body.Close()
	}
	// 删掉测试文件
	dreq, _ := http.NewRequest("DELETE", cosStore.DeleteURL(key), nil)
	if dresp, err := client.Do(dreq); err == nil {
		dresp.Body.Close()
	}
	if err != nil {
		fail(w, 502, "写入成功但读不回来，检查存储桶权限")
		return
	}
	ok(w, map[string]interface{}{"message": "读写都正常"})
}

func itoa(n int) string { return strconv.Itoa(n) }
