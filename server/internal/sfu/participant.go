package sfu

import (
	"errors"
	"fmt"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/pion/rtcp"
	"github.com/pion/rtp"
	"github.com/pion/sdp/v3"
	"github.com/pion/webrtc/v4"

	"quickshare/server/internal/rtc"
)

// signalState 串行化"本地候选先于 SDP 发送"与"远端候选先于远端描述设置"两种时序问题。
type signalState struct {
	mu sync.Mutex

	outReady   bool
	outPending []webrtc.ICECandidateInit

	inRemoteSet bool
	inPending   []webrtc.ICECandidateInit
}

// addOut 缓存本地候选；ready 后返回 true 表示可以立即发送。
func (st *signalState) addOut(c webrtc.ICECandidateInit) bool {
	st.mu.Lock()
	defer st.mu.Unlock()

	if !st.outReady {
		st.outPending = append(st.outPending, c)

		return false
	}

	return true
}

// markOutReady 标记 SDP 已发出，返回需要补发的候选。
func (st *signalState) markOutReady() []webrtc.ICECandidateInit {
	st.mu.Lock()
	defer st.mu.Unlock()
	st.outReady = true
	pending := st.outPending
	st.outPending = nil

	return pending
}

// addIn 缓存远端候选；远端描述已设置时返回 true 表示可以立即 AddICECandidate。
func (st *signalState) addIn(c webrtc.ICECandidateInit) bool {
	st.mu.Lock()
	defer st.mu.Unlock()

	if !st.inRemoteSet {
		st.inPending = append(st.inPending, c)

		return false
	}

	return true
}

// markInReady 标记远端描述已设置，返回需要补加的候选。
func (st *signalState) markInReady() []webrtc.ICECandidateInit {
	st.mu.Lock()
	defer st.mu.Unlock()
	st.inRemoteSet = true
	pending := st.inPending
	st.inPending = nil

	return pending
}

// pubConn 是服务端接收客户端推流的 PeerConnection（客户端 offer / 服务端 answer）。
type pubConn struct {
	pc    *webrtc.PeerConnection
	state signalState

	rolesMu    sync.Mutex
	audioRoles map[uint32]string
	audioOrder []string
	audioUsed  map[string]bool
	audioSeen  int
	hasVideo   bool
}

// subConn 是服务端向客户端推流的 PeerConnection（服务端 offer / 客户端 answer）。
type subConn struct {
	pc    *webrtc.PeerConnection
	owner *participant
	state signalState

	negoCh   chan struct{}
	answerCh chan struct{}
	closeCh  chan struct{}
	closeOne sync.Once

	rttMu   sync.Mutex
	rtt     time.Duration
	lossPct float64
}

func (sc *subConn) isClosing() bool {
	select {
	case <-sc.closeCh:
		return true
	default:
		return false
	}
}

func (sc *subConn) requestNegotiation() {
	select {
	case sc.negoCh <- struct{}{}:
	default:
	}
}

func (sc *subConn) close() {
	sc.closeOne.Do(func() {
		close(sc.closeCh)
		_ = sc.pc.Close()
	})
}

func (sc *subConn) rttSnapshot() (time.Duration, float64) {
	sc.rttMu.Lock()
	defer sc.rttMu.Unlock()

	return sc.rtt, sc.lossPct
}

func (sc *subConn) updateRTT(rtt time.Duration, loss float64) {
	sc.rttMu.Lock()
	defer sc.rttMu.Unlock()
	if rtt > 0 {
		sc.rtt = rtt
	}
	if loss >= 0 {
		sc.lossPct = loss
	}
}

// participant 是媒体层中的一个参与者。
type participant struct {
	id   string
	meta rtc.Participant
	srv  *server

	mu        sync.Mutex
	pub       *pubConn
	sub       *subConn
	video     map[rtc.Layer]*videoSource
	audio     map[string]*audioSource
	subs      map[string]*subscription // 我作为订阅者：publisherID -> subscription
	observers map[string]*subscription // 别人订阅我：subscriberID -> subscription
	closed    bool
}

func (p *participant) init() error {
	sc, err := p.newSubConn()
	if err != nil {
		return err
	}
	p.sub = sc

	if p.meta.Role == rtc.RoleHost {
		pub, err := p.newPubConn()
		if err != nil {
			sc.close()

			return err
		}
		p.pub = pub
	}

	p.srv.wg.Add(1)
	go p.subLoop()

	return nil
}

