package api

import (
	"encoding/json"
	"errors"
	"log"
	"net/http"
	"sync"
	"sync/atomic"
	"time"

	"github.com/gorilla/websocket"

	"quickshare/server/internal/room"
	"quickshare/server/internal/rtc"
)

const (
	wsWriteWait = 10 * time.Second
	// wsFinalWriteWait 终态消息（room.closed / moderation.kicked）的写超时：
	// 必须尽力送达，但不能为死连接把关房/踢人流程卡住 10s。
	wsFinalWriteWait = 5 * time.Second
	wsPongWait       = 75 * time.Second // 协议：60s 无心跳断开，留出网络抖动余量
	wsPingPeriod     = 25 * time.Second
	wsMaxMessage     = 256 << 10
	wsSendBuffer     = 256
)

var wsUpgrader = websocket.Upgrader{
	ReadBufferSize:    4096,
	WriteBufferSize:   4096,
	CheckOrigin:       func(r *http.Request) bool { return true }, // CORS 已允许三端
	EnableCompression: false,
}

// wsClient WebSocket 连接：实现 room.Conn。
type wsClient struct {
	api      *API
	userID   string
	username string
	reqHost  string
	conn     *websocket.Conn

	send chan []byte

	stateMu  sync.Mutex
	closed   bool
	replaced atomic.Bool

	writeMu sync.Mutex

	roomMu sync.Mutex
	rm     *room.Room
	roomID string
}

// Send 非阻塞投递消息到发送队列。
func (c *wsClient) Send(t string, d interface{}) error {
	data, err := marshalEnvelope(t, d, time.Now())
	if err != nil {
		return err
	}
	c.stateMu.Lock()
	defer c.stateMu.Unlock()
	if c.closed {
		return errors.New("ws: 连接已关闭")
	}
	select {
	case c.send <- data:
	default:
		// 慢客户端：丢弃该条，避免阻塞整个房间。
	}
	return nil
}

// SendAndClose 先发一条消息再关闭（踢人）。
func (c *wsClient) SendAndClose(t string, d interface{}) error {
	data, err := marshalEnvelope(t, d, time.Now())
	if err != nil {
		return err
	}
	c.writeMu.Lock()
	if !c.isClosed() {
		_ = c.conn.SetWriteDeadline(time.Now().Add(wsFinalWriteWait))
		_ = c.conn.WriteMessage(websocket.TextMessage, data)
		// 补一个正常关闭帧：客户端会收到 close 1000（而非 1006 abnormal），
		// 既保证终态消息先送达，也避免客户端把它当异常断线弹错误提示。
		_ = c.conn.WriteControl(websocket.CloseMessage,
			websocket.FormatCloseMessage(websocket.CloseNormalClosure, ""),
			time.Now().Add(wsFinalWriteWait))
	}
	c.writeMu.Unlock()
	return c.Close()
}

// Close 关闭连接（幂等）。
func (c *wsClient) Close() error {
	c.stateMu.Lock()
	if c.closed {
		c.stateMu.Unlock()
		return nil
	}
	c.closed = true
	close(c.send)
	c.stateMu.Unlock()
	return c.conn.Close()
}

// UserID 实现 room.Conn。
func (c *wsClient) UserID() string { return c.userID }

func (c *wsClient) isClosed() bool {
	c.stateMu.Lock()
	defer c.stateMu.Unlock()
	return c.closed
}

// setRoom / currentRoom 记录当前房间。
func (c *wsClient) setRoom(r *room.Room, id string) {
	c.roomMu.Lock()
	c.rm = r
	c.roomID = id
	c.roomMu.Unlock()
}

func (c *wsClient) currentRoom() (*room.Room, string) {
	c.roomMu.Lock()
	defer c.roomMu.Unlock()
	return c.rm, c.roomID
}

func marshalEnvelope(t string, d interface{}, now time.Time) ([]byte, error) {
	return json.Marshal(room.Envelope{T: t, D: d, TS: now.UnixMilli()})
}

// handleWS GET /ws?token=...
func (a *API) handleWS(w http.ResponseWriter, r *http.Request) {
	token := r.URL.Query().Get("token")
	if token == "" {
		writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "缺少 token")
		return
	}
	u, err := a.store.GetByToken(token)
	if err != nil {
		writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "token 无效或已过期")
		return
	}
	conn, err := wsUpgrader.Upgrade(w, r, nil)
	if err != nil {
		// Upgrade 已写出错误响应。
		return
	}
	c := &wsClient{
		api:      a,
		userID:   u.ID,
		username: u.Username,
		reqHost:  r.Host,
		conn:     conn,
		send:     make(chan []byte, wsSendBuffer),
	}
	a.registerClient(c)
	go c.writePump()
	c.readPump()
}

