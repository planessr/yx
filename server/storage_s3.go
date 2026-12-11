package main

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"net/url"
	"sort"
	"strings"
	"time"
)

// 通用 S3 兼容对象存储：AWS S3、MinIO、Cloudflare R2、七牛 Kodo、
// 阿里云 OSS（S3 兼容端点）、腾讯 COS（S3 兼容端点）都能用。
// 走标准 SigV4 预签名，客户端直传直取，不经过服务器中转。
type S3Storage struct {
	Endpoint  string // 例：https://s3.us-east-1.amazonaws.com 或 https://xxx.r2.cloudflarestorage.com
	Region    string // 例：us-east-1、auto
	Bucket    string
	AccessKey string
	SecretKey string
	Prefix    string
	PathStyle bool // MinIO 之类需要 path style
	Enabled   bool
}

func (s *S3Storage) Kind() string { return "s3" }

func (s *S3Storage) hostOf() string {
	ep := strings.TrimSpace(s.Endpoint)
	ep = strings.TrimPrefix(ep, "https://")
	ep = strings.TrimPrefix(ep, "http://")
	return strings.TrimSuffix(ep, "/")
}

func (s *S3Storage) scheme() string {
	if strings.HasPrefix(s.Endpoint, "http://") {
		return "http"
	}
	return "https"
}

// 对象在 URL 里的路径：path style 要带 bucket，virtual host 不带
func (s *S3Storage) objectPath(key string) string {
	if s.PathStyle {
		return "/" + s.Bucket + "/" + key
	}
	return "/" + key
}

func (s *S3Storage) objectHost() string {
	if s.PathStyle {
		return s.hostOf()
	}
	return s.Bucket + "." + s.hostOf()
}

func hmacSHA256(key []byte, data string) []byte {
	h := hmac.New(sha256.New, key)
	h.Write([]byte(data))
	return h.Sum(nil)
}

func sha256Hex(data string) string {
	sum := sha256.Sum256([]byte(data))
	return hex.EncodeToString(sum[:])
}

// SigV4 查询串签名
func (s *S3Storage) presign(method, key string, expire time.Duration) string {
	region := s.Region
	if region == "" {
		region = "auto"
	}
	now := time.Now().UTC()
	amzDate := now.Format("20060102T150405Z")
	dateStamp := now.Format("20060102")
	credScope := fmt.Sprintf("%s/%s/s3/aws4_request", dateStamp, region)

	path := s.objectPath(key)
	// 逐段转义，保留斜杠
	segs := strings.Split(path, "/")
	for i, seg := range segs {
		segs[i] = awsEscape(seg)
	}
	canonicalURI := strings.Join(segs, "/")

	q := url.Values{}
	q.Set("X-Amz-Algorithm", "AWS4-HMAC-SHA256")
	q.Set("X-Amz-Credential", s.AccessKey+"/"+credScope)
	q.Set("X-Amz-Date", amzDate)
	q.Set("X-Amz-Expires", fmt.Sprintf("%d", int(expire/time.Second)))
	q.Set("X-Amz-SignedHeaders", "host")
	// 参数必须按字典序，Encode 出来就是排好的，但要保证转义符合 AWS 规则
	keys := make([]string, 0, len(q))
	for k := range q {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	var pairs []string
	for _, k := range keys {
		pairs = append(pairs, awsEscape(k)+"="+awsEscape(q.Get(k)))
	}
	canonicalQuery := strings.Join(pairs, "&")

	canonicalHeaders := "host:" + s.objectHost() + "\n"
	payloadHash := "UNSIGNED-PAYLOAD"
	canonicalRequest := strings.Join([]string{
		method,
		canonicalURI,
		canonicalQuery,
		canonicalHeaders,
		"host",
		payloadHash,
	}, "\n")

	stringToSign := strings.Join([]string{
		"AWS4-HMAC-SHA256",
		amzDate,
		credScope,
		sha256Hex(canonicalRequest),
	}, "\n")

	kDate := hmacSHA256([]byte("AWS4"+s.SecretKey), dateStamp)
	kRegion := hmacSHA256(kDate, region)
	kService := hmacSHA256(kRegion, "s3")
	kSigning := hmacSHA256(kService, "aws4_request")
	signature := hex.EncodeToString(hmacSHA256(kSigning, stringToSign))

	return fmt.Sprintf("%s://%s%s?%s&X-Amz-Signature=%s",
		s.scheme(), s.objectHost(), canonicalURI, canonicalQuery, signature)
}

// AWS 的转义规则：除了 -_.~ 都要转义
func awsEscape(s string) string {
	var b strings.Builder
	for _, c := range []byte(s) {
		if (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
			(c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' || c == '~' {
			b.WriteByte(c)
		} else {
			fmt.Fprintf(&b, "%%%02X", c)
		}
	}
	return b.String()
}

func (s *S3Storage) UploadURL(key string, expire time.Duration) string {
	return s.presign("PUT", key, expire)
}

func (s *S3Storage) DownloadURL(key string, expire time.Duration) string {
	return s.presign("GET", key, expire)
}

func (s *S3Storage) HeadURL(key string, expire time.Duration) string {
	return s.presign("HEAD", key, expire)
}

func (s *S3Storage) DeleteURL(key string) string {
	return s.presign("DELETE", key, 10*time.Minute)
}
