// Package auth 提供身份相关的纯函数：随机 token / 用户 ID / 房间 ID 生成、
// 用户名规范化与校验、Authorization 头解析。
//
// 本包不依赖存储层，便于单元测试。
package auth

import (
	"crypto/rand"
	"encoding/base32"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"strings"
	"unicode"
)

// TokenBytes token 的随机熵字节数（协议要求 ≥32 字节）。
const TokenBytes = 32

// 用户名长度限制（字符数，按 rune 计）。
const (
	MinUsernameRunes = 2
	MaxUsernameRunes = 16
)

var (
	// ErrUsernameInvalid 用户名不合法（对应 USERNAME_INVALID）。
	ErrUsernameInvalid = errors.New("auth: username invalid")
	// ErrUsernameEmpty 空用户名。
	ErrUsernameEmpty = errors.New("auth: username empty")
)

var b32 = base32.StdEncoding.WithPadding(base32.NoPadding)

// NewToken 生成 32 字节随机 token（base64url 无填充，43 字符）。
func NewToken() (string, error) {
	var b [TokenBytes]byte
	if _, err := rand.Read(b[:]); err != nil {
		return "", err
	}
	return base64.RawURLEncoding.EncodeToString(b[:]), nil
}

// NewUserID 生成 "u_" + 8 位十六进制。
func NewUserID() (string, error) {
	return prefixedHex("u_", 4)
}

// NewRoomID 生成 "r_" + 10 位 base32。
func NewRoomID() (string, error) {
	var b [7]byte
	if _, err := rand.Read(b[:]); err != nil {
		return "", err
	}
	return "r_" + strings.ToLower(b32.EncodeToString(b[:])), nil
}

func prefixedHex(prefix string, n int) (string, error) {
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	return prefix + hex.EncodeToString(b), nil
}

// RandomDigits 生成 n 位十进制数字串（首位可为 0）。
func RandomDigits(n int) (string, error) {
	if n <= 0 {
		return "", nil
	}
	var b [16]byte
	if _, err := rand.Read(b[:]); err != nil {
		return "", err
	}
	out := make([]byte, n)
	for i := 0; i < n; i++ {
		out[i] = '0' + b[i%len(b)]%10
	}
	return string(out), nil
}

// DefaultUsername 生成默认用户名「用户」+4 位数字。唯一性由调用方（存储层）重试保证。
func DefaultUsername() (string, error) {
	d, err := RandomDigits(4)
	if err != nil {
		return "", err
	}
	return "用户" + d, nil
}

// NormalizeUsername 去首尾空白并校验规则，返回规范化后的用户名。
//
// 规则（协议第 2 节）：去首尾空白后 2–16 个字符；禁止控制字符；
// 允许中文 / 字母 / 数字 / `_` / `-`。
func NormalizeUsername(raw string) (string, error) {
	name := strings.TrimSpace(raw)
	if name == "" {
		return "", ErrUsernameEmpty
	}
	runes := []rune(name)
	if len(runes) < MinUsernameRunes || len(runes) > MaxUsernameRunes {
		return "", ErrUsernameInvalid
	}
	for _, r := range runes {
		if unicode.IsControl(r) {
			return "", ErrUsernameInvalid
		}
		if r == '_' || r == '-' {
			continue
		}
		if !unicode.IsLetter(r) && !unicode.IsDigit(r) {
			return "", ErrUsernameInvalid
		}
	}
	return name, nil
}

// IsValidCode 校验 6 位数字配对码。
func IsValidCode(code string) bool {
	if len(code) != 6 {
		return false
	}
	for i := 0; i < len(code); i++ {
		if code[i] < '0' || code[i] > '9' {
			return false
		}
	}
	return true
}

// BearerToken 从 Authorization 头解析 Bearer token；无则返回空串。
func BearerToken(header string) string {
	const prefix = "bearer "
	if len(header) <= len(prefix) {
		return ""
	}
	if !strings.EqualFold(header[:len(prefix)], prefix) {
		return ""
	}
	return strings.TrimSpace(header[len(prefix):])
}