// registerClient 注册连接；同一用户已有连接时替换（旧连接不再触发成员离开）。
func (a *API) registerClient(c *wsClient) {
	a.wsMu.Lock()
	old := a.ws[c.userID]
	a.ws[c.userID] = c
	a.wsMu.Unlock()
	if old != nil && old != c {
		old.replaced.Store(true)
		_ = old.Close()
	}
}

// unregisterClient 注销连接。
func (a *API) unregisterClient(c *wsClient) {
	a.wsMu.Lock()
	if cur, ok := a.ws[c.userID]; ok && cur == c {
		delete(a.ws, c.userID)
	}
	a.wsMu.Unlock()
}

// closeAllWS 关闭全部 WS（服务退出）。
func (a *API) closeAllWS() {
	a.wsMu.Lock()
	clients := make([]*wsClient, 0, len(a.ws))
	for _, c := range a.ws {
		clients = append(clients, c)
	}
	a.ws = map[string]*wsClient{}
	a.wsMu.Unlock()
	for _, c := range clients {
		_ = c.Close()
	}
}

// writePump 发送队列 + 心跳 ping。
func (c *wsClient) writePump() {
	ticker := time.NewTicker(wsPingPeriod)
	defer func() {
		ticker.Stop()
		_ = c.Close()
	}()
	for {
		select {
		case msg, ok := <-c.send:
			if !ok {
				return
			}
			c.writeMu.Lock()
			_ = c.conn.SetWriteDeadline(time.Now().Add(wsWriteWait))
			err := c.conn.WriteMessage(websocket.TextMessage, msg)
			c.writeMu.Unlock()
			if err != nil {
				return
			}
		case <-ticker.C:
			c.writeMu.Lock()
			_ = c.conn.SetWriteDeadline(time.Now().Add(wsWriteWait))
			err := c.conn.WriteMessage(websocket.PingMessage, nil)
			c.writeMu.Unlock()
			if err != nil {
				return
			}
		}
	}
}

// readPump 读取客户端消息并分发。
func (c *wsClient) readPump() {
	defer func() {
		if rec := recover(); rec != nil {
			c.api.log.Error("WS 消息处理 panic", "user", c.userID, "panic", rec)
		}
	}()
	defer func() {
		c.api.unregisterClient(c)
		if !c.replaced.Load() {
			if rm, _ := c.currentRoom(); rm != nil {
				rm.Detach(c.userID, c)
			}
		}
		_ = c.Close()
	}()
	c.conn.SetReadLimit(wsMaxMessage)
	_ = c.conn.SetReadDeadline(time.Now().Add(wsPongWait))
	c.conn.SetPongHandler(func(string) error {
		return c.conn.SetReadDeadline(time.Now().Add(wsPongWait))
	})
	for {
		_, data, err := c.conn.ReadMessage()
		if err != nil {
			return
		}
		_ = c.conn.SetReadDeadline(time.Now().Add(wsPongWait))
		var env struct {
			T  string          `json:"t"`
			D  json.RawMessage `json:"d"`
			TS int64           `json:"ts"`
		}
		if err := json.Unmarshal(data, &env); err != nil {
			// 非法帧忽略（向前兼容）。
			continue
		}
		c.api.dispatchWS(c, env.T, env.D)
	}
}

