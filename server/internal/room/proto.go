package room

import (
	"net/http"

	"quickshare/server/internal/chat"
	"quickshare/server/internal/rtc"
)

// Error 业务错误：同时携带 WS 错误码与 HTTP 状态码。
// 协议见 docs/PROTOCOL.md 第 10 节。
type Error struct {
	Code    string
	Message string
	Status  int
}

func (e *Error) Error() string { return e.Code + ": " + e.Message }

// NewError 构造业务错误。
func NewError(code string, status int, message string) *Error {
	return &Error{Code: code, Message: message, Status: status}
}

// 预定义业务错误。
var (
	ErrBadRequest    = NewError("BAD_REQUEST", http.StatusBadRequest, "请求参数不合法")
	ErrForbidden     = NewError("FORBIDDEN", http.StatusForbidden, "权限不足")
	ErrRoomNotFound  = NewError("ROOM_NOT_FOUND", http.StatusNotFound, "房间不存在")
	ErrRoomClosed    = NewError("ROOM_CLOSED", http.StatusGone, "房间已关闭")
	ErrRoomFull      = NewError("ROOM_FULL", http.StatusConflict, "房间人数已满")
	ErrMuted         = NewError("MUTED", http.StatusForbidden, "你已被禁言")
	ErrNotController = NewError("NOT_CONTROLLER", http.StatusForbidden, "你不是当前控制者")
	ErrMemberMissing = NewError("ROOM_NOT_FOUND", http.StatusNotFound, "成员不在房间内")
	ErrNotJoined     = NewError("FORBIDDEN", http.StatusForbidden, "尚未获得该房间的进房资格")
)

// Envelope WS 信封：{"t":..., "d":..., "ts":...}。
type Envelope struct {
	T  string      `json:"t"`
	D  interface{} `json:"d,omitempty"`
	TS int64       `json:"ts"`
}

// Conn 房间成员的 WS 连接抽象（由 api 层实现，测试可替换）。
// Send 必须非阻塞（内部队列满时丢弃），返回错误表示连接已关闭。
type Conn interface {
	Send(t string, d interface{}) error
	// SendAndClose 先发送一条消息再关闭连接（踢人 / 房间关闭）。
	SendAndClose(t string, d interface{}) error
	// Close 关闭连接。
	Close() error
	UserID() string
}

// Member 成员对外结构（协议 4.2）。
type Member struct {
	UserID       string `json:"userId"`
	Username     string `json:"username"`
	Role         string `json:"role"`
	MicOn        bool   `json:"micOn"`
	Muted        bool   `json:"muted"`
	IsController bool   `json:"isController"`
	Quality      string `json:"quality"`
	Device       string `json:"device,omitempty"`
}

// roomMember 成员内部结构（含连接）。
type roomMember struct {
	Member
	conn     Conn
	joinedAt int64
}

// public 返回不含连接的副本。
func (m *roomMember) public() Member { return m.Member }

// pendingMember HTTP 进房资格（等待 WS join 消费）。
type pendingMember struct {
	username string
	device   string
	role     string
	quality  string
	muted    bool
	expires  int64
}

// RoomInfo 房间元数据（HTTP /api/rooms/{id} 与快照内嵌）。
type RoomInfo struct {
	RoomID           string `json:"roomId"`
	Code             string `json:"code,omitempty"`
	HostID           string `json:"hostId"`
	HostName         string `json:"hostName"`
	Title            string `json:"title,omitempty"`
	MaxOriginalLayer string `json:"maxOriginalLayer"`
	CreatedAt        int64  `json:"createdAt"`
	MemberCount      int    `json:"memberCount"`
}

// ScreenInfo 房主屏幕信息（用于房客端预布局视频区域）。
type ScreenInfo struct {
	Width       int     `json:"width"`
	Height      int     `json:"height"`
	RefreshRate float64 `json:"refreshRate,omitempty"`
}