func (p *participant) newSubConn() (*subConn, error) {
	pc, err := p.srv.api.NewPeerConnection(webrtc.Configuration{})
	if err != nil {
		return nil, fmt.Errorf("sfu: new sub peerconnection: %w", err)
	}
	sc := &subConn{
		pc:       pc,
		owner:    p,
		negoCh:   make(chan struct{}, 1),
		answerCh: make(chan struct{}, 1),
		closeCh:  make(chan struct{}),
	}
	pc.OnICECandidate(func(c *webrtc.ICECandidate) {
		if c == nil {
			return
		}
		p.onLocalCandidate("sub", c)
	})
	pc.OnConnectionStateChange(func(state webrtc.PeerConnectionState) {
		switch state {
		case webrtc.PeerConnectionStateFailed:
			p.srv.ev.OnError(p.id, errors.New("sfu: sub connection failed"))
		case webrtc.PeerConnectionStateConnected:
			// 连接建立后为每条本地视频轨要一次关键帧（发布端可能已开始发送但缺关键帧）。
			p.requestAllPLI()
		}
	})

	return sc, nil
}

func (p *participant) newPubConn() (*pubConn, error) {
	pc, err := p.srv.api.NewPeerConnection(webrtc.Configuration{})
	if err != nil {
		return nil, fmt.Errorf("sfu: new pub peerconnection: %w", err)
	}
	pub := &pubConn{
		pc:         pc,
		audioRoles: make(map[uint32]string),
		audioUsed:  make(map[string]bool),
	}
	pc.OnICECandidate(func(c *webrtc.ICECandidate) {
		if c == nil {
			return
		}
		p.onLocalCandidate("pub", c)
	})
	pc.OnTrack(func(track *webrtc.TrackRemote, _ *webrtc.RTPReceiver) {
		p.onPubTrack(track)
	})
	pc.OnConnectionStateChange(func(state webrtc.PeerConnectionState) {
		if state == webrtc.PeerConnectionStateFailed {
			p.srv.ev.OnError(p.id, errors.New("sfu: pub connection failed"))
		}
	})

	return pub, nil
}

// pubConn 返回当前 pub 连接（惰性创建的 viewer pub 可能在运行时出现）。
func (p *participant) pubConn() *pubConn {
	p.mu.Lock()
	defer p.mu.Unlock()

	return p.pub
}

func (p *participant) ensurePub() (*pubConn, error) {
	p.mu.Lock()
	defer p.mu.Unlock()

	if p.closed {
		return nil, ErrClosed
	}
	if p.pub != nil {
		return p.pub, nil
	}
	pub, err := p.newPubConn()
	if err != nil {
		return nil, err
	}
	p.pub = pub

	return pub, nil
}

// subLoop 是 sub 连接的协商循环：服务端始终是 offerer，一次只允许一个未完成 offer。
func (p *participant) subLoop() {
	defer p.srv.wg.Done()

	sc := p.sub
	for {
		select {
		case <-sc.negoCh:
		case <-sc.closeCh:
			return
		}

		if sc.isClosing() {
			return
		}
		offer, err := sc.pc.CreateOffer(nil)
		if err != nil {
			if sc.isClosing() {
				return
			}
			p.srv.ev.OnError(p.id, fmt.Errorf("sfu: create sub offer: %w", err))

			continue
		}
		if err := sc.pc.SetLocalDescription(offer); err != nil {
			if sc.isClosing() {
				return
			}
			p.srv.ev.OnError(p.id, fmt.Errorf("sfu: set sub local description: %w", err))

			continue
		}
		if err := p.srv.ev.OnSignal(p.id, rtc.Signal{
			Peer: "sub", Kind: "offer", SDP: p.srv.rewritePort(offer.SDP), Type: "offer",
		}); err != nil {
			p.srv.ev.OnError(p.id, fmt.Errorf("sfu: send sub offer: %w", err))
		}
		p.flushCandidates("sub")

		select {
		case <-sc.answerCh:
		case <-time.After(offerTimeout):
			p.srv.ev.OnError(p.id, errors.New("sfu: sub offer answer timeout"))
			// 回滚到 stable，允许后续重新协商。
			_ = sc.pc.SetLocalDescription(webrtc.SessionDescription{Type: webrtc.SDPTypeRollback})
		case <-sc.closeCh:
			return
		}
	}
}

