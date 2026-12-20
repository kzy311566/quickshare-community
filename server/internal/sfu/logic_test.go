package sfu

import (
	"testing"
	"time"

	"github.com/pion/rtcp"
	"github.com/pion/rtp"

	"quickshare/server/internal/rtc"
)

func TestNormalizeLayer(t *testing.T) {
	cases := map[string]rtc.Layer{
		"q":      rtc.LayerQ,
		"hd":     rtc.LayerHD,
		"sd":     rtc.LayerSD,
		"":       rtc.LayerQ, // 单层发布按 q 处理
		"weird":  rtc.LayerQ, // 未知 rid 回退 q（发布端能力有限时常见）
		"screen": rtc.LayerQ,
	}
	for rid, want := range cases {
		if got := normalizeLayer(rid); got != want {
			t.Fatalf("normalizeLayer(%q) = %q, want %q", rid, got, want)
		}
	}
}

func TestSortLayers(t *testing.T) {
	order := []rtc.Layer{rtc.LayerQ, rtc.LayerHD, rtc.LayerSD}
	got := sortLayers([]rtc.Layer{rtc.LayerSD, rtc.LayerQ, rtc.LayerHD}, order)
	want := []rtc.Layer{rtc.LayerQ, rtc.LayerHD, rtc.LayerSD}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("sortLayers = %v, want %v", got, want)
		}
	}
}

func TestResolveAudioRole(t *testing.T) {
	cases := []struct {
		hint     string
		hasVideo bool
		audioIdx int
		want     string
	}{
		{hint: "system", want: audioSystem},
		{hint: "host mic", want: audioMic},
		{hint: "uuid-uuid system", hasVideo: true, want: audioSystem},
		{hint: "uuid-uuid", hasVideo: true, audioIdx: 0, want: audioSystem},
		{hint: "uuid-uuid", hasVideo: true, audioIdx: 1, want: audioMic},
		{hint: "uuid-uuid", hasVideo: false, audioIdx: 0, want: audioMic},
	}
	for _, c := range cases {
		if got := resolveAudioRole(c.hint, c.hasVideo, c.audioIdx); got != c.want {
			t.Fatalf("resolveAudioRole(%q,%v,%d) = %q, want %q", c.hint, c.hasVideo, c.audioIdx, got, c.want)
		}
	}
}

func TestStripHeaderExtensions(t *testing.T) {
	pkt := &rtp.Packet{Header: rtp.Header{Version: 2}, Payload: []byte{1, 2, 3}}
	_ = pkt.Header.SetExtension(3, []byte("mid"))
	pkt.PaddingSize = 4
	stripHeaderExtensions(pkt)
	if pkt.Header.Extension || len(pkt.Header.Extensions) != 0 || pkt.PaddingSize != 0 {
		t.Fatalf("extensions not stripped: %+v", pkt.Header)
	}
	if len(pkt.Payload) != 3 {
		t.Fatal("payload must be preserved")
	}
}

func TestAnalyzeOfferWithHints(t *testing.T) {
	const raw = "v=0\r\n" +
		"o=- 1 2 IN IP4 127.0.0.1\r\n" +
		"s=-\r\n" +
		"t=0 0\r\n" +
		"a=group:BUNDLE 0 1 2\r\n" +
		"a=msid-semantic: WMS host\r\n" +
		"m=video 9 UDP/TLS/RTP/SAVPF 96\r\n" +
		"c=IN IP4 0.0.0.0\r\n" +
		"a=mid:0\r\n" +
		"a=msid:host video\r\n" +
		"a=rid:q send\r\n" +
		"a=simulcast:send q;hd;sd\r\n" +
		"m=audio 9 UDP/TLS/RTP/SAVPF 111\r\n" +
		"c=IN IP4 0.0.0.0\r\n" +
		"a=mid:1\r\n" +
		"a=msid:host system\r\n" +
		"a=ssrc:1111 cname:host\r\n" +
		"m=audio 9 UDP/TLS/RTP/SAVPF 111\r\n" +
		"c=IN IP4 0.0.0.0\r\n" +
		"a=mid:2\r\n" +
		"a=msid:host mic\r\n" +
		"a=ssrc:2222 cname:host\r\n"

	pub := &pubConn{audioRoles: map[uint32]string{}, audioUsed: map[string]bool{}}
	pub.analyzeOffer(raw)
	if !pub.hasVideo {
		t.Fatal("hasVideo = false")
	}
	if len(pub.audioOrder) != 2 || pub.audioOrder[0] != audioSystem || pub.audioOrder[1] != audioMic {
		t.Fatalf("audioOrder = %v", pub.audioOrder)
	}
	if pub.audioRoles[1111] != audioSystem || pub.audioRoles[2222] != audioMic {
		t.Fatalf("audioRoles = %v", pub.audioRoles)
	}
}

