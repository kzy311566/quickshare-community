package room

import (
	"crypto/rand"

	"quickshare/server/internal/auth"
)

// randomCode 生成 6 位数字配对码（首位 1–9，避免客户端把前导 0 丢掉的坑）。
func randomCode() (string, error) {
	var b [6]byte
	if _, err := rand.Read(b[:]); err != nil {
		return "", err
	}
	out := make([]byte, 6)
	out[0] = '1' + b[0]%9
	for i := 1; i < 6; i++ {
		out[i] = '0' + b[i]%10
	}
	return string(out), nil
}

// newRoomID 生成房间 ID。
func newRoomID() (string, error) {
	return auth.NewRoomID()
}