// ---------- 信令 ----------

func (p *participant) handlePubSignal(sig rtc.Signal) error {
	pub, err := p.ensurePub()
	if err != nil {
		return err
	}

	switch sig.Kind {
	case "offer":
		desc := webrtc.SessionDescription{Type: webrtc.SDPTypeOffer, SDP: sig.SDP}
		if err := pub.pc.SetRemoteDescription(desc); err != nil {
			return fmt.Errorf("sfu: pub set remote description: %w", err)
		}
		pub.analyzeOffer(sig.SDP)
		for _, c := range pub.state.markInReady() {
			_ = pub.pc.AddICECandidate(c)
		}

		answer, err := pub.pc.CreateAnswer(nil)
		if err != nil {
			return fmt.Errorf("sfu: pub create answer: %w", err)
		}
		if err := pub.pc.SetLocalDescription(answer); err != nil {
			return fmt.Errorf("sfu: pub set local description: %w", err)
		}
		if err := p.srv.ev.OnSignal(p.id, rtc.Signal{
			Peer: "pub", Kind: "answer", SDP: p.srv.rewritePort(answer.SDP), Type: "answer",
		}); err != nil {
			return fmt.Errorf("sfu: send pub answer: %w", err)
		}
		p.flushCandidates("pub")

		return nil
	case "ice":
		return p.addRemoteICE("pub", sig)
	case "answer":
		return fmt.Errorf("%w: server never offers on pub", ErrInvalidSignal)
	default:
		return fmt.Errorf("%w: kind %q", ErrInvalidSignal, sig.Kind)
	}
}

func (p *participant) handleSubSignal(sig rtc.Signal) error {
	sc := p.sub
	if sc == nil {
		return ErrInvalidSignal
	}

	switch sig.Kind {
	case "answer":
		desc := webrtc.SessionDescription{Type: webrtc.SDPTypeAnswer, SDP: sig.SDP}
		if err := sc.pc.SetRemoteDescription(desc); err != nil {
			return fmt.Errorf("sfu: sub set remote description: %w", err)
		}
		for _, c := range sc.state.markInReady() {
			_ = sc.pc.AddICECandidate(c)
		}
		select {
		case sc.answerCh <- struct{}{}:
		default:
		}

		return nil
	case "ice":
		return p.addRemoteICE("sub", sig)
	case "offer":
		return fmt.Errorf("%w: server is offerer on sub", ErrInvalidSignal)
	default:
		return fmt.Errorf("%w: kind %q", ErrInvalidSignal, sig.Kind)
	}
}

func (p *participant) addRemoteICE(peer string, sig rtc.Signal) error {
	init := webrtc.ICECandidateInit{Candidate: sig.Candidate}
	if sig.SDPMid != "" {
		mid := sig.SDPMid
		init.SDPMid = &mid
	}
	init.SDPMLineIndex = sig.SDPMLineIndex

	var (
		pc    *webrtc.PeerConnection
		ready bool
	)
	switch peer {
	case "pub":
		pub, err := p.ensurePub()
		if err != nil {
			return err
		}
		pc = pub.pc
		ready = pub.state.addIn(init)
	case "sub":
		pc = p.sub.pc
		ready = p.sub.state.addIn(init)
	}

	if !ready {
		return nil
	}

	return pc.AddICECandidate(init)
}

func (p *participant) onLocalCandidate(peer string, c *webrtc.ICECandidate) {
	init := c.ToJSON()
	var ready bool
	switch peer {
	case "pub":
		pub := p.pubConn()
		if pub == nil {
			return
		}
		ready = pub.state.addOut(init)
	case "sub":
		if p.sub == nil {
			return
		}
		ready = p.sub.state.addOut(init)
	}
	if ready {
		p.sendICE(peer, init)
	}
}

func (p *participant) flushCandidates(peer string) {
	var pending []webrtc.ICECandidateInit
	switch peer {
	case "pub":
		if p.pub != nil {
			pending = p.pub.state.markOutReady()
		}
	case "sub":
		if p.sub != nil {
			pending = p.sub.state.markOutReady()
		}
	}
	for _, c := range pending {
		p.sendICE(peer, c)
	}
}

