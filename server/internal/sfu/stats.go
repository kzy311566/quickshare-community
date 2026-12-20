package sfu

import (
	"sync/atomic"
	"time"

	"github.com/pion/rtcp"
	"github.com/pion/webrtc/v4"

	"quickshare/server/internal/rtc"
)

// statsLoop 每 2s 采样一次订阅质量并回调业务层（用于服务端自适应降档）。
func (s *server) statsLoop() {
	defer s.wg.Done()

	ticker := time.NewTicker(statsPeriod)
	defer ticker.Stop()
	last := time.Now()

	for {
		select {
		case <-s.ctx.Done():
			return
		case now := <-ticker.C:
			elapsed := now.Sub(last)
			last = now
			s.collectStats(elapsed)
		}
	}
}

func (s *server) collectStats(elapsed time.Duration) {
	s.mu.RLock()
	parts := make([]*participant, 0, len(s.parts))
	for _, p := range s.parts {
		parts = append(parts, p)
	}
	s.mu.RUnlock()

	for _, p := range parts {
		p.mu.Lock()
		subs := make([]*subscription, 0, len(p.subs))
		for _, sub := range p.subs {
			subs = append(subs, sub)
		}
		p.mu.Unlock()

		for _, sub := range subs {
			sub.mu.Lock()
			closed := sub.closed
			layer := sub.active
			sub.mu.Unlock()
			if closed {
				continue
			}

			// bitrate：本周期实际转发字节数（视频 + 音频）。
			bytes := atomic.SwapInt64(&sub.videoBytes, 0) + atomic.SwapInt64(&sub.audioBytes, 0)
			bitrate := 0
			if elapsed > 0 && bytes > 0 {
				bitrate = int(float64(bytes*8) / 1000 / elapsed.Seconds())
			}

			rtt, loss := sub.sc.rttSnapshot()
			if rtt == 0 {
				rtt, loss = peerConnectionRTT(sub.sc.pc, rtt, loss)
			}

			st := rtc.Stats{
				BitrateKbps: bitrate,
				RTTMs:       float64(rtt) / float64(time.Millisecond),
				LossPct:     loss,
				Layer:       layer,
			}

			sub.mu.Lock()
			sub.stats = st
			sub.mu.Unlock()

			s.ev.OnStats(p.id, sub.pubID, st)
		}
	}
}

// peerConnectionRTT 在没有 RTCP RR 时用 transport stats 兜底估算 RTT/丢包。
func peerConnectionRTT(pc *webrtc.PeerConnection, rtt time.Duration, loss float64) (time.Duration, float64) {
	if pc == nil {
		return rtt, loss
	}
	report := pc.GetStats()

	var bestRTT time.Duration
	var lost, received uint32
	for _, st := range report {
		switch v := st.(type) {
		case webrtc.ICECandidatePairStats:
			candidate := time.Duration(v.CurrentRoundTripTime * float64(time.Second))
			if candidate > 0 && (bestRTT == 0 || candidate < bestRTT) {
				bestRTT = candidate
			}
		case webrtc.RemoteInboundRTPStreamStats:
			lost += uint32(maxInt32(v.PacketsLost))
			received += v.PacketsReceived
		}
	}
	if bestRTT > 0 {
		rtt = bestRTT
	}
	if lost+received > 0 {
		loss = float64(lost) * 100 / float64(lost+received)
	} else if loss < 0 {
		loss = 0
	}

	return rtt, loss
}

func maxInt32(v int32) int32 {
	if v < 0 {
		return 0
	}

	return v
}

// rttFromReport 由 RTCP RR 的 LSR/DLSR 计算 RTT。
//
// LSR 是 NTP 时间戳的中间 32 位，DLSR 是延迟（单位 1/65536 秒）。
// RTT = 到达时间(中间 32 位) - LSR - DLSR。
func rttFromReport(report rtcp.ReceptionReport) time.Duration {
	if report.LastSenderReport == 0 {
		return 0
	}

	now := time.Now()
	nowMid := uint32(((uint64(now.Unix()) & 0xffff) << 16) | uint64(now.Nanosecond())*(1<<16)/1e9)
	units := nowMid - report.LastSenderReport - report.Delay
	// 超过 10s 视为无效（RR 过期或时钟异常）。
	if units > 10*65536 {
		return 0
	}

	return time.Duration(units) * time.Second / 65536
}
