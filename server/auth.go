package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"net/http"
	"strings"
	"time"

	"github.com/golang-jwt/jwt/v5"
	"golang.org/x/crypto/bcrypt"
)

type ctxKey string

const ctxUserID ctxKey = "uid"

var jwtSecret []byte

func hashPassword(p string) (string, error) {
	b, err := bcrypt.GenerateFromPassword([]byte(p), bcrypt.DefaultCost)
	return string(b), err
}

func checkPassword(hash, p string) bool {
	return bcrypt.CompareHashAndPassword([]byte(hash), []byte(p)) == nil
}

// 一个账号只允许一台设备在线。
// 每次登录生成一个随机 sid 写进 token，同时记到设置表里；中间件比对不上就说明
// 这个账号已经在别的设备登录过了，旧 token 立刻失效。
func signToken(userID int64, sid string) (string, error) {
	claims := jwt.MapClaims{
		"uid": userID,
		"sid": sid,
		"iat": time.Now().Unix(),
		"exp": time.Now().Add(30 * 24 * time.Hour).Unix(),
	}
	return jwt.NewWithClaims(jwt.SigningMethodHS256, claims).SignedString(jwtSecret)
}

func parseTokenFull(tokenStr string) (int64, string, error) {
	tok, err := jwt.Parse(tokenStr, func(t *jwt.Token) (interface{}, error) {
		if _, ok := t.Method.(*jwt.SigningMethodHMAC); !ok {
			return nil, errors.New("签名方式错误")
		}
		return jwtSecret, nil
	})
	if err != nil || !tok.Valid {
		return 0, "", errors.New("token 无效或已过期")
	}
	claims, ok := tok.Claims.(jwt.MapClaims)
	if !ok {
		return 0, "", errors.New("token 负载异常")
	}
	uid, ok := claims["uid"].(float64)
	if !ok {
		return 0, "", errors.New("token 缺少用户信息")
	}
	sid, _ := claims["sid"].(string)
	return int64(uid), sid, nil
}

func parseToken(tokenStr string) (int64, error) {
	uid, _, err := parseTokenFull(tokenStr)
	return uid, err
}

func sidKey(userID int64) string {
	return fmt.Sprintf("sid:%d", userID)
}

// 生成新的登录会话：写库并返回 sid
func (s *Server) newSession(userID int64) string {
	b := make([]byte, 16)
	_, _ = rand.Read(b)
	sid := hex.EncodeToString(b)
	_ = s.store.SettingSet(sidKey(userID), sid)
	return sid
}

// 这个 token 是不是当前唯一有效的会话
func (s *Server) sessionValid(userID int64, sid string) bool {
	cur := s.store.SettingGet(sidKey(userID), "")
	if cur == "" {
		return true // 老版本签发的 token 没有 sid，登录一次之后自然会被替换
	}
	return cur == sid
}

// 从 Header 或 query 取 token（WebSocket 无法自定义 Header，所以支持 query）
func tokenFromRequest(r *http.Request) string {
	if h := r.Header.Get("Authorization"); h != "" {
		return strings.TrimPrefix(h, "Bearer ")
	}
	return r.URL.Query().Get("token")
}

// HTTP 鉴权中间件：顺带检查账号是否被封禁
func (s *Server) authMiddleware(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		uid, sid, err := parseTokenFull(tokenFromRequest(r))
		if err != nil {
			fail(w, 401, "未登录或登录已过期")
			return
		}
		if !s.sessionValid(uid, sid) {
			fail(w, 401, "账号已在另一台设备登录")
			return
		}
		if u, err := s.store.GetUserByID(uid); err == nil && u.Status == "banned" {
			fail(w, 403, "账号已被封禁")
			return
		}
		// 顺手记下客户端跑的版本，后台可以据此看谁还没更新
		s.noteClientVersion(uid, r)
		next(w, r.WithContext(context.WithValue(r.Context(), ctxUserID, uid)))
	}
}

func uid(r *http.Request) int64 {
	v, _ := r.Context().Value(ctxUserID).(int64)
	return v
}