func (p *participant) sendICE(peer string, c webrtc.ICECandidateInit) {
	sig := rtc.Signal{Peer: peer, Kind: "ice", Candidate: p.srv.rewriteCandidate(c.Candidate), SDPMLineIndex: c.SDPMLineIndex}
	if c.SDPMid != nil {
		sig.SDPMid = *c.SDPMid
	}
	if err := p.srv.ev.OnSignal(p.id, sig); err != nil {
		p.srv.ev.OnError(p.id, fmt.Errorf("sfu: send ice: %w", err))
	}
}

// ---------- 发布端轨道 ----------

func (p *participant) onPubTrack(track *webrtc.TrackRemote) {
	switch track.Kind() {
	case webrtc.RTPCodecTypeVideo:
		layer := normalizeLayer(track.RID())
		p.addVideoSource(layer, track)
	case webrtc.RTPCodecTypeAudio:
		label := p.audioRoleFor(track)
		p.addAudioSource(label, track)
	}
}

func (p *participant) audioRoleFor(track *webrtc.TrackRemote) string {
	pub := p.pubConn()
	if pub == nil {
		return audioMic
	}
	pub.rolesMu.Lock()
	defer pub.rolesMu.Unlock()

	ssrc := uint32(track.SSRC()) //nolint:gosec // SSRC 为 32 位
	if role, ok := pub.audioRoles[ssrc]; ok {
		pub.audioUsed[role] = true

		return role
	}
	// 同一用途只会有一条轨；按 SDP m-line 顺序取第一个还没用过的用途。
	for _, role := range pub.audioOrder {
		if !pub.audioUsed[role] {
			pub.audioUsed[role] = true

			return role
		}
	}
	hint := track.ID() + " " + track.StreamID()
	role := resolveAudioRole(hint, pub.hasVideo, pub.audioSeen)
	pub.audioSeen++
	pub.audioUsed[role] = true

	return role
}

// addVideoSource 注册一个视频 rid 源（一个 rid 一条 TrackRemote），并挂接已有订阅者。
func (p *participant) addVideoSource(layer rtc.Layer, track *webrtc.TrackRemote) {
	src := &videoSource{pub: p, layer: layer, track: track, sinks: make(map[*subscription]struct{})}

	p.mu.Lock()
	if p.closed {
		p.mu.Unlock()

		return
	}
	if _, exists := p.video[layer]; exists {
		p.mu.Unlock()

		return
	}
	p.video[layer] = src
	observers := make([]*subscription, 0, len(p.observers))
	for _, sub := range p.observers {
		observers = append(observers, sub)
	}
	p.mu.Unlock()

	p.srv.wg.Add(1)
	go p.videoLoop(src)

	for _, sub := range observers {
		sub.onVideoSource(src)
	}

	p.srv.emitPublishState(p)
}

func (p *participant) videoLoop(src *videoSource) {
	defer p.srv.wg.Done()

	for {
		pkt, _, err := src.track.ReadRTP()
		if err != nil {
			p.onVideoEnded(src)

			return
		}
		stripHeaderExtensions(pkt)

		src.mu.Lock()
		sinks := make([]*subscription, 0, len(src.sinks))
		for sub := range src.sinks {
			sinks = append(sinks, sub)
		}
		src.mu.Unlock()

		for _, sub := range sinks {
			sub.writeVideo(src, pkt)
		}
	}
}

func (p *participant) onVideoEnded(src *videoSource) {
	p.mu.Lock()
	if p.closed {
		p.mu.Unlock()

		return
	}
	if cur, ok := p.video[src.layer]; ok && cur == src {
		delete(p.video, src.layer)
	}
	observers := make([]*subscription, 0, len(p.observers))
	for _, sub := range p.observers {
		observers = append(observers, sub)
	}
	p.mu.Unlock()

	for _, sub := range observers {
		sub.onVideoSourceGone(src)
	}

	p.srv.emitPublishState(p)
}

// addAudioSource 注册一条音频源（label: system/mic）。
func (p *participant) addAudioSource(label string, track *webrtc.TrackRemote) {
	src := &audioSource{pub: p, label: label, track: track, sinks: make(map[*subscription]struct{})}

	p.mu.Lock()
	if p.closed {
		p.mu.Unlock()

		return
	}
	if _, exists := p.audio[label]; exists {
		p.mu.Unlock()
		p.srv.ev.OnError(p.id, fmt.Errorf("sfu: duplicate audio label %q", label))

		return
	}
	p.audio[label] = src
	observers := make([]*subscription, 0, len(p.observers))
	for _, sub := range p.observers {
		observers = append(observers, sub)
	}
	p.mu.Unlock()

	p.srv.wg.Add(1)
	go p.audioLoop(src)

	for _, sub := range observers {
		sub.onAudioSource(src)
	}

	p.srv.emitPublishState(p)
}

