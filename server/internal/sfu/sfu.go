// Package sfu 实现「快享 Quick Share」的服务端媒体层（Selective Forwarding Unit）。
//
// 拓扑（见 docs/PROTOCOL.md 第 5 节）：
//
//	房主: pub PeerConnection（客户端 offer / 服务端 answer，收视频 simulcast + 系统声音 + 麦克风）
//	      sub PeerConnection（服务端 offer / 客户端 answer，把其他人的音频推给房主）
//	房客: sub PeerConnection（必须）；pub 在客户端要开麦时才惰性创建（客户端 offer）
//
// 所有 PeerConnection 共享同一个 UDP socket（ice.UDPMux），NAT 1:1 由
// SettingEngine.SetNAT1To1IPs 处理；受限运行环境下的网卡枚举在 internal/ice 里解决。
//
// 转发模型：pub 侧每条远端 RTP 流（每条视频 rid / 每条音频 label）由一个读循环
// 扇出（fan-out）给当前绑定它的订阅者；订阅者每个发布者只有一条本地视频轨
// （层切换 = 换转发源，不重建 PeerConnection）和每条音频一条本地轨。
package sfu

import (
	"context"
	"errors"
	"fmt"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/pion/rtcp"
	"github.com/pion/rtp"
	"github.com/pion/webrtc/v4"

	"quickshare/server/internal/rtc"

	qsice "quickshare/server/internal/ice"
	qsturn "quickshare/server/internal/turn"
)

// 对外错误。
var (
	ErrClosed           = errors.New("sfu: server closed")
	ErrParticipant      = errors.New("sfu: participant not found")
	ErrLayerUnavailable = errors.New("sfu: layer unavailable")
	ErrNotSubscribed    = errors.New("sfu: not subscribed")
	ErrInvalidSignal    = errors.New("sfu: invalid signal")
)

const (
	videoLabel   = "video"
	audioSystem  = "system"
	audioMic     = "mic"
	statsPeriod  = 2 * time.Second
	receiveMTU   = 1500
	offerTimeout = 20 * time.Second
)

var defaultLayers = []rtc.LayerSpec{
	{ID: rtc.LayerQ, Name: "原画", MaxHeight: 2160, MaxFPS: 120, BitrateKbps: 30000},
	{ID: rtc.LayerHD, Name: "高清", MaxHeight: 1080, MaxFPS: 60, BitrateKbps: 8000},
	{ID: rtc.LayerSD, Name: "流畅", MaxHeight: 720, MaxFPS: 30, BitrateKbps: 2500},
}

// server 是 rtc.Server 的实现。
type server struct {
	cfg rtc.Config
	ev  rtc.Events

	api     *webrtc.API
	stack   *qsice.Stack
	turnSrv *qsturn.Server

	layerOrder []rtc.Layer
	layerSpec  map[rtc.Layer]rtc.LayerSpec

	ctx    context.Context
	cancel context.CancelFunc
	wg     sync.WaitGroup

	mu       sync.RWMutex
	parts    map[string]*participant
	started  bool
	closed   bool
	stopOnce sync.Once
}

// New 创建媒体服务器。所有网络资源（单 UDP 端口）在此完成绑定；TURN 在 Start 时启动。
// rewritePort 把 SDP / ICE 候选中的媒体端口从监听端口改写为对外端口。
// 用于 NAT 端口映射（例如内部 40000 → 外部 40001，且网关保持源端口）。
func (s *server) rewritePort(sdp string) string {
	from, to := s.cfg.MediaUDPPort, s.cfg.MediaAdvertisePort
	if to <= 0 || to == from {
		return sdp
	}
	lines := strings.Split(sdp, "\r\n")
	for i, line := range lines {
		if !strings.HasPrefix(line, "a=candidate:") {
			continue
		}
		if !strings.Contains(line, s.cfg.PublicIP) {
			continue
		}
		lines[i] = rewriteCandidateLine(line, from, to)
	}
	return strings.Join(lines, "\r\n")
}

