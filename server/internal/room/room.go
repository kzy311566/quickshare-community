package room

import (
	"encoding/json"
	"sync"
	"time"

	"quickshare/server/internal/chat"
	"quickshare/server/internal/rtc"
)

// Room 一个房间的内存状态。所有方法并发安全。
type Room struct {
	mu  sync.Mutex
	mgr *Manager

	id        string
	code      string
	title     string
	hostID    string
	hostName  string
	maxOrigin rtc.Layer
	createdAt int64
	expiresAt time.Time

	closed      bool
	closedAt    time.Time
	closeReason string

	members map[string]*roomMember
	order   []string
	pending map[string]pendingMember

	controllerID string
	history      *chat.History

	layers        []rtc.Layer
	publishing    bool
	hostMaxHeight int
	hostMaxFPS    int
	hostScreen    *ScreenInfo

	auto map[string]*autoQuality
}

// autoQuality 自适应降档/回升的连续计数。
type autoQuality struct {
	bad  int
	good int
}

func newRoom(mgr *Manager, id, code, hostID, hostName, device, title string, ceiling rtc.Layer, now time.Time) *Room {
	r := &Room{
		mgr:       mgr,
		id:        id,
		code:      code,
		title:     title,
		hostID:    hostID,
		hostName:  hostName,
		maxOrigin: ceiling,
		createdAt: now.UnixMilli(),
		expiresAt: now.Add(mgr.codeTTL),
		members:   map[string]*roomMember{},
		pending:   map[string]pendingMember{},
		history:   chat.NewHistory(mgr.chatHistory),
		auto:      map[string]*autoQuality{},
	}
	r.pending[hostID] = pendingMember{
		username: hostName,
		device:   device,
		role:     string(rtc.RoleHost),
		expires:  now.Add(24 * time.Hour).UnixMilli(),
	}
	return r
}

// ID 房间 ID。
func (r *Room) ID() string { return r.id }

// Code 配对码。
func (r *Room) Code() string { return r.code }

// HostID 房主 userId。
func (r *Room) HostID() string { return r.hostID }

// HostName 房主显示名。
func (r *Room) HostName() string { return r.hostName }

// ExpiresAt 房间 TTL 到期时间。
func (r *Room) ExpiresAt() time.Time {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.expiresAt
}

// Closed 房间是否已关闭。
func (r *Room) Closed() bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.closed
}

// ClosedAt 关闭时间（零值表示未关闭）。
func (r *Room) ClosedAt() time.Time {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.closedAt
}

// Info 房间元数据（不含成员列表）。
func (r *Room) Info() RoomInfo {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.infoLocked()
}

func (r *Room) infoLocked() RoomInfo {
	return RoomInfo{
		RoomID:           r.id,
		Code:             r.code,
		HostID:           r.hostID,
		HostName:         r.hostName,
		Title:            r.title,
		MaxOriginalLayer: string(r.maxOrigin),
		CreatedAt:        r.createdAt,
		MemberCount:      len(r.members),
	}
}

// Reserve 记录 HTTP 进房资格（等待 WS join 消费）。role 为 host/viewer。
func (r *Room) Reserve(userID, username, device, role string) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.closed {
		return ErrRoomClosed
	}
	if _, ok := r.members[userID]; ok {
		return nil // 已是成员（重连）
	}
	if len(r.members)+len(r.pending) >= r.mgr.maxMembers {
		return ErrRoomFull
	}
	q := string(rtc.LayerAuto)
	muted := false
	if prev, ok := r.pending[userID]; ok {
		if prev.quality != "" {
			q = prev.quality
		}
		muted = prev.muted
	}
	r.pending[userID] = pendingMember{
		username: username,
		device:   device,
		role:     role,
		quality:  q,
		muted:    muted,
		expires:  r.mgr.now().Add(time.Hour).UnixMilli(),
	}
	return nil
}

