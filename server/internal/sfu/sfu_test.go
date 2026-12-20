package sfu

import (
	"context"
	"fmt"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	pice "github.com/pion/ice/v4"
	"github.com/pion/rtp"
	"github.com/pion/sdp/v3"
	"github.com/pion/webrtc/v4"

	qsice "quickshare/server/internal/ice"
	"quickshare/server/internal/rtc"
)

const (
	hostID   = "host-1"
	viewerID = "viewer-1"
	viewer2  = "viewer-2"

	markerQ = 'Q'
	markerH = 'H'
	markerS = 'S'
	markerA = 'A' // system audio
	markerM = 'M' // mic
)

// ---------- 测试基础设施 ----------

type pubEvent struct {
	id string
	st rtc.PublishState
}

type statsEvent struct {
	subID string
	pubID string
	st    rtc.Stats
}

type testEvents struct {
	t *testing.T

	mu        sync.Mutex
	sinks     map[string]chan rtc.Signal
	icePorts  map[int]struct{}
	pubStates chan pubEvent
	stats     chan statsEvent
}

func newTestEvents(t *testing.T) *testEvents {
	return &testEvents{
		t:         t,
		sinks:     make(map[string]chan rtc.Signal),
		icePorts:  make(map[int]struct{}),
		pubStates: make(chan pubEvent, 64),
		stats:     make(chan statsEvent, 256),
	}
}

func (e *testEvents) register(id, peer string, ch chan rtc.Signal) {
	e.mu.Lock()
	e.sinks[id+"/"+peer] = ch
	e.mu.Unlock()
}

func (e *testEvents) OnSignal(id string, sig rtc.Signal) error {
	e.mu.Lock()
	ch := e.sinks[id+"/"+sig.Peer]
	if sig.Kind == "ice" {
		if port := candidatePort(sig.Candidate); port > 0 {
			e.icePorts[port] = struct{}{}
		}
	}
	e.mu.Unlock()
	if ch == nil {
		return nil
	}
	select {
	case ch <- sig:
	default:
	}

	return nil
}

func (e *testEvents) OnPublishState(id string, st rtc.PublishState) {
	select {
	case e.pubStates <- pubEvent{id: id, st: st}:
	default:
	}
}

func (e *testEvents) OnStats(subID, pubID string, st rtc.Stats) {
	select {
	case e.stats <- statsEvent{subID: subID, pubID: pubID, st: st}:
	default:
	}
}

func (e *testEvents) OnError(id string, err error) {
	e.t.Logf("sfu error [%s]: %v", id, err)
}

func (e *testEvents) waitPublishState(id string, cond func(rtc.PublishState) bool, timeout time.Duration) rtc.PublishState {
	deadline := time.After(timeout)
	for {
		select {
		case ev := <-e.pubStates:
			if ev.id == id && (cond == nil || cond(ev.st)) {
				return ev.st
			}
		case <-deadline:
			e.t.Fatalf("timeout waiting publish state for %s", id)
		}
	}
}

func (e *testEvents) ports() []int {
	e.mu.Lock()
	defer e.mu.Unlock()
	out := make([]int, 0, len(e.icePorts))
	for p := range e.icePorts {
		out = append(out, p)
	}

	return out
}

func candidatePort(candidate string) int {
	fields := strings.Fields(candidate)
	for i, f := range fields {
		if f == "UDP" || f == "udp" {
			if i+3 < len(fields) {
				if port, err := strconv.Atoi(fields[i+3]); err == nil {
					return port
				}
			}
		}
	}

	return 0
}

// testAPI 构造本机环回可用的 API（不走 anet，显式 127.0.0.1）。
func testAPI(t *testing.T) *webrtc.API {
	t.Helper()
	se := webrtc.SettingEngine{}
	se.SetNet(qsice.LoopbackNet())
	se.SetNetworkTypes([]webrtc.NetworkType{webrtc.NetworkTypeUDP4})
	se.SetIncludeLoopbackCandidate(true)
	se.SetICEMulticastDNSMode(pice.MulticastDNSModeDisabled)

	return webrtc.NewAPI(webrtc.WithSettingEngine(se))
}

