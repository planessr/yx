package main

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"encoding/base64"
	"log"
	"os"
	"path/filepath"
	"strings"
	"sync"
)

// 消息正文落盘加密。
//
// 为什么只加密文字、不加密附件：文字是真正怕被看的内容，一张图一段视频
// 本来就要能边下边播，整包加密之后必须全下载完才能解密，视频会卡死，
// 也没法再用对象存储的直连和 CDN。附件靠私有桶 + 临时签名地址来挡。
//
// 密钥单独放在数据目录的 .msg_key 里，和数据库文件分开。
// 数据库被人拷走，里面只有密文；密钥没一起带走就打不开。

const encPrefix = "yx1:"

var msgKeyPath = "data/.msg_key"

var (
	msgCipherOnce sync.Once
	msgCipher     cipher.AEAD
	msgCipherErr  error
)

func loadMsgCipher() (cipher.AEAD, error) {
	msgCipherOnce.Do(func() {
		key, err := loadOrCreateKey(msgKeyPath)
		if err != nil {
			msgCipherErr = err
			return
		}
		block, err := aes.NewCipher(key)
		if err != nil {
			msgCipherErr = err
			return
		}
		aead, err := cipher.NewGCM(block)
		if err != nil {
			msgCipherErr = err
			return
		}
		msgCipher = aead
	})
	return msgCipher, msgCipherErr
}

// 32 字节密钥，base64 存文件，权限 0600，只有服务进程自己能读
func loadOrCreateKey(path string) ([]byte, error) {
	if b, err := os.ReadFile(path); err == nil {
		if raw, e := base64.StdEncoding.DecodeString(strings.TrimSpace(string(b))); e == nil && len(raw) == 32 {
			return raw, nil
		}
	}
	raw := make([]byte, 32)
	if _, err := rand.Read(raw); err != nil {
		return nil, err
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return nil, err
	}
	if err := os.WriteFile(path, []byte(base64.StdEncoding.EncodeToString(raw)+"\n"), 0o600); err != nil {
		return nil, err
	}
	log.Printf("[加密] 已生成消息密钥 %s，务必和数据库一起备份", path)
	return raw, nil
}

// 写库前调用。空串不动，密钥有问题时宁可存明文也不丢消息
func encryptText(plain string) string {
	if plain == "" || strings.HasPrefix(plain, encPrefix) {
		return plain
	}
	aead, err := loadMsgCipher()
	if err != nil {
		log.Printf("[加密] 拿不到密钥，这条按明文存：%v", err)
		return plain
	}
	nonce := make([]byte, aead.NonceSize())
	if _, err := rand.Read(nonce); err != nil {
		return plain
	}
	ct := aead.Seal(nonce, nonce, []byte(plain), nil)
	return encPrefix + base64.StdEncoding.EncodeToString(ct)
}

// 读库后调用。老数据没有前缀，原样返回，所以不用停机迁移也能读
func decryptText(s string) string {
	if !strings.HasPrefix(s, encPrefix) {
		return s
	}
	aead, err := loadMsgCipher()
	if err != nil {
		return s
	}
	raw, err := base64.StdEncoding.DecodeString(s[len(encPrefix):])
	if err != nil || len(raw) <= aead.NonceSize() {
		return s
	}
	pt, err := aead.Open(nil, raw[:aead.NonceSize()], raw[aead.NonceSize():], nil)
	if err != nil {
		return s
	}
	return string(pt)
}

// 把库里剩下的明文老消息补加密。幂等：已经带前缀的跳过，中途断了下次接着跑
func (s *Store) EncryptPlainMessages() (int, error) {
	done := 0
	for {
		rows, err := s.db.Query(`SELECT id,text FROM messages
			WHERE text<>'' AND text NOT LIKE '` + encPrefix + `%' LIMIT 200`)
		if err != nil {
			return done, err
		}
		type pair struct {
			id int64
			tx string
		}
		var batch []pair
		for rows.Next() {
			var p pair
			if rows.Scan(&p.id, &p.tx) == nil {
				batch = append(batch, p)
			}
		}
		rows.Close()
		if len(batch) == 0 {
			break
		}
		for _, p := range batch {
			if _, err := s.db.Exec(`UPDATE messages SET text=? WHERE id=?`, encryptText(p.tx), p.id); err != nil {
				return done, err
			}
			done++
		}
	}
	return done, nil
}