// Attach 把 WS 连接绑定到成员（必要时创建成员）。返回快照与是否为新成员。
func (r *Room) Attach(userID string, c Conn) (Snapshot, bool, error) {
	var (
		acts    []func()
		created bool
	)
	defer func() {
		r.mu.Unlock()
		runActions(acts)
	}()
	r.mu.Lock()
	if r.closed {
		return Snapshot{}, false, ErrRoomClosed
	}
	if m, ok := r.members[userID]; ok {
		m.conn = c
		return r.snapshotLocked(), false, nil
	}
	p, ok := r.pending[userID]
	if !ok || p.expires < r.mgr.now().UnixMilli() {
		if userID == r.hostID {
			// 房主资格不会因 pending 过期而失效。
			p = pendingMember{username: r.hostName, role: string(rtc.RoleHost), expires: 0}
		} else {
			return Snapshot{}, false, ErrNotJoined
		}
	}
	if len(r.members) >= r.mgr.maxMembers {
		return Snapshot{}, false, ErrRoomFull
	}
	role := p.role
	if role != string(rtc.RoleHost) {
		role = string(rtc.RoleViewer)
	}
	if userID == r.hostID {
		role = string(rtc.RoleHost)
	}
	m := &roomMember{
		Member: Member{
			UserID:   userID,
			Username: p.username,
			Role:     role,
			Quality:  pendingQuality(p.quality),
			Device:   p.device,
		},
		conn:     c,
		joinedAt: r.mgr.now().UnixMilli(),
	}
	if role == string(rtc.RoleHost) {
		m.IsController = false
	}
	m.Muted = p.muted
	if r.controllerID == userID {
		m.IsController = true
	}
	r.members[userID] = m
	r.order = append(r.order, userID)
	delete(r.pending, userID)
	created = true

	acts = append(acts, func() {
		r.mgr.indexJoin(r, userID)
		if media := r.mgr.Media(); media != nil {
			_ = media.AddParticipant(rtc.Participant{
				ID:       m.UserID,
				Username: m.Username,
				Role:     rtc.Role(m.Role),
				Device:   m.Device,
			})
		}
	})
	if created {
		joined := m.public()
		r.broadcast(TSMemberJoined, MemberJoined{Member: joined}, userID)
	}
	if role == string(rtc.RoleViewer) && r.publishing {
		eff, _ := ClampLayer(rtc.Layer(m.Quality), r.maxOrigin, r.layers, r.mgr.layers)
		viewerID := m.UserID
		acts = append(acts, func() {
			if media := r.mgr.Media(); media != nil {
				if err := media.Subscribe(viewerID, r.hostID, eff); err != nil {
					r.mgr.logf("订阅失败 viewer=%s host=%s: %v", viewerID, r.hostID, err)
				}
			}
		})
	}
	return r.snapshotLocked(), true, nil
}

// Detach WS 断开：房主断开则关闭房间，房客断开则移除成员。
func (r *Room) Detach(userID string, c Conn) {
	var acts []func()
	defer func() {
		r.mu.Unlock()
		runActions(acts)
	}()
	r.mu.Lock()
	m, ok := r.members[userID]
	if !ok {
		return
	}
	// 旧连接被新连接替换时忽略旧连接的断开事件。
	if c != nil && m.conn != nil && m.conn != c {
		return
	}
	if userID == r.hostID {
		acts = append(acts, r.closeLocked("host.left")...)
		return
	}
	delete(r.members, userID)
	r.order = removeString(r.order, userID)
	// 保留进房资格一段时间，便于断线重连（被踢/被移除的成员不会走到这里）。
	if len(r.pending) < r.mgr.maxMembers {
		r.pending[userID] = pendingMember{
			username: m.Username,
			device:   m.Device,
			role:     string(rtc.RoleViewer),
			quality:  m.Quality,
			muted:    m.Muted,
			expires:  r.mgr.now().Add(10 * time.Minute).UnixMilli(),
		}
	}
	acts = append(acts, func() { r.mgr.indexLeave(r, userID) })
	acts = append(acts, func() {
		if media := r.mgr.Media(); media != nil {
			_ = media.RemoveParticipant(userID)
		}
	})
	r.broadcast(TSMemberLeft, MemberLeft{UserID: userID, Reason: "left"}, userID)
	if r.controllerID == userID {
		r.controllerID = ""
		r.broadcast(TSControlRev, ControlRevoked{By: userID}, "")
	}
}

// Close 关闭房间并通知所有成员（幂等）。
func (r *Room) Close(reason string) {
	var acts []func()
	defer func() {
		r.mu.Unlock()
		runActions(acts)
	}()
	r.mu.Lock()
	acts = append(acts, r.closeLocked(reason)...)
}