func newTestServer(t *testing.T) (*server, *testEvents) {
	t.Helper()
	ev := newTestEvents(t)
	raw, err := New(rtc.Config{
		MediaUDPPort: 0, // 测试用：随机 UDP 端口
		BindAddress:  "127.0.0.1",
		Layers:       defaultLayers,
	}, ev)
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	s, ok := raw.(*server)
	if !ok {
		t.Fatalf("New returned %T", raw)
	}
	if err := s.Start(context.Background()); err != nil {
		t.Fatalf("Start: %v", err)
	}
	t.Cleanup(func() { _ = s.Close() })

	return s, ev
}

func addParticipant(t *testing.T, s *server, id string, role rtc.Role) {
	t.Helper()
	if err := s.AddParticipant(rtc.Participant{ID: id, Username: id, Role: role}); err != nil {
		t.Fatalf("AddParticipant(%s): %v", id, err)
	}
}

type trackRecorder struct {
	kind  string
	id    string
	label string

	mu       sync.Mutex
	counts   map[byte]int
	total    int
	lastSeen time.Time
}

func (r *trackRecorder) record(pkt *rtp.Packet) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if len(pkt.Payload) > 0 {
		r.counts[pkt.Payload[0]]++
	}
	r.total++
	r.lastSeen = time.Now()
}

func (r *trackRecorder) count(marker byte) int {
	r.mu.Lock()
	defer r.mu.Unlock()

	return r.counts[marker]
}

// clientPeer 是测试里的真实 pion PeerConnection，服务端/客户端信令通过 testEvents 回环。
type clientPeer struct {
	t    *testing.T
	pc   *webrtc.PeerConnection
	id   string
	peer string
	srv  rtc.Server
	sig  chan rtc.Signal
	done chan struct{}

	mu     sync.Mutex
	tracks map[string]*trackRecorder
}

func newClientPeer(t *testing.T, api *webrtc.API, srv rtc.Server, ev *testEvents, id, peer string) *clientPeer {
	t.Helper()
	pc, err := api.NewPeerConnection(webrtc.Configuration{})
	if err != nil {
		t.Fatalf("new client pc: %v", err)
	}
	cp := &clientPeer{
		t:      t,
		pc:     pc,
		id:     id,
		peer:   peer,
		srv:    srv,
		sig:    make(chan rtc.Signal, 256),
		done:   make(chan struct{}),
		tracks: make(map[string]*trackRecorder),
	}
	ev.register(id, peer, cp.sig)

	pc.OnICECandidate(func(c *webrtc.ICECandidate) {
		if c == nil {
			return
		}
		init := c.ToJSON()
		sig := rtc.Signal{Peer: peer, Kind: "ice", Candidate: init.Candidate, SDPMLineIndex: init.SDPMLineIndex}
		if init.SDPMid != nil {
			sig.SDPMid = *init.SDPMid
		}
		if err := srv.HandleSignal(id, sig); err != nil {
			t.Logf("client %s/%s ice: %v", id, peer, err)
		}
	})
	pc.OnTrack(func(track *webrtc.TrackRemote, _ *webrtc.RTPReceiver) {
		rec := &trackRecorder{kind: track.Kind().String(), id: track.ID(), label: track.StreamID(), counts: make(map[byte]int)}
		cp.mu.Lock()
		cp.tracks[track.ID()] = rec
		cp.mu.Unlock()
		go func() {
			for {
				pkt, _, err := track.ReadRTP()
				if err != nil {
					return
				}
				rec.record(pkt)
			}
		}()
	})

	go cp.signalLoop()

	t.Cleanup(func() {
		close(cp.done)
		_ = pc.Close()
	})

	return cp
}

func (cp *clientPeer) signalLoop() {
	for {
		select {
		case <-cp.done:
			return
		case sig := <-cp.sig:
			cp.handleSignal(sig)
		}
	}
}

