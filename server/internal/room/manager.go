package room

import (
	"context"
	"log"
	"sync"
	"time"

	"quickshare/server/internal/rtc"
)

// Options 房间管理器参数（来自 config 的 room / quality 段）。
type Options struct {
	MaxMembers  int
	ChatHistory int
	CodeTTL     time.Duration
	Layers      []rtc.LayerSpec
	Now         func() time.Time
	Logf        func(format string, args ...any)
}

// DefaultLayers 配置缺省时的档位表（与 config/quickshare.config.json 一致）。
func DefaultLayers() []rtc.LayerSpec {
	return []rtc.LayerSpec{
		{ID: rtc.LayerQ, Name: "原画", MaxHeight: 2160, MaxFPS: 120, BitrateKbps: 30000},
		{ID: rtc.LayerHD, Name: "高清", MaxHeight: 1080, MaxFPS: 60, BitrateKbps: 8000},
		{ID: rtc.LayerSD, Name: "流畅", MaxHeight: 720, MaxFPS: 30, BitrateKbps: 2500},
	}
}

// Manager 房间注册表：配对码 / ID / 成员索引与 TTL 回收。
type Manager struct {
	mu          sync.RWMutex
	rooms       map[string]*Room
	codes       map[string]*Room
	closedCodes map[string]int64 // 关闭房间的配对码保留期（code → 过期 ms），用于返回 ROOM_CLOSED
	closedRooms map[string]int64 // 关闭房间记录保留期（roomID → 过期 ms），用于 GET 返回 ROOM_CLOSED
	byUser      map[string]*Room

	maxMembers  int
	chatHistory int
	codeTTL     time.Duration
	layers      []rtc.LayerSpec
	now         func() time.Time
	logf        func(format string, args ...any)

	mediaMu sync.RWMutex
	media   rtc.Server
}

// NewManager 创建房间管理器。
func NewManager(opts Options) *Manager {
	m := &Manager{
		rooms:       map[string]*Room{},
		codes:       map[string]*Room{},
		closedCodes: map[string]int64{},
		closedRooms: map[string]int64{},
		byUser:      map[string]*Room{},
		maxMembers:  opts.MaxMembers,
		chatHistory: opts.ChatHistory,
		codeTTL:     opts.CodeTTL,
		layers:      opts.Layers,
		now:         opts.Now,
		logf:        opts.Logf,
	}
	if m.maxMembers <= 0 {
		m.maxMembers = 50
	}
	if m.chatHistory <= 0 {
		m.chatHistory = 100
	}
	if m.codeTTL <= 0 {
		m.codeTTL = 24 * time.Hour
	}
	if len(m.layers) == 0 {
		m.layers = DefaultLayers()
	}
	if m.now == nil {
		m.now = time.Now
	}
	if m.logf == nil {
		m.logf = log.Printf
	}
	return m
}

// Now 当前时间（便于测试注入）。
func (m *Manager) Now() time.Time { return m.now() }

// SetMedia 注入媒体层（可为 nil，表示纯信令模式）。
func (m *Manager) SetMedia(s rtc.Server) {
	m.mediaMu.Lock()
	m.media = s
	m.mediaMu.Unlock()
}

// Media 当前媒体层。
func (m *Manager) Media() rtc.Server {
	m.mediaMu.RLock()
	defer m.mediaMu.RUnlock()
	return m.media
}

// Layers 档位配置。
func (m *Manager) Layers() []rtc.LayerSpec { return m.layers }

// MaxMembers 房间人数上限。
func (m *Manager) MaxMembers() int { return m.maxMembers }

// Events 返回媒体层回调实现。
func (m *Manager) Events() rtc.Events { return &mediaEvents{mgr: m} }

// Create 创建房间并返回（房主资格自动登记）。
func (m *Manager) Create(hostID, hostName, device, title string, ceiling rtc.Layer) (*Room, error) {
	if hostID == "" {
		return nil, NewError("BAD_REQUEST", 400, "缺少房主身份")
	}
	if ceiling == "" || LayerIndex(ceiling) < 0 {
		ceiling = m.layers[0].ID
	}
	now := m.now()
	m.mu.Lock()
	defer m.mu.Unlock()
	code, err := m.allocCodeLocked(now)
	if err != nil {
		return nil, err
	}
	id, err := newRoomID()
	if err != nil {
		return nil, NewError("INTERNAL", 500, "生成房间号失败")
	}
	r := newRoom(m, id, code, hostID, hostName, device, title, ceiling, now)
	m.rooms[id] = r
	m.codes[code] = r
	m.byUser[hostID] = r
	return r, nil
}