func (s *server) rewriteCandidate(cand string) string {
	from, to := s.cfg.MediaUDPPort, s.cfg.MediaAdvertisePort
	if to <= 0 || to == from || cand == "" {
		return cand
	}
	if !strings.Contains(cand, s.cfg.PublicIP) {
		return cand
	}
	return rewriteCandidateLine(cand, from, to)
}

func rewriteCandidateLine(line string, from, to int) string {
	// candidate:foundation component transport priority ip port typ ...
	fields := strings.Split(line, " ")
	for i, f := range fields {
		if i > 0 && f == strconv.Itoa(from) {
			fields[i] = strconv.Itoa(to)
			return strings.Join(fields, " ")
		}
	}
	return line
}

func New(cfg rtc.Config, ev rtc.Events) (rtc.Server, error) {
	if ev == nil {
		return nil, errors.New("sfu: nil events")
	}
	if cfg.BindAddress == "" {
		cfg.BindAddress = "0.0.0.0"
	}
	if cfg.MediaUDPPort < 0 || cfg.MediaUDPPort > 65535 {
		return nil, fmt.Errorf("sfu: invalid media udp port %d", cfg.MediaUDPPort)
	}
	if len(cfg.Layers) == 0 {
		cfg.Layers = defaultLayers
	}

	s := &server{
		cfg:        cfg,
		ev:         ev,
		layerOrder: make([]rtc.Layer, 0, len(cfg.Layers)),
		layerSpec:  make(map[rtc.Layer]rtc.LayerSpec, len(cfg.Layers)),
		parts:      make(map[string]*participant),
	}
	for _, l := range cfg.Layers {
		s.layerOrder = append(s.layerOrder, l.ID)
		s.layerSpec[l.ID] = l
	}

	stack, err := qsice.NewUDPStack(cfg.BindAddress, cfg.MediaUDPPort, cfg.PublicIP)
	if err != nil {
		return nil, fmt.Errorf("sfu: %w", err)
	}
	s.stack = stack

	se := webrtc.SettingEngine{}
	loopback := false
	if addr := stack.LocalAddr(); addr != nil && addr.IP.IsLoopback() {
		loopback = true
	}
	stack.ApplyTo(&se, cfg.PublicIP, loopback)

	me := &webrtc.MediaEngine{}
	if err := me.RegisterDefaultCodecs(); err != nil {
		_ = stack.Close()

		return nil, fmt.Errorf("sfu: register codecs: %w", err)
	}

	s.api = webrtc.NewAPI(webrtc.WithMediaEngine(me), webrtc.WithSettingEngine(se))
	s.ctx, s.cancel = context.WithCancel(context.Background())

	return s, nil
}

// Start 启动 TURN 与统计循环。ctx 取消等价于 Close。
func (s *server) Start(ctx context.Context) error {
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()

		return ErrClosed
	}
	if s.started {
		s.mu.Unlock()

		return errors.New("sfu: already started")
	}
	s.started = true
	s.mu.Unlock()

	if ctx != nil {
		// 注意：不能把该 goroutine 计入 s.wg —— Close 内部会 wg.Wait()，
		// 而 ctx 取消正是触发 Close 的来源之一，计入会自死锁。
		go func() {
			select {
			case <-ctx.Done():
				_ = s.Close()
			case <-s.ctx.Done():
			}
		}()
	}

	if s.cfg.TurnSecret != "" {
		turnSrv, err := qsturn.Start(qsturn.Config{
			BindAddress: s.cfg.BindAddress,
			PublicIP:    s.cfg.PublicIP,
			Port:        s.cfg.TurnPort,
			Secret:      s.cfg.TurnSecret,
		})
		if err != nil {
			// TURN 是兜底能力，失败不阻塞媒体主链路。
			s.ev.OnError("", fmt.Errorf("sfu: embedded turn: %w", err))
		} else {
			s.mu.Lock()
			if s.closed {
				s.mu.Unlock()
				_ = turnSrv.Close()
			} else {
				s.turnSrv = turnSrv
				s.mu.Unlock()
			}
		}
	}

	s.wg.Add(1)
	go s.statsLoop()

	return nil
}

