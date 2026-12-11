package main

import (
	"crypto/hmac"
	"crypto/sha1"
	"encoding/hex"
	"fmt"
	"net/url"
	"os"
	"strconv"
	"strings"
	"time"
)

// 腾讯云对象存储（COS）
//
// 手机先来要一个临时地址，拿到后直接往对象存储推，
// 文件一个字节都不经过本机，家里那条上行完全不受影响。
type CosStorage struct {
	SecretID  string
	SecretKey string
	Bucket    string
	Region    string
	Prefix    string
	Enabled   bool
}

var cosStore *CosStorage

// 从环境变量读配置，没配就继续用本地磁盘
func initCos() {
	c := &CosStorage{
		SecretID:  strings.TrimSpace(os.Getenv("COS_SECRET_ID")),
		SecretKey: strings.TrimSpace(os.Getenv("COS_SECRET_KEY")),
		Bucket:    strings.TrimSpace(os.Getenv("COS_BUCKET")),
		Region:    strings.TrimSpace(os.Getenv("COS_REGION")),
		Prefix:    strings.TrimSpace(os.Getenv("COS_PREFIX")),
	}
	if c.Prefix == "" {
		c.Prefix = "media"
	}
	c.Prefix = strings.Trim(c.Prefix, "/")
	c.Enabled = c.SecretID != "" && c.SecretKey != "" && c.Bucket != "" && c.Region != ""
	cosStore = c
	if c.Enabled {
		fmt.Printf("[存储] 对象存储已启用：%s / %s\n", c.Bucket, c.Region)
	}
}

func (c *CosStorage) host() string {
	return fmt.Sprintf("%s.cos.%s.myqcloud.com", c.Bucket, c.Region)
}

func hmacSHA1Hex(key, data string) string {
	h := hmac.New(sha1.New, []byte(key))
	h.Write([]byte(data))
	return hex.EncodeToString(h.Sum(nil))
}

func sha1Hex(data string) string {
	s := sha1.Sum([]byte(data))
	return hex.EncodeToString(s[:])
}

// COS 签名（官方 sha1 版本），method 用大写，uriPath 以 / 开头
func (c *CosStorage) sign(method, uriPath string, expire time.Duration) string {
	now := time.Now().Unix()
	end := now + int64(expire/time.Second)
	keyTime := fmt.Sprintf("%d;%d", now, end)

	signKey := hmacSHA1Hex(c.SecretKey, keyTime)
	httpString := method + "\n" + uriPath + "\n" + "" + "\n" + "" + "\n"
	stringToSign := "sha1\n" + keyTime + "\n" + sha1Hex(httpString) + "\n"
	signature := hmacSHA1Hex(signKey, stringToSign)

	q := url.Values{}
	q.Set("q-sign-algorithm", "sha1")
	q.Set("q-ak", c.SecretID)
	q.Set("q-sign-time", keyTime)
	q.Set("q-key-time", keyTime)
	q.Set("q-header-list", "")
	q.Set("q-url-param-list", "")
	q.Set("q-signature", signature)
	return q.Encode()
}

// 上传用地址：PUT 到这个地址即可
func (c *CosStorage) UploadURL(key string, expire time.Duration) string {
	path := "/" + key
	return fmt.Sprintf("https://%s%s?%s", c.host(), escapePath(path), c.sign("put", path, expire))
}

// 下载用地址：GET 这个地址即可拿到文件
func (c *CosStorage) DownloadURL(key string, expire time.Duration) string {
	path := "/" + key
	return fmt.Sprintf("https://%s%s?%s", c.host(), escapePath(path), c.sign("get", path, expire))
}

// 查对象元数据用地址：注意方法必须和实际请求一致，否则签名对不上会被拒
func (c *CosStorage) HeadURL(key string, expire time.Duration) string {
	path := "/" + key
	return fmt.Sprintf("https://%s%s?%s", c.host(), escapePath(path), c.sign("head", path, expire))
}

// 删除对象（清理过期文件用）
func (c *CosStorage) DeleteURL(key string) string {
	path := "/" + key
	return fmt.Sprintf("https://%s%s?%s", c.host(), escapePath(path), c.sign("delete", path, 10*time.Minute))
}

// 路径里的中文和空格要转义，斜杠保留
func escapePath(p string) string {
	parts := strings.Split(p, "/")
	for i, s := range parts {
		parts[i] = url.PathEscape(s)
	}
	return strings.Join(parts, "/")
}

// 生成对象键：media/2026-12/随机.jpg
func cosKey(prefix, ext string) string {
	now := time.Now()
	rand := strconv.FormatInt(now.UnixNano(), 36)
	return fmt.Sprintf("%s/%s/%s%s", strings.Trim(prefix, "/"), now.Format("2006-01"), rand, ext)
}