func (p *participant) audioLoop(src *audioSource) {
	defer p.srv.wg.Done()

	for {
		pkt, _, err := src.track.ReadRTP()
		if err != nil {
			p.onAudioEnded(src)

			return
		}
		stripHeaderExtensions(pkt)

		src.mu.Lock()
		sinks := make([]*subscription, 0, len(src.sinks))
		for sub := range src.sinks {
			sinks = append(sinks, sub)
		}
		src.mu.Unlock()

		for _, sub := range sinks {
			sub.writeAudio(src, pkt)
		}
	}
}

func (p *participant) onAudioEnded(src *audioSource) {
	p.mu.Lock()
	if p.closed {
		p.mu.Unlock()

		return
	}
	if cur, ok := p.audio[src.label]; ok && cur == src {
		delete(p.audio, src.label)
	}
	p.mu.Unlock()

	p.srv.emitPublishState(p)
}

func (p *participant) requestAllPLI() {
	p.mu.Lock()
	pub := p.pub
	var srcs []*videoSource
	if pub != nil {
		for _, src := range p.video {
			srcs = append(srcs, src)
		}
	}
	p.mu.Unlock()

	if pub == nil {
		return
	}
	for _, src := range srcs {
		_ = pub.pc.WriteRTCP([]rtcp.Packet{&rtcp.PictureLossIndication{
			MediaSSRC: uint32(src.track.SSRC()), //nolint:gosec // SSRC 为 32 位
		}})
	}
}

// ---------- 查询 / 清理 ----------

func (p *participant) subscription(publisherID string) *subscription {
	p.mu.Lock()
	defer p.mu.Unlock()

	return p.subs[publisherID]
}

func (p *participant) publishState() rtc.PublishState {
	p.mu.Lock()
	defer p.mu.Unlock()

	st := rtc.PublishState{}
	if len(p.video) > 0 {
		st.Video = true
		for _, l := range p.srv.layerOrder {
			if _, ok := p.video[l]; ok {
				st.Layers = append(st.Layers, l)
			}
		}
		if len(st.Layers) > 0 {
			spec := p.srv.layerSpec[st.Layers[0]]
			st.MaxHeight = spec.MaxHeight
			st.MaxFPS = spec.MaxFPS
		}
	}
	if _, ok := p.audio[audioSystem]; ok {
		st.SystemAudio = true
		st.SystemAudioID = audioSystem
	}
	if _, ok := p.audio[audioMic]; ok {
		st.Mic = true
		st.MicID = audioMic
	}

	return st
}

func (p *participant) layers() []rtc.Layer {
	p.mu.Lock()
	defer p.mu.Unlock()

	out := make([]rtc.Layer, 0, len(p.video))
	for l := range p.video {
		out = append(out, l)
	}

	return sortLayers(out, p.srv.layerOrder)
}

func (p *participant) close() {
	p.mu.Lock()
	if p.closed {
		p.mu.Unlock()

		return
	}
	p.closed = true
	pub, sub := p.pub, p.sub
	subs := make([]*subscription, 0, len(p.subs))
	for _, sub := range p.subs {
		subs = append(subs, sub)
	}
	observers := make([]*subscription, 0, len(p.observers))
	for _, sub := range p.observers {
		observers = append(observers, sub)
	}
	p.subs = make(map[string]*subscription)
	p.observers = make(map[string]*subscription)
	p.video = make(map[rtc.Layer]*videoSource)
	p.audio = make(map[string]*audioSource)
	p.mu.Unlock()

	// 我发起的订阅：从发布者的 observers 中移除。
	for _, sub := range subs {
		if publisher := p.srv.get(sub.pubID); publisher != nil {
			publisher.mu.Lock()
			delete(publisher.observers, p.id)
			publisher.mu.Unlock()
		}
		sub.close()
	}
	// 别人对我的订阅：从对方 subs 中移除并清理本地轨。
	for _, sub := range observers {
		if subscriber := p.srv.get(sub.subID); subscriber != nil {
			subscriber.mu.Lock()
			delete(subscriber.subs, p.id)
			subscriber.mu.Unlock()
		}
		sub.close()
	}

	if sub != nil {
		sub.close()
	}
	if pub != nil {
		_ = pub.pc.Close()
	}
}