// Close 关闭所有 PeerConnection、转发循环与网络资源。
func (s *server) Close() error {
	s.stopOnce.Do(func() {
		s.mu.Lock()
		s.closed = true
		parts := make([]*participant, 0, len(s.parts))
		for _, p := range s.parts {
			parts = append(parts, p)
		}
		s.parts = make(map[string]*participant)
		s.mu.Unlock()

		for _, p := range parts {
			p.close()
		}

		s.cancel()

		s.mu.Lock()
		turnSrv := s.turnSrv
		s.turnSrv = nil
		s.mu.Unlock()
		if turnSrv != nil {
			_ = turnSrv.Close()
		}

		s.wg.Wait()

		_ = s.stack.Close()
	})

	return nil
}

// AddParticipant 注册参与者（host 同时建立 pub+sub；viewer 先只建 sub）。
func (s *server) AddParticipant(p rtc.Participant) error {
	if p.ID == "" {
		return errors.New("sfu: empty participant id")
	}
	if p.Role != rtc.RoleHost && p.Role != rtc.RoleViewer {
		return fmt.Errorf("sfu: invalid role %q", p.Role)
	}

	s.mu.RLock()
	closed := s.closed
	_, exists := s.parts[p.ID]
	s.mu.RUnlock()
	if closed {
		return ErrClosed
	}
	if exists {
		return fmt.Errorf("sfu: participant %q already exists", p.ID)
	}

	pt := &participant{
		id:        p.ID,
		meta:      p,
		srv:       s,
		video:     make(map[rtc.Layer]*videoSource),
		audio:     make(map[string]*audioSource),
		subs:      make(map[string]*subscription),
		observers: make(map[string]*subscription),
	}
	// 先完成 PeerConnection 初始化，再发布到路由表，避免其他 goroutine 看到半初始化状态。
	if err := pt.init(); err != nil {
		return err
	}

	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		pt.close()

		return ErrClosed
	}
	if _, ok := s.parts[p.ID]; ok {
		s.mu.Unlock()
		pt.close()

		return fmt.Errorf("sfu: participant %q already exists", p.ID)
	}
	s.parts[p.ID] = pt
	s.mu.Unlock()

	return nil
}

// RemoveParticipant 移除参与者并清理其订阅关系/发布源。
func (s *server) RemoveParticipant(id string) error {
	s.mu.Lock()
	pt, ok := s.parts[id]
	if ok {
		delete(s.parts, id)
	}
	s.mu.Unlock()

	if !ok {
		return fmt.Errorf("%w: %s", ErrParticipant, id)
	}
	pt.close()

	return nil
}

// HandleSignal 处理客户端上报的 pub/sub 信令。
func (s *server) HandleSignal(participantID string, sig rtc.Signal) error {
	pt := s.get(participantID)
	if pt == nil {
		return fmt.Errorf("%w: %s", ErrParticipant, participantID)
	}

	switch sig.Peer {
	case "pub":
		return pt.handlePubSignal(sig)
	case "sub":
		return pt.handleSubSignal(sig)
	default:
		return fmt.Errorf("%w: peer %q", ErrInvalidSignal, sig.Peer)
	}
}

// Subscribe 让 subscriberID 订阅 publisherID 的全部音频 +（若有）按 layer 的视频。
func (s *server) Subscribe(subscriberID, publisherID string, layer rtc.Layer) error {
	if subscriberID == publisherID {
		return errors.New("sfu: cannot subscribe self")
	}
	subscriber := s.get(subscriberID)
	if subscriber == nil {
		return fmt.Errorf("%w: %s", ErrParticipant, subscriberID)
	}
	publisher := s.get(publisherID)
	if publisher == nil {
		return fmt.Errorf("%w: %s", ErrParticipant, publisherID)
	}

	sub := subscriber.subscription(publisherID)
	if sub == nil {
		sub = newSubscription(s, subscriber, publisherID)
		subscriber.mu.Lock()
		if subscriber.closed {
			subscriber.mu.Unlock()

			return ErrClosed
		}
		subscriber.subs[publisherID] = sub
		subscriber.mu.Unlock()

		publisher.mu.Lock()
		publisher.observers[subscriberID] = sub
		publisher.mu.Unlock()
	}

	if layer != "" {
		sub.mu.Lock()
		sub.requested = layer
		sub.mu.Unlock()
	}

	// 挂接发布端已有轨道（后续新轨道由 onVideoSource/onAudioSource 挂接）。
	sub.attachExisting()

	return nil
}

