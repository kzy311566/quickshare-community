// Package rtc 定义媒体层（T2）与业务层（T3）之间的冻结契约。
//
// 该文件由 Lead 维护，T2/T3 只读。需要修改契约时先联系 Lead。
// 本文件不依赖 pion，避免编译期耦合；实现里做字符串 <-> 类型转换。
package rtc

import "context"

// Role 参与者角色。
type Role string

const (
	RoleHost   Role = "host"
	RoleViewer Role = "viewer"
)

// Layer 视频档位（同时也是 simulcast rid）。
type Layer string

const (
	LayerQ    Layer = "q"
	LayerHD   Layer = "hd"
	LayerSD   Layer = "sd"
	LayerAuto Layer = "auto"
)

// LayerSpec 档位参数，来自构建配置 quality.layers。
type LayerSpec struct {
	ID          Layer  `json:"id"`
	Name        string `json:"name"`
	MaxHeight   int    `json:"maxHeight"`
	MaxFPS      int    `json:"maxFps"`
	BitrateKbps int    `json:"bitrateKbps"`
}

// Config 媒体层配置（由业务层从 config/quickshare.config.json 注入）。
type Config struct {
	MediaUDPPort int // 单端口 UDP 复用，所有会话共用
	// MediaAdvertisePort 对外媒体端口（NAT 端口映射时与监听端口不同）：
	// 服务端在 SDP 候选里把 MediaUDPPort 改写为该端口。0 表示与监听端口一致。
	MediaAdvertisePort int
	TurnPort           int    // 内嵌 TURN 监听端口（UDP+TCP）
	PublicIP           string // 1:1 NAT 公网 IP；空表示服务器直接可达
	BindAddress        string // 默认 0.0.0.0
	TurnSecret         string // TURN HMAC 密钥；空则禁用 TURN
	Layers             []LayerSpec
}

// Signal WebRTC 信令。Peer 区分 pub/sub 两条 PeerConnection。
type Signal struct {
	Peer          string  `json:"peer"` // "pub" | "sub"
	Kind          string  `json:"kind"` // "offer" | "answer" | "ice"
	SDP           string  `json:"sdp,omitempty"`
	Type          string  `json:"type,omitempty"` // SDP: "offer" | "answer"
	Candidate     string  `json:"candidate,omitempty"`
	SDPMid        string  `json:"sdpMid,omitempty"`
	SDPMLineIndex *uint16 `json:"sdpMLineIndex,omitempty"`
}

// Participant 参与者元数据。
type Participant struct {
	ID       string `json:"id"`
	Username string `json:"username"`
	Role     Role   `json:"role"`
	Device   string `json:"device,omitempty"`
}

// PublishState 发布端当前实际发布了什么。
type PublishState struct {
	Video         bool    `json:"video"`
	SystemAudio   bool    `json:"systemAudio"`
	Mic           bool    `json:"mic"`
	Layers        []Layer `json:"layers"`        // 可用 rid，按高->低排序；空表示未发布视频
	MaxHeight     int     `json:"maxHeight"`     // 编码实际高度
	MaxFPS        int     `json:"maxFps"`        // 编码实际帧率
	SystemAudioID string  `json:"systemAudioId"` // 轨道标识，便于客户端匹配
	MicID         string  `json:"micId"`
}

// Stats 订阅质量统计。
type Stats struct {
	BitrateKbps int     `json:"bitrateKbps"`
	RTTMs       float64 `json:"rttMs"`
	LossPct     float64 `json:"lossPct"`
	Layer       Layer   `json:"layer"`
}

// Events 媒体层向业务层的回调。业务层负责投递到对应客户端的 WS。
type Events interface {
	// OnSignal 需要把信令发给 participantID 的客户端。
	OnSignal(participantID string, sig Signal) error
	// OnPublishState 发布端轨道/层变化（房主开始共享、房客开麦等）。
	OnPublishState(participantID string, st PublishState)
	// OnStats 订阅者统计（用于自适应降档）。
	OnStats(subscriberID, publisherID string, st Stats)
	// OnError 媒体层错误（不致命，业务层可记日志/提示）。
	OnError(participantID string, err error)
}

// Server 媒体服务器。线程安全。
type Server interface {
	Start(ctx context.Context) error
	Close() error

	// AddParticipant：host 会同时创建 pub + sub 两条 PeerConnection；viewer 只创建 sub。
	AddParticipant(p Participant) error
	RemoveParticipant(id string) error

	// HandleSignal 处理客户端上报的信令。
	HandleSignal(participantID string, sig Signal) error

	// Subscribe 让 subscriberID 订阅 publisherID：全部音频 + （若发布视频）按 layer 的视频。
	// layer 为空视为 LayerAuto（取可用最高层）。
	Subscribe(subscriberID, publisherID string, layer Layer) error
	Unsubscribe(subscriberID, publisherID string) error
	// SetLayer 切换视频层；publisherID 为空表示"该订阅者当前唯一视频发布者"。
	SetLayer(subscriberID, publisherID string, layer Layer) error

	// PublishState 返回发布端当前状态（未发布返回零值）。
	PublishState(participantID string) PublishState
	// Stats 返回订阅统计。
	Stats(subscriberID, publisherID string) Stats
	// Layers 返回发布端可用层。
	Layers(participantID string) []Layer
}