// ---------- 订阅 ----------

// videoSource 是一条远端视频 RTP 流（对应一个 rid）。
type videoSource struct {
	pub   *participant
	layer rtc.Layer
	track *webrtc.TrackRemote

	mu    sync.Mutex
	sinks map[*subscription]struct{}
}

func (src *videoSource) addSink(sub *subscription) {
	src.mu.Lock()
	src.sinks[sub] = struct{}{}
	src.mu.Unlock()
}

func (src *videoSource) removeSink(sub *subscription) {
	src.mu.Lock()
	delete(src.sinks, sub)
	src.mu.Unlock()
}

// audioSource 是一条远端音频 RTP 流（system 或 mic）。
type audioSource struct {
	pub   *participant
	label string
	track *webrtc.TrackRemote

	mu    sync.Mutex
	sinks map[*subscription]struct{}
}

func (src *audioSource) addSink(sub *subscription) {
	src.mu.Lock()
	src.sinks[sub] = struct{}{}
	src.mu.Unlock()
}

func (src *audioSource) removeSink(sub *subscription) {
	src.mu.Lock()
	delete(src.sinks, sub)
	src.mu.Unlock()
}

// trackBinding 是订阅端 PeerConnection 上的一条本地轨道。
type trackBinding struct {
	track  *webrtc.TrackLocalStaticRTP
	sender *webrtc.RTPSender
}

// subscription 表示 "subscriber 订阅 publisher"。
type subscription struct {
	srv    *server
	subID  string
	pubID  string
	sc     *subConn
	handle *participant

	mu        sync.Mutex
	closed    bool
	requested rtc.Layer // 用户请求（可能 auto/空）
	active    rtc.Layer // 当前实际转发的层
	video     *trackBinding
	vSrc      *videoSource
	audio     map[*audioSource]*trackBinding

	videoBytes int64 // atomic
	audioBytes int64 // atomic
	stats      rtc.Stats
}

func newSubscription(s *server, subscriber *participant, publisherID string) *subscription {
	return &subscription{
		srv:       s,
		subID:     subscriber.id,
		pubID:     publisherID,
		sc:        subscriber.sub,
		handle:    subscriber,
		requested: rtc.LayerAuto,
		audio:     make(map[*audioSource]*trackBinding),
	}
}

func (sub *subscription) hasVideoSource() bool {
	sub.mu.Lock()
	defer sub.mu.Unlock()

	return sub.vSrc != nil
}

// attachExisting 挂接发布端当前已有的全部轨道。
func (sub *subscription) attachExisting() {
	publisher := sub.srv.get(sub.pubID)
	if publisher == nil {
		return
	}

	publisher.mu.Lock()
	var videos []*videoSource
	for _, src := range publisher.video {
		videos = append(videos, src)
	}
	var audios []*audioSource
	for _, src := range publisher.audio {
		audios = append(audios, src)
	}
	publisher.mu.Unlock()

	for _, src := range audios {
		sub.onAudioSource(src)
	}
	for _, src := range videos {
		sub.onVideoSource(src)
	}
}

// onVideoSource 在发布端出现新 rid 源时调用：按 requested 决定是否绑定。
func (sub *subscription) onVideoSource(src *videoSource) {
	sub.mu.Lock()
	if sub.closed {
		sub.mu.Unlock()

		return
	}
	bind := false
	switch {
	case sub.vSrc == nil:
		bind = true
	case sub.requested == rtc.LayerAuto:
		// auto：始终追最高质量层。
		bind = sub.srv.layerRank(src.layer) < sub.srv.layerRank(sub.active)
	case sub.requested == src.layer:
		bind = true
	}
	sub.mu.Unlock()

	if !bind {
		return
	}
	if err := sub.bindVideo(src, src.layer); err != nil {
		sub.srv.ev.OnError(sub.subID, err)

		return
	}
	sub.srv.requestPLI(src.pub, src)
}