// Unsubscribe 取消订阅并清理订阅者 PeerConnection 上的本地轨道。
func (s *server) Unsubscribe(subscriberID, publisherID string) error {
	subscriber := s.get(subscriberID)
	if subscriber == nil {
		return fmt.Errorf("%w: %s", ErrParticipant, subscriberID)
	}
	sub := subscriber.subscription(publisherID)
	if sub == nil {
		return nil
	}
	subscriber.mu.Lock()
	delete(subscriber.subs, publisherID)
	subscriber.mu.Unlock()

	if publisher := s.get(publisherID); publisher != nil {
		publisher.mu.Lock()
		delete(publisher.observers, subscriberID)
		publisher.mu.Unlock()
	}
	sub.detach()

	return nil
}

// SetLayer 切换订阅者的视频转发层；publisherID 为空表示该订阅者唯一的视频发布者。
func (s *server) SetLayer(subscriberID, publisherID string, layer rtc.Layer) error {
	subscriber := s.get(subscriberID)
	if subscriber == nil {
		return fmt.Errorf("%w: %s", ErrParticipant, subscriberID)
	}

	var sub *subscription
	if publisherID == "" {
		subscriber.mu.Lock()
		for _, candidate := range subscriber.subs {
			if candidate.hasVideoSource() {
				sub = candidate

				break
			}
		}
		subscriber.mu.Unlock()
		if sub == nil {
			return ErrNotSubscribed
		}
		publisherID = sub.pubID
	} else {
		sub = subscriber.subscription(publisherID)
		if sub == nil {
			return fmt.Errorf("%w: %s -> %s", ErrNotSubscribed, subscriberID, publisherID)
		}
	}

	publisher := s.get(publisherID)
	if publisher == nil {
		return fmt.Errorf("%w: %s", ErrParticipant, publisherID)
	}

	want := layer
	if want == "" || want == rtc.LayerAuto {
		want = s.highestLayer(publisher)
		if want == "" {
			return ErrLayerUnavailable
		}
	} else if s.layerSpecFor(want).ID == "" {
		return fmt.Errorf("%w: unknown %q", ErrLayerUnavailable, layer)
	}

	publisher.mu.Lock()
	src := publisher.video[want]
	if src == nil {
		next := s.highestLayerLocked(publisher)
		publisher.mu.Unlock()

		return fmt.Errorf("%w: %q (available=%v)", ErrLayerUnavailable, want, next)
	}
	publisher.mu.Unlock()

	if err := sub.bindVideo(src, want); err != nil {
		return err
	}
	// 切层/新绑定都向发布端要关键帧，避免新层首帧等待。
	s.requestPLI(publisher, src)

	return nil
}

// PublishState 返回发布端当前状态。
func (s *server) PublishState(participantID string) rtc.PublishState {
	pt := s.get(participantID)
	if pt == nil {
		return rtc.PublishState{}
	}

	return pt.publishState()
}

// Stats 返回订阅统计（最近一次 2s 采样）。
func (s *server) Stats(subscriberID, publisherID string) rtc.Stats {
	subscriber := s.get(subscriberID)
	if subscriber == nil {
		return rtc.Stats{}
	}
	sub := subscriber.subscription(publisherID)
	if sub == nil {
		return rtc.Stats{}
	}
	sub.mu.Lock()
	defer sub.mu.Unlock()

	return sub.stats
}

// Layers 返回发布端可用视频层（高→低）。
func (s *server) Layers(participantID string) []rtc.Layer {
	pt := s.get(participantID)
	if pt == nil {
		return nil
	}

	return pt.layers()
}

// ---------- 内部工具 ----------

func (s *server) get(id string) *participant {
	s.mu.RLock()
	defer s.mu.RUnlock()

	return s.parts[id]
}