func (cp *clientPeer) handleSignal(sig rtc.Signal) {
	switch sig.Kind {
	case "offer":
		if err := cp.pc.SetRemoteDescription(webrtc.SessionDescription{Type: webrtc.SDPTypeOffer, SDP: sig.SDP}); err != nil {
			cp.t.Logf("client %s/%s set remote offer: %v", cp.id, cp.peer, err)

			return
		}
		answer, err := cp.pc.CreateAnswer(nil)
		if err != nil {
			cp.t.Logf("client %s/%s create answer: %v", cp.id, cp.peer, err)

			return
		}
		if err := cp.pc.SetLocalDescription(answer); err != nil {
			cp.t.Logf("client %s/%s set local answer: %v", cp.id, cp.peer, err)

			return
		}
		if err := cp.srv.HandleSignal(cp.id, rtc.Signal{Peer: cp.peer, Kind: "answer", SDP: answer.SDP, Type: "answer"}); err != nil {
			cp.t.Logf("client %s/%s send answer: %v", cp.id, cp.peer, err)
		}
	case "answer":
		if err := cp.pc.SetRemoteDescription(webrtc.SessionDescription{Type: webrtc.SDPTypeAnswer, SDP: sig.SDP}); err != nil {
			cp.t.Logf("client %s/%s set remote answer: %v", cp.id, cp.peer, err)
		}
	case "ice":
		init := webrtc.ICECandidateInit{Candidate: sig.Candidate, SDPMLineIndex: sig.SDPMLineIndex}
		if sig.SDPMid != "" {
			mid := sig.SDPMid
			init.SDPMid = &mid
		}
		if err := cp.pc.AddICECandidate(init); err != nil {
			cp.t.Logf("client %s/%s add ice: %v", cp.id, cp.peer, err)
		}
	}
}