// onVideoSourceGone 在某个 rid 源结束时调用：若当前源没了则切到次优可用层。
func (sub *subscription) onVideoSourceGone(src *videoSource) {
	sub.mu.Lock()
	if sub.closed || sub.vSrc != src {
		sub.mu.Unlock()

		return
	}
	publisher := sub.srv.get(sub.pubID)
	requested := sub.requested
	sub.vSrc = nil
	atomic.StoreInt64(&sub.videoBytes, 0)
	sub.mu.Unlock()

	if publisher == nil {
		return
	}
	publisher.mu.Lock()
	var candidates []*videoSource
	for _, vs := range publisher.video {
		candidates = append(candidates, vs)
	}
	publisher.mu.Unlock()

	var pick *videoSource
	for _, vs := range candidates {
		switch {
		case requested == "" || requested == rtc.LayerAuto:
			if pick == nil || sub.srv.layerRank(vs.layer) < sub.srv.layerRank(pick.layer) {
				pick = vs
			}
		case requested == vs.layer:
			pick = vs
		}
	}
	if pick == nil && len(candidates) > 0 {
		pick = candidates[0]
	}
	if pick != nil {
		if err := sub.bindVideo(pick, pick.layer); err != nil {
			sub.srv.ev.OnError(sub.subID, err)
		}
	}
}

func (sub *subscription) onAudioSource(src *audioSource) {
	sub.mu.Lock()
	if sub.closed {
		sub.mu.Unlock()

		return
	}
	if _, ok := sub.audio[src]; ok {
		sub.mu.Unlock()

		return
	}
	track, sender, err := sub.addLocalTrack(src.track, src.label)
	if err != nil {
		sub.mu.Unlock()
		sub.srv.ev.OnError(sub.subID, err)

		return
	}
	sub.audio[src] = &trackBinding{track: track, sender: sender}
	sub.mu.Unlock()

	src.addSink(sub)
	sub.readRTCP(sender)
	sub.sc.requestNegotiation()
}

// bindVideo 绑定/切换视频转发源；同一订阅者只创建一条本地视频轨（不重建 PC）。
func (sub *subscription) bindVideo(src *videoSource, layer rtc.Layer) error {
	if src == nil {
		return ErrLayerUnavailable
	}

	sub.mu.Lock()
	if sub.closed {
		sub.mu.Unlock()

		return nil
	}
	needNego := false
	if sub.video == nil {
		track, sender, err := sub.addLocalTrack(src.track, videoLabel)
		if err != nil {
			sub.mu.Unlock()

			return err
		}
		sub.video = &trackBinding{track: track, sender: sender}
		needNego = true
	}
	old := sub.vSrc
	if old == src {
		sub.active = layer
		sub.mu.Unlock()

		return nil
	}
	sub.vSrc = src
	sub.active = layer
	sub.mu.Unlock()

	if old != nil {
		old.removeSink(sub)
	}
	src.addSink(sub)
	if needNego {
		sub.readRTCP(sub.video.sender)
		sub.sc.requestNegotiation()
	}

	return nil
}

// addLocalTrack 在 sub PC 上添加一条 sendonly 本地轨。
func (sub *subscription) addLocalTrack(remote *webrtc.TrackRemote, idSuffix string) (*webrtc.TrackLocalStaticRTP, *webrtc.RTPSender, error) {
	capability := remote.Codec().RTPCodecCapability
	track, err := webrtc.NewTrackLocalStaticRTP(capability, idSuffix, sub.pubID)
	if err != nil {
		return nil, nil, fmt.Errorf("sfu: new local track: %w", err)
	}
	transceiver, err := sub.sc.pc.AddTransceiverFromTrack(track, webrtc.RTPTransceiverInit{
		Direction: webrtc.RTPTransceiverDirectionSendonly,
	})
	if err != nil {
		return nil, nil, fmt.Errorf("sfu: add transceiver: %w", err)
	}

	return track, transceiver.Sender(), nil
}

// readRTCP 读取订阅端回传的 RTCP（RR），统计 RTT 与丢包率。
func (sub *subscription) readRTCP(sender *webrtc.RTPSender) {
	if sender == nil {
		return
	}
	sub.srv.wg.Add(1)
	go func() {
		defer sub.srv.wg.Done()
		for {
			pkts, _, err := sender.ReadRTCP()
			if err != nil {
				return
			}
			for _, pkt := range pkts {
				rr, ok := pkt.(*rtcp.ReceiverReport)
				if !ok {
					continue
				}
				for _, report := range rr.Reports {
					loss := float64(report.FractionLost) * 100 / 256
					sub.sc.updateRTT(rttFromReport(report), loss)
				}
			}
		}
	}()
}