// closeLocked 关闭房间的内部实现（调用方持锁）。返回解锁后要执行的动作。
func (r *Room) closeLocked(reason string) []func() {
	if r.closed {
		return nil
	}
	r.closed = true
	r.closedAt = r.mgr.now()
	r.closeReason = reason

	var acts []func()
	members := make([]*roomMember, 0, len(r.members))
	for _, uid := range r.order {
		if m := r.members[uid]; m != nil {
			members = append(members, m)
		}
	}
	// room.closed 必须"尽量送达后再断开"：用 SendAndClose（同步写 + 关闭），
	// 不能先 Send（入队）再 Close（丢队列 + 立刻断 TCP）——那会丢掉终态消息。
	// 写操作放到解锁后的 actions 里执行，避免持房间锁做网络 I/O。
	conns := make([]Conn, 0, len(members))
	for _, m := range members {
		if m.conn != nil {
			conns = append(conns, m.conn)
		}
	}
	r.members = map[string]*roomMember{}
	r.order = nil
	r.pending = map[string]pendingMember{}
	r.controllerID = ""
	acts = append(acts, func() {
		for _, c := range conns {
			_ = c.SendAndClose(TSRoomClosed, RoomClosed{Reason: reason})
		}
	})
	acts = append(acts, func() {
		if media := r.mgr.Media(); media != nil {
			for _, m := range members {
				_ = media.RemoveParticipant(m.UserID)
			}
		}
	})
	for _, m := range members {
		uid := m.UserID
		acts = append(acts, func() { r.mgr.indexLeave(r, uid) })
	}
	acts = append(acts, func() { r.mgr.dropRoom(r) })
	return acts
}

// Kick 房主踢人。
func (r *Room) Kick(by, target string) error {
	var acts []func()
	defer func() {
		r.mu.Unlock()
		runActions(acts)
	}()
	r.mu.Lock()
	if r.closed {
		return ErrRoomClosed
	}
	if by != r.hostID {
		return ErrForbidden
	}
	if target == r.hostID {
		return NewError("BAD_REQUEST", 400, "不能踢出房主")
	}
	m, ok := r.members[target]
	if !ok {
		if _, pok := r.pending[target]; pok {
			delete(r.pending, target)
			return nil
		}
		return ErrMemberMissing
	}
	delete(r.members, target)
	r.order = removeString(r.order, target)
	acts = append(acts, func() { r.mgr.indexLeave(r, target) })
	acts = append(acts, func() {
		if media := r.mgr.Media(); media != nil {
			_ = media.RemoveParticipant(target)
		}
	})
	if m.conn != nil {
		conn := m.conn
		byUser := by
		acts = append(acts, func() {
			_ = conn.SendAndClose(TSKicked, ModerationKicked{By: byUser, Reason: "kicked"})
		})
	}
	if r.controllerID == target {
		r.controllerID = ""
		r.broadcast(TSControlRev, ControlRevoked{By: by}, "")
	}
	r.broadcast(TSMemberLeft, MemberLeft{UserID: target, Reason: "kicked"}, target)
	return nil
}

// Mute 房主禁言/解禁。
func (r *Room) Mute(by, target string, muted bool) error {
	var acts []func()
	defer func() {
		r.mu.Unlock()
		runActions(acts)
	}()
	r.mu.Lock()
	if r.closed {
		return ErrRoomClosed
	}
	if by != r.hostID {
		return ErrForbidden
	}
	if target == r.hostID {
		return NewError("BAD_REQUEST", 400, "不能禁言房主")
	}
	m, ok := r.members[target]
	if !ok {
		p, pok := r.pending[target]
		if !pok {
			return ErrMemberMissing
		}
		p.muted = muted
		r.pending[target] = p
		return nil
	}
	m.Muted = muted
	micOn := m.MicOn
	if muted && m.MicOn {
		m.MicOn = false
	}
	if m.conn != nil {
		_ = m.conn.Send(TSMuted, ModerationMuted{Muted: muted, By: by})
	}
	patch := MemberPatch{Muted: &muted}
	if muted && micOn {
		off := false
		patch.MicOn = &off
	}
	r.broadcast(TSMemberUpdate, MemberUpdated{UserID: target, Patch: patch}, "")
	return nil
}

// GrantControl 授予/收回控制权（target 为空表示收回）。
func (r *Room) GrantControl(by, target string) error {
	var acts []func()
	defer func() {
		r.mu.Unlock()
		runActions(acts)
	}()
	r.mu.Lock()
	if r.closed {
		return ErrRoomClosed
	}
	if by != r.hostID {
		return ErrForbidden
	}
	if target == "" {
		if r.controllerID == "" {
			return nil
		}
		old := r.controllerID
		r.controllerID = ""
		if old != "" {
			if m, ok := r.members[old]; ok {
				m.IsController = false
			}
			f := false
			r.broadcast(TSMemberUpdate, MemberUpdated{UserID: old, Patch: MemberPatch{IsController: &f}}, "")
		}
		r.broadcast(TSControlRev, ControlRevoked{By: by}, "")
		return nil
	}
	if target == r.hostID {
		return NewError("BAD_REQUEST", 400, "房主不能作为控制者")
	}
	m, ok := r.members[target]
	p, isPending := r.pending[target]
	if !ok && !isPending {
		return ErrMemberMissing
	}
	if r.controllerID == target {
		return nil
	}
	if old := r.controllerID; old != "" && old != target {
		if om, ok := r.members[old]; ok {
			om.IsController = false
		}
		f := false
		r.broadcast(TSMemberUpdate, MemberUpdated{UserID: old, Patch: MemberPatch{IsController: &f}}, "")
		r.broadcast(TSControlRev, ControlRevoked{By: by}, "")
	}
	r.controllerID = target
	name := p.username
	if ok {
		m.IsController = true
		name = m.Username
		t := true
		r.broadcast(TSMemberUpdate, MemberUpdated{UserID: target, Patch: MemberPatch{IsController: &t}}, "")
	}
	r.broadcast(TSControlGrant, ControlGranted{ControllerID: target, ControllerName: name}, "")
	return nil
}