func (cp *clientPeer) waitConnected(timeout time.Duration) {
	cp.t.Helper()
	deadline := time.Now().Add(timeout)
	for time.Now().Before(deadline) {
		if cp.pc.ConnectionState() == webrtc.PeerConnectionStateConnected {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	cp.t.Fatalf("client %s/%s not connected (state=%s)", cp.id, cp.peer, cp.pc.ConnectionState())
}

func (cp *clientPeer) recorderFor(id string) *trackRecorder {
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		cp.mu.Lock()
		rec := cp.tracks[id]
		cp.mu.Unlock()
		if rec != nil {
			return rec
		}
		time.Sleep(10 * time.Millisecond)
	}

	return nil
}

func (cp *clientPeer) trackIDs() []string {
	cp.mu.Lock()
	defer cp.mu.Unlock()
	out := make([]string, 0, len(cp.tracks))
	for id := range cp.tracks {
		out = append(out, id)
	}

	return out
}

// ---------- 发布端：3 层 simulcast + 系统声音 + 麦克风 ----------

type simulcastPublisher struct {
	cp     *clientPeer
	tracks map[rtc.Layer]*webrtc.TrackLocalStaticRTP
	system *webrtc.TrackLocalStaticRTP
	mic    *webrtc.TrackLocalStaticRTP
	sender *webrtc.RTPSender
	mid    string
	midID  uint8
	ridID  uint8

	stopOnce sync.Once
	stop     chan struct{}
}

func newSimulcastPublisher(t *testing.T, api *webrtc.API, srv rtc.Server, ev *testEvents, id string) *simulcastPublisher {
	t.Helper()
	cp := newClientPeer(t, api, srv, ev, id, "pub")

	videoCap := webrtc.RTPCodecCapability{MimeType: webrtc.MimeTypeVP8, ClockRate: 90000}
	opusCap := webrtc.RTPCodecCapability{MimeType: webrtc.MimeTypeOpus, ClockRate: 48000, Channels: 2}

	tracks := make(map[rtc.Layer]*webrtc.TrackLocalStaticRTP, 3)
	for _, layer := range []rtc.Layer{rtc.LayerQ, rtc.LayerHD, rtc.LayerSD} {
		track, err := webrtc.NewTrackLocalStaticRTP(videoCap, "video", id, webrtc.WithRTPStreamID(string(layer)))
		if err != nil {
			t.Fatalf("new simulcast track %s: %v", layer, err)
		}
		tracks[layer] = track
	}

	sender, err := cp.pc.AddTrack(tracks[rtc.LayerQ])
	if err != nil {
		t.Fatalf("add q track: %v", err)
	}
	for _, layer := range []rtc.Layer{rtc.LayerHD, rtc.LayerSD} {
		if err := sender.AddEncoding(tracks[layer]); err != nil {
			t.Fatalf("add encoding %s: %v", layer, err)
		}
	}

	system, err := webrtc.NewTrackLocalStaticRTP(opusCap, "system", id)
	if err != nil {
		t.Fatalf("new system track: %v", err)
	}
	if _, err := cp.pc.AddTrack(system); err != nil {
		t.Fatalf("add system track: %v", err)
	}
	mic, err := webrtc.NewTrackLocalStaticRTP(opusCap, "mic", id)
	if err != nil {
		t.Fatalf("new mic track: %v", err)
	}
	if _, err := cp.pc.AddTrack(mic); err != nil {
		t.Fatalf("add mic track: %v", err)
	}

	return &simulcastPublisher{
		cp:     cp,
		tracks: tracks,
		system: system,
		mic:    mic,
		sender: sender,
		stop:   make(chan struct{}),
	}
}

// offerAndNegotiate 发出 pub offer（客户端 offer / 服务端 answer）。
func (p *simulcastPublisher) offerAndNegotiate(t *testing.T) {
	t.Helper()
	offer, err := p.cp.pc.CreateOffer(nil)
	if err != nil {
		t.Fatalf("create pub offer: %v", err)
	}
	if err := p.cp.pc.SetLocalDescription(offer); err != nil {
		t.Fatalf("set pub offer: %v", err)
	}
	if err := p.cp.srv.HandleSignal(p.cp.id, rtc.Signal{Peer: "pub", Kind: "offer", SDP: offer.SDP, Type: "offer"}); err != nil {
		t.Fatalf("handle pub offer: %v", err)
	}
	p.cp.waitConnected(10 * time.Second)
}

// prepareSending 读取协商后的 mid/rid 扩展 ID（发送 simulcast RTP 必需）。
func (p *simulcastPublisher) prepareSending(t *testing.T) {
	t.Helper()
	params := p.sender.GetParameters()
	for _, ext := range params.HeaderExtensions {
		switch ext.URI {
		case sdp.SDESMidURI:
			p.midID = uint8(ext.ID) //nolint:gosec // 扩展 ID 为 1..255
		case sdp.SDESRTPStreamIDURI:
			p.ridID = uint8(ext.ID) //nolint:gosec // 扩展 ID 为 1..255
		}
	}
	if p.midID == 0 || p.ridID == 0 {
		t.Fatalf("simulcast extensions not negotiated (mid=%d rid=%d)", p.midID, p.ridID)
	}
	for _, tr := range p.cp.pc.GetTransceivers() {
		if tr.Sender() == p.sender {
			p.mid = tr.Mid()
		}
	}
	if p.mid == "" {
		t.Fatal("video transceiver mid is empty")
	}
}

// startSending 持续发送 3 层视频与两路音频，每层 payload 首字节作为标记。
func (p *simulcastPublisher) startSending() {
	markers := map[rtc.Layer]byte{rtc.LayerQ: markerQ, rtc.LayerHD: markerH, rtc.LayerSD: markerS}
	go func() {
		ticker := time.NewTicker(10 * time.Millisecond)
		defer ticker.Stop()
		seq := map[rtc.Layer]uint16{}
		var ts uint32
		var audioSeq uint16
		var audioTS uint32
		for {
			select {
			case <-p.stop:
				return
			case <-ticker.C:
				ts += 900
				for layer, track := range p.tracks {
					pkt := &rtp.Packet{
						Header: rtp.Header{
							Version:        2,
							SequenceNumber: seq[layer],
							Timestamp:      ts,
							PayloadType:    96,
						},
						Payload: []byte{markers[layer]},
					}
					seq[layer]++
					_ = pkt.Header.SetExtension(p.midID, []byte(p.mid))
					_ = pkt.Header.SetExtension(p.ridID, []byte(string(layer)))
					_ = track.WriteRTP(pkt)
				}
				audioTS += 480
				for _, audio := range []struct {
					track  *webrtc.TrackLocalStaticRTP
					marker byte
				}{
					{p.system, markerA},
					{p.mic, markerM},
				} {
					audioPkt := &rtp.Packet{
						Header:  rtp.Header{Version: 2, SequenceNumber: audioSeq, Timestamp: audioTS, PayloadType: 111},
						Payload: []byte{audio.marker},
					}
					audioSeq++
					_ = audio.track.WriteRTP(audioPkt)
				}
			}
		}
	}()
}

func (p *simulcastPublisher) stopSending() {
	p.stopOnce.Do(func() { close(p.stop) })
}

// ---------- 房客：只推麦克风（pub 惰性创建） ----------

type micPublisher struct {
	cp   *clientPeer
	mic  *webrtc.TrackLocalStaticRTP
	stop chan struct{}
	once sync.Once
}

func newMicPublisher(t *testing.T, api *webrtc.API, srv rtc.Server, ev *testEvents, id string) *micPublisher {
	t.Helper()
	cp := newClientPeer(t, api, srv, ev, id, "pub")
	mic, err := webrtc.NewTrackLocalStaticRTP(
		webrtc.RTPCodecCapability{MimeType: webrtc.MimeTypeOpus, ClockRate: 48000, Channels: 2},
		"mic", id,
	)
	if err != nil {
		t.Fatalf("new mic track: %v", err)
	}
	if _, err := cp.pc.AddTrack(mic); err != nil {
		t.Fatalf("add mic track: %v", err)
	}

	return &micPublisher{cp: cp, mic: mic, stop: make(chan struct{})}
}

func (p *micPublisher) offerAndNegotiate(t *testing.T) {
	t.Helper()
	offer, err := p.cp.pc.CreateOffer(nil)
	if err != nil {
		t.Fatalf("create mic offer: %v", err)
	}
	if err := p.cp.pc.SetLocalDescription(offer); err != nil {
		t.Fatalf("set mic offer: %v", err)
	}
	if err := p.cp.srv.HandleSignal(p.cp.id, rtc.Signal{Peer: "pub", Kind: "offer", SDP: offer.SDP, Type: "offer"}); err != nil {
		t.Fatalf("handle mic offer: %v", err)
	}
	p.cp.waitConnected(10 * time.Second)
}

func (p *micPublisher) startSending() {
	go func() {
		ticker := time.NewTicker(10 * time.Millisecond)
		defer ticker.Stop()
		var seq uint16
		var ts uint32
		for {
			select {
			case <-p.stop:
				return
			case <-ticker.C:
				ts += 480
				pkt := &rtp.Packet{
					Header:  rtp.Header{Version: 2, SequenceNumber: seq, Timestamp: ts, PayloadType: 111},
					Payload: []byte{markerM},
				}
				seq++
				_ = p.mic.WriteRTP(pkt)
			}
		}
	}()
}

func (p *micPublisher) stopSending() { p.once.Do(func() { close(p.stop) }) }

// ---------- 工具 ----------

func waitFor(t *testing.T, desc string, timeout time.Duration, cond func() bool) {
	t.Helper()
	deadline := time.Now().Add(timeout)
	for time.Now().Before(deadline) {
		if cond() {
			return
		}
		time.Sleep(5 * time.Millisecond)
	}
	t.Fatalf("timeout waiting for %s", desc)
}

// ---------- 环境能力探测 ----------

var (
	iceProbeOnce sync.Once
	iceProbeErr  error
)

// requireICE 在进入真实 ICE 用例前探测当前环境能否完成本地环回 ICE。
// 受限容器（netlink 被限制、无回环候选）自动 skip；CI/VPS 上会真实执行。
func requireICE(t *testing.T) {
	t.Helper()
	iceProbeOnce.Do(func() { iceProbeErr = probeICE() })
	if iceProbeErr != nil {
		t.Skipf("真实 ICE 在当前环境不可用（%v）；该用例会在 CI/正常 Linux 上执行", iceProbeErr)
	}
}

func probeICE() error {
	se := webrtc.SettingEngine{}
	se.SetNet(qsice.LoopbackNet())
	se.SetNetworkTypes([]webrtc.NetworkType{webrtc.NetworkTypeUDP4})
	se.SetIncludeLoopbackCandidate(true)
	se.SetICEMulticastDNSMode(pice.MulticastDNSModeDisabled)
	api := webrtc.NewAPI(webrtc.WithSettingEngine(se))

	a, err := api.NewPeerConnection(webrtc.Configuration{})
	if err != nil {
		return fmt.Errorf("probe new pc: %w", err)
	}
	defer func() { _ = a.Close() }()
	b, err := api.NewPeerConnection(webrtc.Configuration{})
	if err != nil {
		return fmt.Errorf("probe new pc: %w", err)
	}
	defer func() { _ = b.Close() }()

	candA := make(chan webrtc.ICECandidateInit, 32)
	candB := make(chan webrtc.ICECandidateInit, 32)
	a.OnICECandidate(func(c *webrtc.ICECandidate) {
		if c != nil {
			select {
			case candA <- c.ToJSON():
			default:
			}
		}
	})
	b.OnICECandidate(func(c *webrtc.ICECandidate) {
		if c != nil {
			select {
			case candB <- c.ToJSON():
			default:
			}
		}
	})
	if _, err := a.AddTransceiverFromKind(webrtc.RTPCodecTypeAudio, webrtc.RTPTransceiverInit{Direction: webrtc.RTPTransceiverDirectionSendonly}); err != nil {
		return fmt.Errorf("probe add transceiver: %w", err)
	}
	offer, err := a.CreateOffer(nil)
	if err != nil {
		return fmt.Errorf("probe create offer: %w", err)
	}
	if err := a.SetLocalDescription(offer); err != nil {
		return fmt.Errorf("probe set local: %w", err)
	}
	if err := b.SetRemoteDescription(webrtc.SessionDescription{Type: webrtc.SDPTypeOffer, SDP: offer.SDP}); err != nil {
		return fmt.Errorf("probe set remote offer: %w", err)
	}
	answer, err := b.CreateAnswer(nil)
	if err != nil {
		return fmt.Errorf("probe create answer: %w", err)
	}
	if err := b.SetLocalDescription(answer); err != nil {
		return fmt.Errorf("probe set local answer: %w", err)
	}
	if err := a.SetRemoteDescription(webrtc.SessionDescription{Type: webrtc.SDPTypeAnswer, SDP: answer.SDP}); err != nil {
		return fmt.Errorf("probe set remote answer: %w", err)
	}

	stop := make(chan struct{})
	defer close(stop)
	go func() {
		for {
			select {
			case <-stop:
				return
			case c := <-candA:
				_ = b.AddICECandidate(c)
			}
		}
	}()
	go func() {
		for {
			select {
			case <-stop:
				return
			case c := <-candB:
				_ = a.AddICECandidate(c)
			}
		}
	}()

	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		if a.ConnectionState() == webrtc.PeerConnectionStateConnected {
			return nil
		}
		time.Sleep(10 * time.Millisecond)
	}
	if a.ICEGatheringState() == webrtc.ICEGatheringStateNew {
		return fmt.Errorf("ICE 候选收集未开始（容器 netlink 限制）")
	}

	return fmt.Errorf("环回 ICE 连接超时（state=%s）", a.ConnectionState())
}

