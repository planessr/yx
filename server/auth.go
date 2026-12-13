package main

import (
	"context"
	"errors"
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

func signToken(userID int64) (string, error) {
	claims := jwt.MapClaims{
		"uid": userID,
		"iat": time.Now().Unix(),
		"exp": time.Now().Add(30 * 24 * time.Hour).Unix(),
	}
	return jwt.NewWithClaims(jwt.SigningMethodHS256, claims).SignedString(jwtSecret)
}

func parseToken(tokenStr string) (int64, error) {
	tok, err := jwt.Parse(tokenStr, func(t *jwt.Token) (interface{}, error) {
		if _, ok := t.Method.(*jwt.SigningMethodHMAC); !ok {
			return nil, errors.New("签名方式错误")
		}
		return jwtSecret, nil
	})
	if err != nil || !tok.Valid {
		return 0, errors.New("token 无效或已过期")
	}
	claims, ok := tok.Claims.(jwt.MapClaims)
	if !ok {
		return 0, errors.New("token 负载异常")
	}
	uid, ok := claims["uid"].(float64)
	if !ok {
		return 0, errors.New("token 缺少用户信息")
	}
	return int64(uid), nil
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
		uid, err := parseToken(tokenFromRequest(r))
		if err != nil {
			fail(w, 401, "未登录或登录已过期")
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
