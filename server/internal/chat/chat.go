// Package chat 定义聊天 / 弹幕消息模型与房间内的有限历史。
//
// 协议参考 docs/PROTOCOL.md 4.2：chat.message 同时承载聊天与弹幕（kind="danmaku"
// 的消息同时进入聊天区与弹幕层），服务端为每条消息分配 id 与 ts。
package chat

import (
	"crypto/rand"
	"encoding/hex"
	"errors"
	"sync"
	"time"
	"unicode"
)

// 消息类型（与协议一致）。
const (
	KindChat    = "chat"
	KindDanmaku = "danmaku"
)

// MaxTextRunes 单条消息最大字符数。
const MaxTextRunes = 500

// ErrEmpty 文本为空。
var ErrEmpty = errors.New("chat: empty text")

// ErrTooLong 文本超长。
var ErrTooLong = errors.New("chat: text too long")

// Message 一条聊天/弹幕消息。
type Message struct {
	ID       string `json:"id"`
	UserID   string `json:"userId"`
	Username string `json:"username"`
	Text     string `json:"text"`
	Kind     string `json:"kind"`
	TS       int64  `json:"ts"`
}

// Normalize 校验并规范化消息文本与类型；kind 非法时回落为 chat。
func Normalize(text, kind string) (string, string, error) {
	text = trimSpace(text)
	if text == "" {
		return "", "", ErrEmpty
	}
	if n := len([]rune(text)); n > MaxTextRunes {
		return "", "", ErrTooLong
	}
	if kind != KindDanmaku {
		kind = KindChat
	}
	return text, kind, nil
}

// trimSpace 去掉首尾空白与控制字符。
func trimSpace(s string) string {
	runes := []rune(s)
	start, end := 0, len(runes)
	for start < end && unicode.IsSpace(runes[start]) {
		start++
	}
	for end > start && unicode.IsSpace(runes[end-1]) {
		end--
	}
	return string(runes[start:end])
}

// NewMessage 构造一条带 id 与时间戳的消息。
func NewMessage(userID, username, text, kind string, now time.Time) Message {
	return Message{
		ID:       randomID(),
		UserID:   userID,
		Username: username,
		Text:     text,
		Kind:     kind,
		TS:       now.UnixMilli(),
	}
}

func randomID() string {
	var b [8]byte
	if _, err := rand.Read(b[:]); err != nil {
		// 退化路径：仍保证 ID 非空且单调性无关。
		return "m_" + hex.EncodeToString([]byte(time.Now().Format("150405.000000")))
	}
	return "m_" + hex.EncodeToString(b[:])
}

// History 定长的最近消息环形缓冲（并发安全）。
type History struct {
	mu    sync.Mutex
	limit int
	items []Message
}

// NewHistory 创建历史缓冲；limit<=0 时使用 100。
func NewHistory(limit int) *History {
	if limit <= 0 {
		limit = 100
	}
	return &History{limit: limit, items: make([]Message, 0, limit)}
}

// Add 追加一条消息，超出容量时丢弃最旧的一条。
func (h *History) Add(m Message) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if len(h.items) >= h.limit {
		copy(h.items, h.items[len(h.items)-h.limit+1:])
		h.items = h.items[:len(h.items)-1]
	}
	h.items = append(h.items, m)
}

// Snapshot 返回从旧到新的消息副本。
func (h *History) Snapshot() []Message {
	h.mu.Lock()
	defer h.mu.Unlock()
	out := make([]Message, len(h.items))
	copy(out, h.items)
	return out
}

// Len 当前条数。
func (h *History) Len() int {
	h.mu.Lock()
	defer h.mu.Unlock()
	return len(h.items)
}