// ---------- 测试用例 ----------

// TestSimulcastLayerSwitchAudioAndSinglePort 覆盖：
// 3 rid simulcast 发布 → 订阅者只收到选中层 → 切层后收到新层 → 音频转发 →
// 单 UDP 端口复用 → 统计回调。
func TestSimulcastLayerSwitchAudioAndSinglePort(t *testing.T) {
	requireICE(t)
	s, ev := newTestServer(t)
	addParticipant(t, s, hostID, rtc.RoleHost)
	addParticipant(t, s, viewerID, rtc.RoleViewer)
	addParticipant(t, s, viewer2, rtc.RoleViewer)

	api := testAPI(t)
	hostPub := newSimulcastPublisher(t, api, s, ev, hostID)
	hostSub := newClientPeer(t, api, s, ev, hostID, "sub")
	_ = hostSub
	viewerSub := newClientPeer(t, api, s, ev, viewerID, "sub")
	viewer2Sub := newClientPeer(t, api, s, ev, viewer2, "sub")

	hostPub.offerAndNegotiate(t)
	hostPub.prepareSending(t)
	hostPub.startSending()
	defer hostPub.stopSending()

	st := ev.waitPublishState(hostID, func(st rtc.PublishState) bool {
		return len(st.Layers) == 3 && st.SystemAudio && st.Mic
	}, 10*time.Second)
	if !st.Video || !st.SystemAudio || !st.Mic {
		t.Fatalf("unexpected publish state: %+v", st)
	}
	if got := fmt.Sprint(s.Layers(hostID)); got != "[q hd sd]" {
		t.Fatalf("Layers() = %s", got)
	}

	if err := s.Subscribe(viewerID, hostID, rtc.LayerHD); err != nil {
		t.Fatalf("Subscribe viewer: %v", err)
	}
	if err := s.Subscribe(viewer2, hostID, rtc.LayerAuto); err != nil {
		t.Fatalf("Subscribe viewer2: %v", err)
	}

	viewerSub.waitConnected(10 * time.Second)
	viewer2Sub.waitConnected(10 * time.Second)

	video := viewerSub.recorderFor("video")
	if video == nil {
		t.Fatalf("viewer did not receive video track, tracks=%v", viewerSub.trackIDs())
	}

	// 1) 只收到选中层 hd。
	waitFor(t, "viewer hd video packets", 10*time.Second, func() bool { return video.count(markerH) >= 10 })
	if n := video.count(markerQ); n != 0 {
		t.Fatalf("viewer at hd received %d q-layer packets", n)
	}
	if n := video.count(markerS); n != 0 {
		t.Fatalf("viewer at hd received %d sd-layer packets", n)
	}

	// 2) 切到 sd：不重建 PeerConnection，开始收到 sd 层。
	if err := s.SetLayer(viewerID, "", rtc.LayerSD); err != nil {
		t.Fatalf("SetLayer sd: %v", err)
	}
	waitFor(t, "viewer sd video packets", 10*time.Second, func() bool { return video.count(markerS) >= 10 })
	hdAtSwitch := video.count(markerH)
	time.Sleep(150 * time.Millisecond)
	if n := video.count(markerH) - hdAtSwitch; n > 3 {
		t.Fatalf("still receiving hd packets after switch: %d", n)
	}

	// 3) 切到 q（原画）。
	if err := s.SetLayer(viewerID, hostID, rtc.LayerQ); err != nil {
		t.Fatalf("SetLayer q: %v", err)
	}
	waitFor(t, "viewer q video packets", 10*time.Second, func() bool { return video.count(markerQ) >= 10 })

	// 4) 不存在的层必须报错。
	if err := s.SetLayer(viewerID, hostID, rtc.Layer("l4")); err == nil {
		t.Fatal("SetLayer with unknown layer should fail")
	}

	// 5) auto 的第二个房客默认拿最高层 q。
	video2 := viewer2Sub.recorderFor("video")
	if video2 == nil {
		t.Fatalf("viewer2 did not receive video, tracks=%v", viewer2Sub.trackIDs())
	}
	waitFor(t, "viewer2 q video packets", 10*time.Second, func() bool { return video2.count(markerQ) >= 10 })

	// 6) 音频转发：system + mic 两条轨（按 track id 区分）。
	system := viewerSub.recorderFor("system")
	mic := viewerSub.recorderFor("mic")
	if system == nil || mic == nil {
		t.Fatalf("viewer audio tracks missing: %v", viewerSub.trackIDs())
	}
	waitFor(t, "viewer system audio", 10*time.Second, func() bool { return system.count(markerA) >= 5 })
	waitFor(t, "viewer mic audio", 10*time.Second, func() bool { return mic.count(markerM) >= 5 })

	// 7) 单 UDP 端口复用：服务端所有 ICE host 候选端口必须一致。
	ports := ev.ports()
	if len(ports) == 0 {
		t.Fatal("no server ICE candidates captured")
	}
	want := s.stack.Port()
	for _, port := range ports {
		if port != want {
			t.Fatalf("server ICE candidate port %d != single udp port %d (all=%v)", port, want, ports)
		}
	}

	// 8) 统计回调：bitrate > 0，层为当前层。
	waitFor(t, "stats callback", 10*time.Second, func() bool {
		select {
		case st := <-ev.stats:
			if st.subID == viewerID && st.pubID == hostID && st.st.BitrateKbps > 0 {
				return true
			}
		default:
			return false
		}
		return false
	})

	// 9) 移除参与者不应 panic，且订阅关系清理。
	if err := s.RemoveParticipant(viewerID); err != nil {
		t.Fatalf("RemoveParticipant: %v", err)
	}
	if s.PublishState(viewerID).Video {
		t.Fatal("removed participant still has publish state")
	}
}