func (m *Manager) allocCodeLocked(now time.Time) (string, error) {
	for i := 0; i < 500; i++ {
		code, err := randomCode()
		if err != nil {
			return "", NewError("INTERNAL", 500, "生成配对码失败")
		}
		if _, used := m.codes[code]; used {
			continue
		}
		if until, closed := m.closedCodes[code]; closed && until > now.UnixMilli() {
			continue
		}
		return code, nil
	}
	return "", NewError("INTERNAL", 500, "配对码空间不足，请稍后重试")
}

// ByID 按房间 ID 查询。
func (m *Manager) ByID(id string) (*Room, error) {
	m.mu.RLock()
	defer m.mu.RUnlock()
	if r, ok := m.rooms[id]; ok {
		return r, nil
	}
	return nil, ErrRoomNotFound
}

// ByCode 按配对码查询；已关闭但仍在保留期的房间返回 ROOM_CLOSED。
func (m *Manager) ByCode(code string) (*Room, error) {
	m.mu.RLock()
	defer m.mu.RUnlock()
	if r, ok := m.codes[code]; ok {
		return r, nil
	}
	if until, ok := m.closedCodes[code]; ok && until > m.now().UnixMilli() {
		return nil, ErrRoomClosed
	}
	return nil, ErrRoomNotFound
}

// FindByUser 查询用户当前所在房间（用于媒体回调定位）。
func (m *Manager) FindByUser(userID string) *Room {
	m.mu.RLock()
	defer m.mu.RUnlock()
	return m.byUser[userID]
}

// Count 活跃房间数。
func (m *Manager) Count() int {
	m.mu.RLock()
	defer m.mu.RUnlock()
	n := 0
	for _, r := range m.rooms {
		if !r.Closed() {
			n++
		}
	}
	return n
}

// indexJoin 记录成员所在房间。
func (m *Manager) indexJoin(r *Room, userID string) {
	m.mu.Lock()
	m.byUser[userID] = r
	m.mu.Unlock()
}

// indexLeave 移除成员索引。
func (m *Manager) indexLeave(r *Room, userID string) {
	m.mu.Lock()
	if cur, ok := m.byUser[userID]; ok && cur == r {
		delete(m.byUser, userID)
	}
	m.mu.Unlock()
}

// dropRoom 关闭后释放配对码，但保留房间记录一段时间以便返回 ROOM_CLOSED。
func (m *Manager) dropRoom(r *Room) {
	now := m.now()
	m.mu.Lock()
	delete(m.codes, r.code)
	closedAt := r.ClosedAt()
	if closedAt.IsZero() {
		closedAt = now
	}
	m.closedCodes[r.code] = closedAt.Add(closedCodeGrace).UnixMilli()
	if _, ok := m.closedRooms[r.id]; !ok {
		m.closedRooms[r.id] = now.Add(closedRoomGrace).UnixMilli()
	}
	m.mu.Unlock()
}

// CloseAll 服务退出时关闭所有房间。
func (m *Manager) CloseAll(reason string) {
	m.mu.Lock()
	rooms := make([]*Room, 0, len(m.rooms))
	for _, r := range m.rooms {
		rooms = append(rooms, r)
	}
	m.mu.Unlock()
	for _, r := range rooms {
		r.Close(reason)
	}
}

// RunGC 周期性回收过期 / 已关闭房间。
func (m *Manager) RunGC(ctx context.Context, interval time.Duration) {
	if interval <= 0 {
		interval = time.Minute
	}
	t := time.NewTicker(interval)
	defer t.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-t.C:
			m.GC()
		}
	}
}

// GC 清理过期房间与索引。
func (m *Manager) GC() {
	now := m.now()
	var expired []*Room
	m.mu.Lock()
	for id, r := range m.rooms {
		closedAt := r.ClosedAt()
		if !closedAt.IsZero() {
			if now.Sub(closedAt) > closedRoomGrace {
				delete(m.rooms, id)
			}
			continue
		}
		if exp := r.ExpiresAt(); !exp.IsZero() && now.After(exp) {
			expired = append(expired, r)
		}
	}
	ms := now.UnixMilli()
	for code, until := range m.closedCodes {
		if until <= ms {
			delete(m.closedCodes, code)
		}
	}
	for id, until := range m.closedRooms {
		if until <= ms {
			delete(m.closedRooms, id)
		}
	}
	m.mu.Unlock()
	for _, r := range expired {
		r.Close("expired")
	}
}

// 关闭后的保留期：配对码保留 10 分钟（用于 ROOM_CLOSED），房间记录保留 10 分钟。
const (
	closedCodeGrace = 10 * time.Minute
	closedRoomGrace = 10 * time.Minute
)

// runActions 依次执行解锁后的副作用（媒体调用 / 连接关闭等），单个失败不影响其它。
func runActions(acts []func()) {
	for _, a := range acts {
		safeRun(a)
	}
}

func safeRun(a func()) {
	defer func() {
		if rec := recover(); rec != nil {
			log.Printf("[room] 副作用执行 panic: %v", rec)
		}
	}()
	a()
}
