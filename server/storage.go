package main

import (
	"crypto/hmac"
	"crypto/sha1"
	"encoding/hex"
	"encoding/xml"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/url"
	"os"
	"sort"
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

// 对象存储统一接口：腾讯 COS 和通用 S3 都实现它，业务代码只认这个
type ObjectStore interface {
	Kind() string
	IsOn() bool
	UploadURL(key string, expire time.Duration) string
	DownloadURL(key string, expire time.Duration) string
	HeadURL(key string, expire time.Duration) string
	DeleteURL(key string) string
	// List 列桶里的对象，返回这一页和下一页的游标（空串表示到底了）
	List(prefix, marker string, maxKeys int) ([]ObjItem, string, error)
}

// 桶里的一个对象
type ObjItem struct {
	Key      string    `json:"key"`
	Size     int64     `json:"size"`
	Modified time.Time `json:"modified"`
}

var cosStore *CosStorage
var s3Store *S3Storage

// 当前生效的那个存储，没配就是 nil
var obj ObjectStore

func (c *CosStorage) Kind() string { return "cos" }
func (c *CosStorage) IsOn() bool   { return c != nil && c.Enabled }
func (s *S3Storage) IsOn() bool    { return s != nil && s.Enabled }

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

// ShareURL 分享直链：7 天有效，并把「下载时的文件名和类型」一起签进 q-url-param-list，
// 这样浏览器下到的是原名（apk 不会变成 .apk.zip），也不是在页面里预览。
// 注意 COS 要求这些 response-* 参数必须参与签名，否则会被当成未签名参数忽略或拒绝。
func (c *CosStorage) ShareURL(key, name string, expire time.Duration) string {
	if expire > 7*24*time.Hour {
		expire = 7 * 24 * time.Hour
	}
	params := url.Values{}
	params.Set("response-content-disposition", contentDisposition(name))
	params.Set("response-content-type", contentTypeOf(name))
	path := "/" + key
	return fmt.Sprintf("https://%s%s?%s", c.host(), escapePath(path), c.signQuery("get", path, params, expire))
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

// RFC3986 转义：COS 要求空格是 %20 而不是 +
func rfc3986(s string) string {
	var b strings.Builder
	for _, c := range []byte(s) {
		if (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') ||
			c == '-' || c == '_' || c == '.' || c == '~' {
			b.WriteByte(c)
		} else {
			fmt.Fprintf(&b, "%%%02X", c)
		}
	}
	return b.String()
}

// 带业务参数的 COS 签名：List 这类请求要把 prefix/marker 一起签进去，
// 不然参数会被 COS 当成未签名直接忽略或者拒掉
func (c *CosStorage) signQuery(method, uriPath string, params url.Values, expire time.Duration) string {
	now := time.Now().Unix()
	end := now + int64(expire/time.Second)
	keyTime := fmt.Sprintf("%d;%d", now, end)
	signKey := hmacSHA1Hex(c.SecretKey, keyTime)

	keys := make([]string, 0, len(params))
	for k := range params {
		keys = append(keys, strings.ToLower(k))
	}
	sort.Strings(keys)
	pairs := make([]string, 0, len(keys))
	for _, k := range keys {
		pairs = append(pairs, rfc3986(k)+"="+rfc3986(params.Get(k)))
	}
	paramStr := strings.Join(pairs, "&")
	paramList := strings.Join(keys, ";")

	httpString := method + "\n" + uriPath + "\n" + paramStr + "\n" + "" + "\n"
	stringToSign := "sha1\n" + keyTime + "\n" + sha1Hex(httpString) + "\n"
	signature := hmacSHA1Hex(signKey, stringToSign)

	q := url.Values{}
	q.Set("q-sign-algorithm", "sha1")
	q.Set("q-ak", c.SecretID)
	q.Set("q-sign-time", keyTime)
	q.Set("q-key-time", keyTime)
	q.Set("q-header-list", "")
	q.Set("q-url-param-list", paramList)
	q.Set("q-signature", signature)
	for k, vs := range params {
		for _, v := range vs {
			q.Add(k, v)
		}
	}
	return q.Encode()
}

// COS 列桶返回的 XML
type cosListXML struct {
	IsTruncated string `xml:"IsTruncated"`
	NextMarker  string `xml:"NextMarker"`
	Contents    []struct {
		Key          string `xml:"Key"`
		Size         int64  `xml:"Size"`
		LastModified string `xml:"LastModified"`
	} `xml:"Contents"`
}

// List 列桶里的对象（一页）
func (c *CosStorage) List(prefix, marker string, maxKeys int) ([]ObjItem, string, error) {
	if !c.IsOn() {
		return nil, "", fmt.Errorf("对象存储未启用")
	}
	if maxKeys <= 0 || maxKeys > 1000 {
		maxKeys = 500
	}
	params := url.Values{}
	params.Set("prefix", prefix)
	params.Set("max-keys", strconv.Itoa(maxKeys))
	if marker != "" {
		params.Set("marker", marker)
	}
	u := fmt.Sprintf("https://%s/?%s", c.host(), c.signQuery("get", "/", params, 10*time.Minute))
	req, err := http.NewRequest("GET", u, nil)
	if err != nil {
		return nil, "", err
	}
	client := &http.Client{Timeout: 30 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		// 这个 err 里带着完整 URL（含签名和 SecretID），只写日志，别往页面上抛
		log.Printf("[存储] 列桶请求失败：%v", err)
		return nil, "", fmt.Errorf("连不上对象存储，检查一下桶名、地域和服务器网络")
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(io.LimitReader(resp.Body, 16<<20))
	if resp.StatusCode >= 300 {
		return nil, "", fmt.Errorf("列桶失败 %d：%s", resp.StatusCode, strings.TrimSpace(string(body)))
	}
	var r cosListXML
	if err := xml.Unmarshal(body, &r); err != nil {
		return nil, "", fmt.Errorf("解析桶列表失败：%v", err)
	}
	out := make([]ObjItem, 0, len(r.Contents))
	for _, it := range r.Contents {
		t, _ := time.Parse(time.RFC3339, it.LastModified)
		out = append(out, ObjItem{Key: it.Key, Size: it.Size, Modified: t})
	}
	next := ""
	if strings.EqualFold(strings.TrimSpace(r.IsTruncated), "true") {
		next = r.NextMarker
		if next == "" && len(out) > 0 {
			next = out[len(out)-1].Key
		}
	}
	return out, next, nil
}

// 分桶模式：图片视频走腾讯 COS，文件走自建 S3。后台「存储方式」选「分桶」时打开。
var dualMode bool

// 按记录里的存储标记取后端（cos / s3）
func storeByKind(kind string) ObjectStore {
	switch strings.ToLower(strings.TrimSpace(kind)) {
	case "cos":
		if cosStore != nil && cosStore.IsOn() {
			return cosStore
		}
	case "s3":
		if s3Store != nil && s3Store.IsOn() {
			return s3Store
		}
	}
	return nil
}

// 后台扫描/清理要覆盖的桶
func activeStores() []ObjectStore {
	out := []ObjectStore{}
	if cosStore != nil && cosStore.IsOn() {
		out = append(out, cosStore)
	}
	if s3Store != nil && s3Store.IsOn() {
		out = append(out, s3Store)
	}
	return out
}

// 这类文件该落哪个桶：
// 分桶模式下图片、视频走 COS，文件（含语音、安装包）走自建 S3；
// 语音是聊天记录的一部分，只存在自己的文件服务器上，不进腾讯云 COS；
// 哪个桶没配好就退回另一个，宁可走错桶也不能让用户传不上去。
func objFor(kind string) ObjectStore {
	// 语音单独拎出来：不管后台是哪种模式，只要配了自建 S3 就只往那儿放
	if kind == "audio" {
		if o := storeByKind("s3"); o != nil {
			return o
		}
	}
	if dualMode {
		if kind == "image" || kind == "video" {
			if o := storeByKind("cos"); o != nil {
				return o
			}
			return storeByKind("s3")
		}
		if o := storeByKind("s3"); o != nil {
			return o
		}
		return storeByKind("cos")
	}
	if obj != nil && obj.IsOn() {
		return obj
	}
	return nil
}

func objKindFor(kind string) string {
	if o := objFor(kind); o != nil {
		return o.Kind()
	}
	return "local"
}

// 两个桶的目录前缀可以不一样
func prefixOf(o ObjectStore) string {
	switch v := o.(type) {
	case *CosStorage:
		return v.Prefix
	case *S3Storage:
		return v.Prefix
	}
	return "media"
}

// 当前存储类型标记，写进 media 表
func storageKind() string {
	if obj != nil && obj.IsOn() {
		return obj.Kind()
	}
	return "local"
}

// 当前存储用的对象前缀
func storagePrefix() string {
	if s3Store != nil && s3Store.IsOn() {
		return s3Store.Prefix
	}
	if cosStore != nil {
		return cosStore.Prefix
	}
	return "media"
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