// TestViewerMicLazyPub 覆盖：房客 pub 惰性创建 + 房主订阅房客麦克风。
func TestViewerMicLazyPub(t *testing.T) {
	requireICE(t)
	s, ev := newTestServer(t)
	addParticipant(t, s, hostID, rtc.RoleHost)
	addParticipant(t, s, viewerID, rtc.RoleViewer)

	api := testAPI(t)
	hostSub := newClientPeer(t, api, s, ev, hostID, "sub")
	_ = hostSub

	// 房客此时还没有 pub。
	if st := s.PublishState(viewerID); st.Video || st.Mic {
		t.Fatalf("viewer publish state should be empty: %+v", st)
	}

	micPub := newMicPublisher(t, api, s, ev, viewerID)
	micPub.offerAndNegotiate(t)
	micPub.startSending()
	defer micPub.stopSending()

	st := ev.waitPublishState(viewerID, func(st rtc.PublishState) bool { return st.Mic && !st.Video }, 10*time.Second)
	if st.SystemAudio {
		t.Fatalf("viewer should not publish system audio: %+v", st)
	}
	if len(s.Layers(viewerID)) != 0 {
		t.Fatalf("viewer should have no video layers: %v", s.Layers(viewerID))
	}

	// 房主订阅房客麦克风（业务层在房客开麦时调用）。
	if err := s.Subscribe(hostID, viewerID, ""); err != nil {
		t.Fatalf("Subscribe host<-viewer: %v", err)
	}

	hostSub.waitConnected(10 * time.Second)
	mic := hostSub.recorderFor("mic")
	if mic == nil {
		t.Fatalf("host did not receive viewer mic, tracks=%v", hostSub.trackIDs())
	}
	waitFor(t, "host receives viewer mic", 10*time.Second, func() bool { return mic.count(markerM) >= 5 })
}