func (s *server) layerRank(l rtc.Layer) int {
	for i, id := range s.layerOrder {
		if id == l {
			return i
		}
	}

	return len(s.layerOrder)
}

func (s *server) layerSpecFor(l rtc.Layer) rtc.LayerSpec {
	if spec, ok := s.layerSpec[l]; ok {
		return spec
	}

	return rtc.LayerSpec{}
}

func (s *server) highestLayer(pt *participant) rtc.Layer {
	pt.mu.Lock()
	defer pt.mu.Unlock()

	return s.highestLayerLocked(pt)
}

func (s *server) highestLayerLocked(pt *participant) rtc.Layer {
	for _, l := range s.layerOrder {
		if _, ok := pt.video[l]; ok {
			return l
		}
	}

	return ""
}

// normalizeLayer 把 rid 映射为协议层："q"/"hd"/"sd"，空 rid（单层发布）按 q 处理。
func normalizeLayer(rid string) rtc.Layer {
	switch rtc.Layer(rid) {
	case rtc.LayerQ, rtc.LayerHD, rtc.LayerSD:
		return rtc.Layer(rid)
	case "":
		return rtc.LayerQ
	default:
		return rtc.LayerQ
	}
}

func (s *server) emitPublishState(pt *participant) {
	if pt == nil {
		return
	}
	st := pt.publishState()
	s.ev.OnPublishState(pt.id, st)
}

func (s *server) requestPLI(pt *participant, src *videoSource) {
	if pt == nil || src == nil || src.track == nil {
		return
	}
	pt.mu.Lock()
	pub := pt.pub
	pt.mu.Unlock()
	if pub == nil {
		return
	}
	if err := pub.pc.WriteRTCP([]rtcp.Packet{&rtcp.PictureLossIndication{
		MediaSSRC: uint32(src.track.SSRC()), //nolint:gosec // SSRC 为 32 位
	}}); err != nil {
		s.ev.OnError(pt.id, fmt.Errorf("sfu: send PLI: %w", err))
	}
}

// resolveAudioRole 在客户端没有给出明确 track id 提示时，按 SDP 顺序推断音频用途。
func resolveAudioRole(hint string, hasVideo bool, audioIndex int) string {
	switch {
	case hint == audioSystem || hint == audioMic:
		return hint
	case containsFold(hint, audioSystem):
		return audioSystem
	case containsFold(hint, audioMic):
		return audioMic
	case hasVideo && audioIndex == 0:
		return audioSystem
	default:
		return audioMic
	}
}

func containsFold(haystack, needle string) bool {
	if len(needle) == 0 || len(haystack) < len(needle) {
		return false
	}
	for i := 0; i+len(needle) <= len(haystack); i++ {
		match := true
		for j := 0; j < len(needle); j++ {
			a := haystack[i+j]
			b := needle[j]
			if 'A' <= a && a <= 'Z' {
				a += 'a' - 'A'
			}
			if 'A' <= b && b <= 'Z' {
				b += 'a' - 'A'
			}
			if a != b {
				match = false

				break
			}
		}
		if match {
			return true
		}
	}

	return false
}

// sortLayers 按配置顺序（高→低）排序。
func sortLayers(in []rtc.Layer, order []rtc.Layer) []rtc.Layer {
	rank := make(map[rtc.Layer]int, len(order))
	for i, l := range order {
		rank[l] = i
	}
	out := append([]rtc.Layer(nil), in...)
	sort.SliceStable(out, func(i, j int) bool { return rank[out[i]] < rank[out[j]] })

	return out
}

// stripHeaderExtensions 去掉发布端连接的 RTP 头扩展（mid/rid 等）。
//
// 这些扩展 ID 是发布端连接协商的，直接转发到订阅端连接会污染其扩展解析。
func stripHeaderExtensions(pkt *rtp.Packet) {
	pkt.Header.Extension = false
	pkt.Header.Extensions = nil
	pkt.Header.Padding = false
	pkt.PaddingSize = 0
}

func addAtomic(p *int64, n int) { atomic.AddInt64(p, int64(n)) }