// SetQuality 设置某成员（自己）的画质；返回生效层与原因。
func (r *Room) SetQuality(userID, requested string) (rtc.Layer, string, error) {
	var acts []func()
	defer func() {
		r.mu.Unlock()
		runActions(acts)
	}()
	r.mu.Lock()
	if r.closed {
		return "", "", ErrRoomClosed
	}
	m, ok := r.members[userID]
	if !ok {
		p, pok := r.pending[userID]
		if !pok {
			return "", "", ErrNotJoined
		}
		eff, reason := ClampLayer(rtc.Layer(requested), r.maxOrigin, r.layers, r.mgr.layers)
		p.quality = string(eff)
		r.pending[userID] = p
		return eff, reason, nil
	}
	eff, reason := ClampLayer(rtc.Layer(requested), r.maxOrigin, r.layers, r.mgr.layers)
	m.Quality = string(eff)
	r.broadcast(TSQuality, QualityChanged{UserID: userID, Layer: string(eff), Reason: reason}, "")
	if m.Role == string(rtc.RoleViewer) {
		viewerID, hostID := userID, r.hostID
		acts = append(acts, func() {
			if media := r.mgr.Media(); media != nil {
				if err := media.SetLayer(viewerID, hostID, eff); err != nil {
					r.mgr.logf("切层失败 viewer=%s layer=%s: %v", viewerID, eff, err)
				}
			}
		})
	}
	return eff, reason, nil
}

// SendChat 发送聊天/弹幕。
func (r *Room) SendChat(userID, text, kind string) (chat.Message, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.closed {
		return chat.Message{}, ErrRoomClosed
	}
	m, ok := r.members[userID]
	if !ok {
		return chat.Message{}, ErrNotJoined
	}
	if m.Muted && m.Role != string(rtc.RoleHost) {
		return chat.Message{}, ErrMuted
	}
	body, kd, err := chat.Normalize(text, kind)
	if err != nil {
		return chat.Message{}, NewError("BAD_REQUEST", 400, "消息内容不合法")
	}
	msg := chat.NewMessage(userID, m.Username, body, kd, r.mgr.now())
	r.history.Add(msg)
	r.broadcast(TSChatMessage, ChatMessage{Message: msg}, "")
	return msg, nil
}

// SetMic 麦克风开关。
func (r *Room) SetMic(userID string, on bool) error {
	var acts []func()
	defer func() {
		r.mu.Unlock()
		runActions(acts)
	}()
	r.mu.Lock()
	if r.closed {
		return ErrRoomClosed
	}
	m, ok := r.members[userID]
	if !ok {
		return ErrNotJoined
	}
	if on && m.Muted && m.Role != string(rtc.RoleHost) {
		return ErrMuted
	}
	if m.MicOn == on {
		return nil
	}
	m.MicOn = on
	v := on
	r.broadcast(TSMemberUpdate, MemberUpdated{UserID: userID, Patch: MemberPatch{MicOn: &v}}, "")
	if m.Role == string(rtc.RoleViewer) {
		if on {
			targets := make([]string, 0, len(r.members))
			for _, other := range r.members {
				if other.UserID != userID {
					targets = append(targets, other.UserID)
				}
			}
			pub := userID
			acts = append(acts, func() {
				media := r.mgr.Media()
				if media == nil {
					return
				}
				for _, other := range targets {
					if err := media.Subscribe(other, pub, rtc.LayerAuto); err != nil {
						r.mgr.logf("订阅麦克风失败 sub=%s pub=%s: %v", other, pub, err)
					}
				}
			})
		} else {
			pub := userID
			targets := make([]string, 0, len(r.members))
			for _, other := range r.members {
				if other.UserID != pub {
					targets = append(targets, other.UserID)
				}
			}
			acts = append(acts, func() {
				media := r.mgr.Media()
				if media == nil {
					return
				}
				for _, other := range targets {
					_ = media.Unsubscribe(other, pub)
				}
			})
		}
	}
	return nil
}