func (sub *subscription) detach() {
	sub.mu.Lock()
	if sub.closed {
		sub.mu.Unlock()

		return
	}
	sub.closed = true
	var removals []*webrtc.RTPSender
	if sub.video != nil {
		removals = append(removals, sub.video.sender)
		sub.video = nil
	}
	for _, b := range sub.audio {
		removals = append(removals, b.sender)
	}
	sub.audio = make(map[*audioSource]*trackBinding)
	old := sub.vSrc
	sub.vSrc = nil
	sub.mu.Unlock()

	if old != nil {
		old.removeSink(sub)
	}
	removed := false
	for _, sender := range removals {
		if sender == nil {
			continue
		}
		if err := sub.sc.pc.RemoveTrack(sender); err == nil {
			removed = true
		}
	}
	if removed {
		sub.sc.requestNegotiation()
	}
}

// close 等价于 detach（订阅关系已从 map 移除），但不再发起无意义的重新协商。
func (sub *subscription) close() { sub.detach() }

func (sub *subscription) writeVideo(src *videoSource, pkt *rtp.Packet) {
	sub.mu.Lock()
	if sub.closed || sub.vSrc != src || sub.video == nil {
		sub.mu.Unlock()

		return
	}
	track := sub.video.track
	sub.mu.Unlock()

	if err := track.WriteRTP(pkt); err != nil {
		return
	}
	addAtomic(&sub.videoBytes, len(pkt.Payload)+12)
}

func (sub *subscription) writeAudio(src *audioSource, pkt *rtp.Packet) {
	sub.mu.Lock()
	if sub.closed {
		sub.mu.Unlock()

		return
	}
	binding := sub.audio[src]
	sub.mu.Unlock()
	if binding == nil {
		return
	}
	if err := binding.track.WriteRTP(pkt); err != nil {
		return
	}
	addAtomic(&sub.audioBytes, len(pkt.Payload)+12)
}

// ---------- SDP 分析 ----------

// analyzeOffer 从客户端 pub offer 中解析音频轨道用途（system/mic）。
//
// 浏览器不会在 SDP 里直接暴露 MediaStreamTrack.label，因此按以下优先级：
//  1. msid 的 track id / stream id 含 "system"/"mic" 提示（SDK 可用 SDP munging 稳定提供）；
//  2. 有视频（房主共享屏幕）时，第一个音频 m-line = 系统声音，其余 = 麦克风；
//  3. 否则（房客只推麦克风）全部按麦克风处理。
//
// 同时从 a=ssrc 属性建立 SSRC -> 用途映射，优先按 SSRC 归类。
func (pub *pubConn) analyzeOffer(raw string) {
	pub.rolesMu.Lock()
	defer pub.rolesMu.Unlock()

	pub.audioRoles = make(map[uint32]string)
	pub.audioOrder = nil
	pub.audioUsed = make(map[string]bool)
	pub.audioSeen = 0
	pub.hasVideo = false

	parsed := &sdp.SessionDescription{}
	if err := parsed.Unmarshal([]byte(raw)); err != nil {
		return
	}

	audioIndex := 0
	for _, md := range parsed.MediaDescriptions {
		if md.MediaName.Media == "video" {
			pub.hasVideo = true
		}
	}
	for _, md := range parsed.MediaDescriptions {
		if md.MediaName.Media != "audio" {
			continue
		}
		msid, _ := md.Attribute("msid")
		fields := strings.Fields(msid)
		hint := ""
		if len(fields) > 0 {
			hint = fields[0]
		}
		if len(fields) > 1 {
			hint = fields[1] + " " + hint
		}
		role := resolveAudioRole(hint, pub.hasVideo, audioIndex)
		pub.audioOrder = append(pub.audioOrder, role)

		for _, attr := range md.Attributes {
			if attr.Key != "ssrc" {
				continue
			}
			ssrcFields := strings.Fields(attr.Value)
			if len(ssrcFields) == 0 {
				continue
			}
			ssrc, err := strconv.ParseUint(ssrcFields[0], 10, 32)
			if err != nil {
				continue
			}
			pub.audioRoles[uint32(ssrc)] = role
		}
		audioIndex++
	}
}