func TestAnalyzeOfferFallbackOrder(t *testing.T) {
	// 浏览器真实 offer：msid 是随机 UUID，没有 system/mic 提示。
	const raw = "v=0\r\n" +
		"o=- 1 2 IN IP4 127.0.0.1\r\n" +
		"s=-\r\n" +
		"t=0 0\r\n" +
		"a=group:BUNDLE 0 1 2\r\n" +
		"m=video 9 UDP/TLS/RTP/SAVPF 96\r\n" +
		"c=IN IP4 0.0.0.0\r\n" +
		"a=mid:0\r\n" +
		"a=msid:{aaaa} {bbbb}\r\n" +
		"m=audio 9 UDP/TLS/RTP/SAVPF 111\r\n" +
		"c=IN IP4 0.0.0.0\r\n" +
		"a=mid:1\r\n" +
		"a=msid:{aaaa} {cccc}\r\n" +
		"m=audio 9 UDP/TLS/RTP/SAVPF 111\r\n" +
		"c=IN IP4 0.0.0.0\r\n" +
		"a=mid:2\r\n" +
		"a=msid:{dddd} {eeee}\r\n"

	pub := &pubConn{audioRoles: map[uint32]string{}, audioUsed: map[string]bool{}}
	pub.analyzeOffer(raw)
	if len(pub.audioOrder) != 2 || pub.audioOrder[0] != audioSystem || pub.audioOrder[1] != audioMic {
		t.Fatalf("audioOrder = %v (房主有视频时第一个音频应为系统声音)", pub.audioOrder)
	}
}

func TestAnalyzeOfferAudioOnly(t *testing.T) {
	// 房客只推麦克风：没有视频，全部按麦克风处理。
	const raw = "v=0\r\n" +
		"o=- 1 2 IN IP4 127.0.0.1\r\n" +
		"s=-\r\n" +
		"t=0 0\r\n" +
		"m=audio 9 UDP/TLS/RTP/SAVPF 111\r\n" +
		"c=IN IP4 0.0.0.0\r\n" +
		"a=mid:0\r\n" +
		"a=msid:{aaaa} {bbbb}\r\n"

	pub := &pubConn{audioRoles: map[uint32]string{}, audioUsed: map[string]bool{}}
	pub.analyzeOffer(raw)
	if len(pub.audioOrder) != 1 || pub.audioOrder[0] != audioMic {
		t.Fatalf("audioOrder = %v", pub.audioOrder)
	}
}

func TestRTTFromReport(t *testing.T) {
	now := time.Now()
	nowMid := uint32(((uint64(now.Unix()) & 0xffff) << 16) | uint64(now.Nanosecond())*(1<<16)/1e9)

	// 1 秒前发出的 SR，DLSR=0 → RTT ≈ 1s。
	rtt := rttFromReport(rtcp.ReceptionReport{
		LastSenderReport: nowMid - 65536,
	})
	if rtt < 900*time.Millisecond || rtt > 1100*time.Millisecond {
		t.Fatalf("rtt = %v, want ~1s", rtt)
	}

	// 过期报告（>10s）视为无效。
	if got := rttFromReport(rtcp.ReceptionReport{LastSenderReport: nowMid - 20*65536}); got != 0 {
		t.Fatalf("stale report rtt = %v, want 0", got)
	}
	// 没有收到 SR。
	if got := rttFromReport(rtcp.ReceptionReport{}); got != 0 {
		t.Fatalf("empty report rtt = %v, want 0", got)
	}
}

func TestLayerSpecsDefault(t *testing.T) {
	st := rtc.PublishState{}
	_ = st
	// defaultLayers 必须是协议固定的 q/hd/sd 且高→低。
	want := []rtc.Layer{rtc.LayerQ, rtc.LayerHD, rtc.LayerSD}
	if len(defaultLayers) != len(want) {
		t.Fatalf("defaultLayers = %v", defaultLayers)
	}
	for i, l := range want {
		if defaultLayers[i].ID != l {
			t.Fatalf("defaultLayers[%d] = %q, want %q", i, defaultLayers[i].ID, l)
		}
	}
	if defaultLayers[0].MaxHeight < defaultLayers[1].MaxHeight {
		t.Fatal("layer order should be high -> low")
	}
}

func TestRewriteCandidateLine(t *testing.T) {
	in := "candidate:1 1 udp 2130706433 192.0.2.10 40000 typ host generation 0"
	got := rewriteCandidateLine(in, 40000, 40001)
	want := "candidate:1 1 udp 2130706433 192.0.2.10 40001 typ host generation 0"
	if got != want {
		t.Fatalf("rewrite mismatch:\n got=%s\nwant=%s", got, want)
	}
	// 非目标端口不动
	if s := rewriteCandidateLine(in, 40001, 40001); s != in {
		t.Fatalf("unexpected rewrite: %s", s)
	}
	// relay 候选（不同端口）不动
	relay := "candidate:2 1 udp 16777215 192.0.2.10 34790 typ relay raddr 0.0.0.0 rport 0"
	if s := rewriteCandidateLine(relay, 40000, 40001); s != relay {
		t.Fatalf("relay candidate should not change: %s", s)
	}
	// 局域网候选（不同 IP）由 sfu 包装层过滤，这里只验证行内端口匹配
}