// dispatchWS 分发客户端消息；未知类型忽略。
func (a *API) dispatchWS(c *wsClient, t string, d json.RawMessage) {
	switch t {
	case room.TCRJoin:
		a.wsJoin(c, d)
	case room.TCRLeave:
		if rm, _ := c.currentRoom(); rm != nil {
			rm.Detach(c.userID, c)
		}
		c.setRoom(nil, "")
		_ = c.Close()
	case room.TCRPing:
		var req struct {
			T int64 `json:"t"`
		}
		_ = json.Unmarshal(d, &req)
		_ = c.Send(room.TSPong, map[string]int64{"t": req.T})
	case room.TCRChat:
		rm, ok := c.wsRoom()
		if !ok {
			return
		}
		var req struct {
			Text string `json:"text"`
			Kind string `json:"kind"`
		}
		if err := json.Unmarshal(d, &req); err != nil {
			c.wsError("BAD_REQUEST", "chat.send 参数错误")
			return
		}
		if _, err := rm.SendChat(c.userID, req.Text, req.Kind); err != nil {
			c.wsRoomError(err)
		}
	case room.TCRMic:
		rm, ok := c.wsRoom()
		if !ok {
			return
		}
		var req struct {
			On bool `json:"on"`
		}
		if err := json.Unmarshal(d, &req); err != nil {
			c.wsError("BAD_REQUEST", "mic.state 参数错误")
			return
		}
		if err := rm.SetMic(c.userID, req.On); err != nil {
			c.wsRoomError(err)
		}
	case room.TCRQuality:
		rm, ok := c.wsRoom()
		if !ok {
			return
		}
		var req struct {
			Layer string `json:"layer"`
		}
		if err := json.Unmarshal(d, &req); err != nil {
			c.wsError("BAD_REQUEST", "quality.set 参数错误")
			return
		}
		switch rtc.Layer(req.Layer) {
		case rtc.LayerQ, rtc.LayerHD, rtc.LayerSD, rtc.LayerAuto:
		default:
			c.wsError("BAD_REQUEST", "layer 只能是 q/hd/sd/auto")
			return
		}
		if _, _, err := rm.SetQuality(c.userID, req.Layer); err != nil {
			c.wsRoomError(err)
		}
	case room.TCRHostScreen:
		rm, ok := c.wsRoom()
		if !ok {
			return
		}
		var req room.ScreenInfo
		if err := json.Unmarshal(d, &req); err != nil {
			c.wsError("BAD_REQUEST", "host.screen 参数错误")
			return
		}
		if err := rm.SetHostScreen(c.userID, req); err != nil {
			c.wsRoomError(err)
		}
	case room.TCRControl:
		rm, ok := c.wsRoom()
		if !ok {
			return
		}
		if len(d) == 0 {
			c.wsError("BAD_REQUEST", "control.event 缺少内容")
			return
		}
		if err := rm.HandleControl(c.userID, d); err != nil {
			c.wsRoomError(err)
		}
	case room.TCRSignal:
		rm, ok := c.wsRoom()
		if !ok {
			return
		}
		var sig rtc.Signal
		if err := json.Unmarshal(d, &sig); err != nil {
			c.wsError("BAD_REQUEST", "rtc.signal 参数错误")
			return
		}
		if err := rm.HandleSignal(c.userID, sig); err != nil {
			c.wsRoomError(err)
		}
	default:
		// 未知 t 忽略（协议要求向前兼容）。
	}
}

// wsJoin 处理 join：ready + room.snapshot。
func (a *API) wsJoin(c *wsClient, d json.RawMessage) {
	var req struct {
		RoomID string `json:"roomId"`
	}
	if err := json.Unmarshal(d, &req); err != nil || req.RoomID == "" {
		c.wsError("BAD_REQUEST", "join 需要 roomId")
		return
	}
	rm, err := a.rooms.ByID(req.RoomID)
	if err != nil {
		c.wsRoomError(err)
		return
	}
	if rm.Closed() {
		c.wsError("ROOM_CLOSED", "房间已关闭")
		return
	}
	// 切换房间：先离开旧房间（含"同一用户新连接加入另一个房间"的场景，
	// 旧连接已被 registerClient 替换关闭，这里按成员索引清理旧房间成员）。
	if cur, curID := c.currentRoom(); cur != nil && curID != req.RoomID {
		cur.Detach(c.userID, c)
		c.setRoom(nil, "")
	}
	if prev := a.rooms.FindByUser(c.userID); prev != nil && prev != rm {
		prev.Detach(c.userID, nil)
	}
	snap, _, err := rm.Attach(c.userID, c)
	if err != nil {
		c.wsRoomError(err)
		return
	}
	c.setRoom(rm, req.RoomID)
	host := c.reqHost
	_ = c.Send(room.TSReady, map[string]interface{}{
		"userId":     c.userID,
		"serverTs":   a.now().UnixMilli(),
		"iceServers": a.iceServers(a.iceHost(host), c.userID),
	})
	_ = c.Send(room.TSSnapshot, snap)
}

// wsRoom 取当前房间；未 join 时回 error。
func (c *wsClient) wsRoom() (*room.Room, bool) {
	rm, _ := c.currentRoom()
	if rm == nil {
		c.wsError("BAD_REQUEST", "尚未加入房间，请先发送 join")
		return nil, false
	}
	return rm, true
}

// wsError 下发业务错误（不关闭连接）。
func (c *wsClient) wsError(code, message string) {
	_ = c.Send(room.TSError, map[string]string{"code": code, "message": message})
}

// wsRoomError 把 room.Error 映射为 WS error。
func (c *wsClient) wsRoomError(err error) {
	var re *room.Error
	if errors.As(err, &re) {
		c.wsError(re.Code, re.Message)
		return
	}
	log.Printf("[ws] 处理消息失败: %v", err)
	c.wsError("INTERNAL", "服务端内部错误")
}