// HandleControl 控制者 → 房主 的控制事件转发。
func (r *Room) HandleControl(userID string, payload json.RawMessage) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.closed {
		return ErrRoomClosed
	}
	if _, ok := r.members[userID]; !ok {
		return ErrNotJoined
	}
	if r.controllerID == "" || r.controllerID != userID {
		return ErrNotController
	}
	host, ok := r.members[r.hostID]
	if !ok || host.conn == nil {
		return nil
	}
	if err := host.conn.Send(TCRControl, payload); err != nil {
		return err
	}
	return nil
}

// HandleSignal 客户端 WebRTC 信令 → 媒体层。
func (r *Room) HandleSignal(userID string, sig rtc.Signal) error {
	var acts []func()
	defer func() {
		r.mu.Unlock()
		runActions(acts)
	}()
	r.mu.Lock()
	if r.closed {
		return ErrRoomClosed
	}
	if _, ok := r.members[userID]; !ok {
		return ErrNotJoined
	}
	acts = append(acts, func() {
		if media := r.mgr.Media(); media != nil {
			if err := media.HandleSignal(userID, sig); err != nil {
				r.mgr.logf("信令处理失败 user=%s peer=%s kind=%s: %v", userID, sig.Peer, sig.Kind, err)
			}
		}
	})
	return nil
}

// Snapshot 返回当前房间快照。
func (r *Room) Snapshot() Snapshot {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.snapshotLocked()
}

// SetHostScreen 记录并广播房主屏幕信息（仅房主可调用）。
func (r *Room) SetHostScreen(userID string, info ScreenInfo) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.closed {
		return ErrRoomClosed
	}
	m, ok := r.members[userID]
	if !ok || m.Role != string(rtc.RoleHost) {
		return ErrForbidden
	}
	if info.Width <= 0 || info.Height <= 0 || info.Width > 16384 || info.Height > 16384 {
		return ErrBadRequest
	}
	cp := info
	r.hostScreen = &cp
	r.broadcast(TSHostState, HostState{
		MaxOriginalLayer: string(r.maxOrigin),
		Publishing:       r.publishing,
		Layers:           layersToStrings(r.layers),
		Screen:           &cp,
	}, "")
	return nil
}

func (r *Room) snapshotLocked() Snapshot {
	info := r.infoLocked()
	members := make([]Member, 0, len(r.order))
	for _, uid := range r.order {
		if m := r.members[uid]; m != nil {
			members = append(members, m.public())
		}
	}
	var ctrl *string
	if r.controllerID != "" {
		id := r.controllerID
		ctrl = &id
	}
	// layers 语义按 docs/SHARED-API.md：房主**已发布**的层（未发布时为空数组）。
	// 客户端预选画质时的可用层回退由服务端 ClampLayer 内部按配置处理。
	layerStrings := layersToStrings(r.layers)
	if layerStrings == nil {
		layerStrings = []string{}
	}
	return Snapshot{
		RoomID:           info.RoomID,
		Code:             info.Code,
		HostID:           info.HostID,
		HostName:         info.HostName,
		Title:            info.Title,
		MaxOriginalLayer: info.MaxOriginalLayer,
		CreatedAt:        info.CreatedAt,
		MemberCount:      info.MemberCount,
		Room:             info,
		Members:          members,
		ChatHistory:      r.history.Snapshot(),
		ControllerID:     ctrl,
		Layers:           layerStrings,
		HostScreen:       r.hostScreen,
	}
}

// broadcast 向房间内成员广播（except 为空表示所有人）。调用方持锁。
func (r *Room) broadcast(t string, d interface{}, except string) {
	for _, uid := range r.order {
		if uid == except {
			continue
		}
		if m := r.members[uid]; m != nil && m.conn != nil {
			_ = m.conn.Send(t, d)
		}
	}
}

// MemberState 读取成员状态（媒体层回调需要）。
func (r *Room) MemberState(userID string) (Member, bool) {
	r.mu.Lock()
	defer r.mu.Unlock()
	m, ok := r.members[userID]
	if !ok {
		return Member{}, false
	}
	return m.public(), true
}

func removeString(list []string, target string) []string {
	for i, v := range list {
		if v == target {
			return append(list[:i], list[i+1:]...)
		}
	}
	return list
}

// pendingQuality 进房时使用的画质（默认 auto）。
func pendingQuality(q string) string {
	if q == "" {
		return string(rtc.LayerAuto)
	}
	return q
}
