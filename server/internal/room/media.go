package room

import (
	"quickshare/server/internal/rtc"
)

// mediaEvents 实现 rtc.Events：把媒体层回调翻译成房间状态与 WS 广播。
type mediaEvents struct {
	mgr *Manager
}

// OnSignal 媒体层要求转发信令给某个参与者。
func (e *mediaEvents) OnSignal(participantID string, sig rtc.Signal) (err error) {
	defer recoverMedia(e.mgr)
	r := e.mgr.FindByUser(participantID)
	if r == nil {
		// 用户已经离开房间，信令直接丢弃。
		return nil
	}
	return r.sendSignal(participantID, sig)
}

// OnPublishState 发布端轨道/层变化：更新成员状态、广播 host.state、
// 并按新轨道自动建立订阅关系。
func (e *mediaEvents) OnPublishState(participantID string, st rtc.PublishState) {
	defer recoverMedia(e.mgr)
	r := e.mgr.FindByUser(participantID)
	if r == nil {
		return
	}
	r.applyPublishState(participantID, st)
}

// OnStats 订阅者统计：连续 3 次低于阈值则自动降一档。
func (e *mediaEvents) OnStats(subscriberID, publisherID string, st rtc.Stats) {
	defer recoverMedia(e.mgr)
	r := e.mgr.FindByUser(subscriberID)
	if r == nil {
		return
	}
	r.applyStats(subscriberID, publisherID, st)
}

// OnError 媒体层非致命错误。
func (e *mediaEvents) OnError(participantID string, err error) {
	e.mgr.logf("[media] 参与者 %s 错误: %v", participantID, err)
}

// recoverMedia 媒体层回调的 panic 兜底：回调运行在媒体层 goroutine，
// 一旦 panic 会带走整个进程，必须就地兜住。
func recoverMedia(m *Manager) {
	if rec := recover(); rec != nil {
		m.logf("[media] 回调 panic: %v", rec)
	}
}

// sendSignal 把信令发给指定成员。
func (r *Room) sendSignal(participantID string, sig rtc.Signal) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.closed {
		return nil
	}
	m := r.members[participantID]
	if m == nil || m.conn == nil {
		return nil
	}
	return m.conn.Send(TSSignal, sig)
}

// applyPublishState 见 OnPublishState。
func (r *Room) applyPublishState(pid string, st rtc.PublishState) {
	var acts []func()
	defer func() {
		r.mu.Unlock()
		runActions(acts)
	}()
	r.mu.Lock()
	if r.closed {
		return
	}
	m, ok := r.members[pid]
	if !ok {
		return
	}
	oldMic := m.MicOn
	m.MicOn = st.Mic

	if m.Role == string(rtc.RoleHost) {
		r.publishing = st.Video || st.SystemAudio
		r.layers = st.Layers
		r.hostMaxHeight = st.MaxHeight
		r.hostMaxFPS = st.MaxFPS
		r.broadcast(TSHostState, HostState{
			MaxOriginalLayer: string(r.maxOrigin),
			Publishing:       r.publishing,
			Layers:           layersToStrings(st.Layers),
			Screen:           r.hostScreen,
		}, "")
		if r.publishing && st.Video {
			for _, v := range r.members {
				if v.Role != string(rtc.RoleViewer) || v.conn == nil {
					continue
				}
				eff, _ := ClampLayer(rtc.Layer(v.Quality), r.maxOrigin, r.layers, r.mgr.layers)
				viewerID := v.UserID
				acts = append(acts, func() {
					media := r.mgr.Media()
					if media == nil {
						return
					}
					if err := media.Subscribe(viewerID, r.hostID, eff); err != nil {
						r.mgr.logf("自动订阅房主失败 viewer=%s: %v", viewerID, err)
					}
				})
			}
		}
	} else if st.Mic {
		// 房客开麦：房主与其他房客都订阅该房客的麦克风。
		targets := make([]string, 0, len(r.members))
		for _, other := range r.members {
			if other.UserID != pid {
				targets = append(targets, other.UserID)
			}
		}
		pub := pid
		acts = append(acts, func() {
			media := r.mgr.Media()
			if media == nil {
				return
			}
			for _, t := range targets {
				if err := media.Subscribe(t, pub, rtc.LayerAuto); err != nil {
					r.mgr.logf("自动订阅麦克风失败 sub=%s pub=%s: %v", t, pub, err)
				}
			}
		})
	}

	if oldMic != m.MicOn {
		v := m.MicOn
		r.broadcast(TSMemberUpdate, MemberUpdated{UserID: pid, Patch: MemberPatch{MicOn: &v}}, "")
	}
}

// applyStats 自适应画质：连续 3 次差 → 降一档；连续 10 次好 → 回升一档。
func (r *Room) applyStats(subID, pubID string, st rtc.Stats) {
	var acts []func()
	defer func() {
		r.mu.Unlock()
		runActions(acts)
	}()
	r.mu.Lock()
	if r.closed {
		return
	}
	sub, ok := r.members[subID]
	if !ok {
		return
	}
	if _, ok := r.members[pubID]; !ok {
		return
	}
	current := st.Layer
	if LayerIndex(current) < 0 {
		return // 纯音频订阅，无视频层可调
	}
	cfg := r.mgr.layers
	avail := r.layers
	expected := bitrateOf(current, cfg)
	bad := st.LossPct > 5 || st.RTTMs > 350 || (expected > 0 && st.BitrateKbps < expected*45/100)
	good := st.LossPct < 1 && st.RTTMs < 200 && (expected == 0 || st.BitrateKbps >= expected*70/100)

	key := subID + "|" + pubID
	q := r.auto[key]
	if q == nil {
		q = &autoQuality{}
		r.auto[key] = q
	}
	switch {
	case bad:
		q.good = 0
		q.bad++
		if q.bad < 3 {
			return
		}
		lower := nextLowerLayer(current, avail, cfg)
		if lower == "" {
			return
		}
		q.bad = 0
		sub.Quality = string(lower)
		r.broadcast(TSQuality, QualityChanged{UserID: subID, Layer: string(lower), Reason: "auto"}, "")
		patch := string(lower)
		r.broadcast(TSMemberUpdate, MemberUpdated{UserID: subID, Patch: MemberPatch{Quality: &patch}}, "")
		subscriberID := subID
		publisherID := pubID
		layer := lower
		acts = append(acts, func() {
			if media := r.mgr.Media(); media != nil {
				if err := media.SetLayer(subscriberID, publisherID, layer); err != nil {
					r.mgr.logf("自动降档失败 sub=%s layer=%s: %v", subscriberID, layer, err)
				}
			}
		})
	case good:
		q.bad = 0
		q.good++
		if q.good < 10 {
			return
		}
		higher := nextHigherLayer(current, avail, cfg)
		if higher == "" || LayerIndex(higher) < LayerIndex(r.maxOrigin) {
			q.good = 0
			return
		}
		q.good = 0
		sub.Quality = string(higher)
		r.broadcast(TSQuality, QualityChanged{UserID: subID, Layer: string(higher), Reason: "auto"}, "")
		patch := string(higher)
		r.broadcast(TSMemberUpdate, MemberUpdated{UserID: subID, Patch: MemberPatch{Quality: &patch}}, "")
		subscriberID := subID
		publisherID := pubID
		layer := higher
		acts = append(acts, func() {
			if media := r.mgr.Media(); media != nil {
				if err := media.SetLayer(subscriberID, publisherID, layer); err != nil {
					r.mgr.logf("自动升档失败 sub=%s layer=%s: %v", subscriberID, layer, err)
				}
			}
		})
	default:
		q.bad = 0
		q.good = 0
	}
}