// Snapshot room.snapshot 的 d。
//
// 为兼容 PROTOCOL.md 4.2（{room, members, chatHistory, controllerId}）与
// docs/SHARED-API.md 的扁平 RoomSnapshot，这里同时提供嵌套 room 与扁平字段；
// 两者是同一份数据，客户端任选其一。
type Snapshot struct {
	RoomID           string         `json:"roomId"`
	Code             string         `json:"code,omitempty"`
	HostID           string         `json:"hostId"`
	HostName         string         `json:"hostName"`
	Title            string         `json:"title,omitempty"`
	MaxOriginalLayer string         `json:"maxOriginalLayer"`
	CreatedAt        int64          `json:"createdAt"`
	MemberCount      int            `json:"memberCount"`
	Room             RoomInfo       `json:"room"`
	Members          []Member       `json:"members"`
	ChatHistory      []chat.Message `json:"chatHistory"`
	ControllerID     *string        `json:"controllerId"`
	Layers           []string       `json:"layers"`
	HostScreen       *ScreenInfo    `json:"hostScreen,omitempty"`
}

// MemberPatch member.updated 的 patch。
type MemberPatch struct {
	MicOn        *bool   `json:"micOn,omitempty"`
	Muted        *bool   `json:"muted,omitempty"`
	Quality      *string `json:"quality,omitempty"`
	IsController *bool   `json:"isController,omitempty"`
}

// MemberUpdated member.updated 的 d。
type MemberUpdated struct {
	UserID string      `json:"userId"`
	Patch  MemberPatch `json:"patch"`
}

// MemberJoined member.joined 的 d。
type MemberJoined struct {
	Member Member `json:"member"`
}

// MemberLeft member.left 的 d。
type MemberLeft struct {
	UserID string `json:"userId"`
	Reason string `json:"reason,omitempty"`
}

// ChatMessage chat.message 的 d。
type ChatMessage struct {
	Message chat.Message `json:"message"`
}

// HostState host.state 的 d。
type HostState struct {
	MaxOriginalLayer string      `json:"maxOriginalLayer"`
	Publishing       bool        `json:"publishing"`
	Layers           []string    `json:"layers"`
	Screen           *ScreenInfo `json:"screen,omitempty"`
}

// QualityChanged quality.changed 的 d。
type QualityChanged struct {
	UserID string `json:"userId"`
	Layer  string `json:"layer"`
	Reason string `json:"reason"` // user | auto | ceiling
}

// ControlGranted control.granted 的 d。
type ControlGranted struct {
	ControllerID   string `json:"controllerId"`
	ControllerName string `json:"controllerName"`
}

// ControlRevoked control.revoked 的 d。
type ControlRevoked struct {
	By string `json:"by"`
}

// ModerationMuted moderation.muted 的 d。
type ModerationMuted struct {
	Muted bool   `json:"muted"`
	By    string `json:"by"`
}

// ModerationKicked moderation.kicked 的 d。
type ModerationKicked struct {
	By     string `json:"by"`
	Reason string `json:"reason"`
}

// RoomClosed room.closed 的 d。
type RoomClosed struct {
	Reason string `json:"reason"`
}

// WS 消息类型常量（协议第 4 节）。
const (
	TSReady        = "ready"
	TSSnapshot     = "room.snapshot"
	TSMemberJoined = "member.joined"
	TSMemberLeft   = "member.left"
	TSMemberUpdate = "member.updated"
	TSChatMessage  = "chat.message"
	TSKicked       = "moderation.kicked"
	TSMuted        = "moderation.muted"
	TSControlGrant = "control.granted"
	TSControlRev   = "control.revoked"
	TSQuality      = "quality.changed"
	TSHostState    = "host.state"
	TSRoomClosed   = "room.closed"
	TSError        = "error"
	TSPong         = "pong"
	TSSignal       = "rtc.signal"

	// 客户端 → 服务端
	TCRJoin       = "join"
	TCRLeave      = "leave"
	TCRChat       = "chat.send"
	TCRMic        = "mic.state"
	TCRQuality    = "quality.set"
	TCRControl    = "control.event"
	TCRSignal     = "rtc.signal"
	TCRHostScreen = "host.screen"
	TCRPing       = "ping"
)

// layersToStrings 把 rtc.Layer 列表转字符串列表。
func layersToStrings(in []rtc.Layer) []string {
	out := make([]string, 0, len(in))
	for _, l := range in {
		out = append(out, string(l))
	}
	return out
}