// TestCloseNoGoroutineLeak 验证 Close 后没有遗留转发/协商 goroutine。
func TestCloseNoGoroutineLeak(t *testing.T) {
	requireICE(t)
	base := runtime.NumGoroutine()

	ev := newTestEvents(t)
	raw, err := New(rtc.Config{MediaUDPPort: 0, BindAddress: "127.0.0.1", Layers: defaultLayers}, ev)
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	s := raw.(*server)
	if err := s.Start(context.Background()); err != nil {
		t.Fatalf("Start: %v", err)
	}
	addParticipant(t, s, hostID, rtc.RoleHost)
	addParticipant(t, s, viewerID, rtc.RoleViewer)

	api := testAPI(t)
	hostPub := newSimulcastPublisher(t, api, s, ev, hostID)
	hostPub.offerAndNegotiate(t)
	hostPub.prepareSending(t)
	hostPub.startSending()
	defer hostPub.stopSending()

	ev.waitPublishState(hostID, func(st rtc.PublishState) bool { return len(st.Layers) == 3 }, 10*time.Second)
	if err := s.Subscribe(viewerID, hostID, rtc.LayerAuto); err != nil {
		t.Fatalf("Subscribe: %v", err)
	}
	if err := s.Close(); err != nil {
		t.Fatalf("Close: %v", err)
	}

	deadline := time.Now().Add(10 * time.Second)
	for {
		now := runtime.NumGoroutine()
		// 容忍 runtime/GC 噪声；-race 下运行时 goroutine 也可能略多。
		if now <= base+8 {
			return
		}
		if time.Now().After(deadline) {
			t.Fatalf("goroutine leak: base=%d now=%d", base, now)
		}
		time.Sleep(50 * time.Millisecond)
	}
}

// TestSubscribeSelfAndMissing 校验基本参数错误。
func TestSubscribeErrors(t *testing.T) {
	s, _ := newTestServer(t)
	addParticipant(t, s, hostID, rtc.RoleHost)

	if err := s.Subscribe(hostID, hostID, ""); err == nil {
		t.Fatal("self subscribe should fail")
	}
	if err := s.Subscribe(hostID, "nope", ""); err == nil {
		t.Fatal("subscribe to unknown participant should fail")
	}
	if err := s.Subscribe("nope", hostID, ""); err == nil {
		t.Fatal("unknown subscriber should fail")
	}
	if err := s.RemoveParticipant("nope"); err == nil {
		t.Fatal("remove unknown participant should fail")
	}
	if st := s.PublishState("nope"); st.Video {
		t.Fatal("unknown publish state should be zero")
	}
}
