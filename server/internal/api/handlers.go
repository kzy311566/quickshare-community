package api

import (
	"errors"
	"io"
	"net/http"
	"strings"
	"time"

	"quickshare/server/internal/auth"
	"quickshare/server/internal/room"
	"quickshare/server/internal/rtc"
	"quickshare/server/internal/store"
)

// maxUploadBytes /api/diag/upload 请求体上限（协议：1–8 MiB）。
const maxUploadBytes = 8 << 20

// handleHealth GET /api/health（公共）。
func (a *API) handleHealth(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, map[string]interface{}{
		"ok":      true,
		"version": Version,
		"ts":      a.now().UnixMilli(),
		"rooms":   a.rooms.Count(),
		"users":   a.store.CountUsers(),
	})
}

// handleTime GET /api/time（公共，客户端校时）。
func (a *API) handleTime(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, map[string]interface{}{"ts": a.now().UnixMilli()})
}

// handlePing GET /api/diag/ping（公共，204 空响应）。
func (a *API) handlePing(w http.ResponseWriter, r *http.Request) {
	w.WriteHeader(http.StatusNoContent)
}

// handleUpload POST /api/diag/upload（公共，限流 1/s/IP）。
func (a *API) handleUpload(w http.ResponseWriter, r *http.Request) {
	if a.limited(w, r, "upload", uploadRatePerSec, uploadBurst) {
		return
	}
	start := time.Now()
	body := http.MaxBytesReader(w, r.Body, maxUploadBytes)
	received, err := io.Copy(io.Discard, body)
	if err != nil {
		var maxErr *http.MaxBytesError
		if errors.As(err, &maxErr) {
			writeError(w, http.StatusRequestEntityTooLarge, "BAD_REQUEST", "上传数据超过 8MiB")
			return
		}
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", "读取上传数据失败")
		return
	}
	ms := time.Since(start).Milliseconds()
	if ms <= 0 {
		ms = 1
	}
	writeJSON(w, http.StatusOK, map[string]interface{}{
		"received": received,
		"ms":       ms,
	})
}

// handleICE GET /api/ice（需鉴权）：STUN + TURN 临时凭据。
func (a *API) handleICE(w http.ResponseWriter, r *http.Request) {
	u := userFrom(r)
	host := a.iceHost(requestHost(r))
	writeJSON(w, http.StatusOK, map[string]interface{}{
		"iceServers": a.iceServers(host, u.ID),
	})
}

// sessionReq POST /api/session 请求体。
type sessionReq struct {
	ClientID string `json:"clientId"`
	Device   string `json:"device"`
}

// sessionResp POST /api/session 响应体。
type sessionResp struct {
	Token    string `json:"token"`
	UserID   string `json:"userId"`
	Username string `json:"username"`
	IsNew    bool   `json:"isNew"`
}

// handleSession POST /api/session（公共，限流 10/min/IP）。
func (a *API) handleSession(w http.ResponseWriter, r *http.Request) {
	if a.limited(w, r, "session", sessionRatePerSec, sessionBurst) {
		return
	}
	var req sessionReq
	if err := decodeJSON(w, r, &req); err != nil && !errors.Is(err, io.EOF) {
		return
	}
	device := normalizeDevice(req.Device)
	for i := 0; i < 30; i++ {
		name, err := auth.DefaultUsername()
		if err != nil {
			writeError(w, http.StatusInternalServerError, "INTERNAL", "生成用户名失败")
			return
		}
		token, err := auth.NewToken()
		if err != nil {
			writeError(w, http.StatusInternalServerError, "INTERNAL", "生成 token 失败")
			return
		}
		id, err := auth.NewUserID()
		if err != nil {
			writeError(w, http.StatusInternalServerError, "INTERNAL", "生成用户 ID 失败")
			return
		}
		u, err := a.store.CreateUser(&store.User{
			ID:        id,
			Username:  name,
			Token:     token,
			Device:    device,
			ClientID:  req.ClientID,
			CreatedAt: a.now().UnixMilli(),
		})
		if err == nil {
			writeJSON(w, http.StatusCreated, sessionResp{
				Token:    u.Token,
				UserID:   u.ID,
				Username: u.Username,
				IsNew:    true,
			})
			return
		}
		if errors.Is(err, store.ErrUsernameTaken) {
			continue // 默认用户名撞车，重试
		}
		writeError(w, http.StatusInternalServerError, "INTERNAL", "创建身份失败")
		return
	}
	writeError(w, http.StatusInternalServerError, "INTERNAL", "无法分配唯一用户名")
}

// meResp GET /api/me 响应体。
type meResp struct {
	UserID    string `json:"userId"`
	Username  string `json:"username"`
	CreatedAt int64  `json:"createdAt"`
}

// handleMe GET /api/me。
func (a *API) handleMe(w http.ResponseWriter, r *http.Request) {
	u := userFrom(r)
	writeJSON(w, http.StatusOK, meResp{UserID: u.ID, Username: u.Username, CreatedAt: u.CreatedAt})
}

// handleUsername POST /api/username。
func (a *API) handleUsername(w http.ResponseWriter, r *http.Request) {
	u := userFrom(r)
	var req struct {
		Username string `json:"username"`
	}
	if err := decodeJSON(w, r, &req); err != nil {
		if errors.Is(err, io.EOF) {
			writeError(w, http.StatusBadRequest, "USERNAME_INVALID", "用户名不合法")
		}
		return
	}
	name, err := auth.NormalizeUsername(req.Username)
	if err != nil {
		writeError(w, http.StatusBadRequest, "USERNAME_INVALID", "用户名需 2–16 个字符，允许中文/字母/数字/_/-")
		return
	}
	updated, err := a.store.Rename(u.ID, name)
	if err != nil {
		if errors.Is(err, store.ErrUsernameTaken) {
			writeError(w, http.StatusConflict, "USERNAME_TAKEN", "用户名已被占用")
			return
		}
		writeError(w, http.StatusInternalServerError, "INTERNAL", "修改用户名失败")
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"username": updated.Username})
}

// createRoomResp POST /api/rooms 响应体。
type createRoomResp struct {
	RoomID    string `json:"roomId"`
	Code      string `json:"code"`
	Role      string `json:"role"`
	CreatedAt int64  `json:"createdAt"`
}

// handleCreateRoom POST /api/rooms（房主）。
func (a *API) handleCreateRoom(w http.ResponseWriter, r *http.Request) {
	u := userFrom(r)
	var req struct {
		Title            string `json:"title"`
		MaxOriginalLayer string `json:"maxOriginalLayer"`
	}
	if err := decodeJSON(w, r, &req); err != nil && !errors.Is(err, io.EOF) {
		return
	}
	ceiling := a.cfg.Layers[0].ID
	if req.MaxOriginalLayer != "" {
		l := rtc.Layer(req.MaxOriginalLayer)
		if room.LayerIndex(l) < 0 {
			writeError(w, http.StatusBadRequest, "BAD_REQUEST", "maxOriginalLayer 只能是 q/hd/sd")
			return
		}
		ceiling = l
	}
	// 同一用户重复建房：关闭旧房间，避免残留。
	if old := a.rooms.FindByUser(u.ID); old != nil && old.HostID() == u.ID {
		old.Close("replaced")
	}
	rm, err := a.rooms.Create(u.ID, u.Username, u.Device, sanitizeTitle(req.Title), ceiling)
	if err != nil {
		writeErr(w, err)
		return
	}
	writeJSON(w, http.StatusCreated, createRoomResp{
		RoomID:    rm.ID(),
		Code:      rm.Code(),
		Role:      string(rtc.RoleHost),
		CreatedAt: a.now().UnixMilli(),
	})
}

// joinRoomResp POST /api/rooms/join 响应体。
type joinRoomResp struct {
	RoomID           string `json:"roomId"`
	Role             string `json:"role"`
	HostName         string `json:"hostName"`
	MaxOriginalLayer string `json:"maxOriginalLayer"`
	Title            string `json:"title,omitempty"`
}

// handleJoinRoom POST /api/rooms/join（配对码进房）。
func (a *API) handleJoinRoom(w http.ResponseWriter, r *http.Request) {
	u := userFrom(r)
	var req struct {
		Code string `json:"code"`
		Role string `json:"role"`
	}
	if err := decodeJSON(w, r, &req); err != nil {
		if errors.Is(err, io.EOF) {
			writeError(w, http.StatusNotFound, "ROOM_NOT_FOUND", "配对码无效")
		}
		return
	}
	code := strings.TrimSpace(req.Code)
	if !auth.IsValidCode(code) {
		writeError(w, http.StatusNotFound, "ROOM_NOT_FOUND", "配对码无效")
		return
	}
	rm, err := a.rooms.ByCode(code)
	if err != nil {
		writeErr(w, err)
		return
	}
	if rm.Closed() {
		writeError(w, http.StatusGone, "ROOM_CLOSED", "房间已关闭")
		return
	}
	role := string(rtc.RoleViewer)
	if rm.HostID() == u.ID {
		role = string(rtc.RoleHost)
	}
	info := rm.Info()
	if err := rm.Reserve(u.ID, u.Username, u.Device, role); err != nil {
		writeErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, joinRoomResp{
		RoomID:           info.RoomID,
		Role:             role,
		HostName:         info.HostName,
		MaxOriginalLayer: info.MaxOriginalLayer,
		Title:            info.Title,
	})
}

// handleGetRoom GET /api/rooms/{roomId}。
func (a *API) handleGetRoom(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("roomId")
	rm, err := a.rooms.ByID(id)
	if err != nil {
		writeErr(w, err)
		return
	}
	if rm.Closed() {
		writeError(w, http.StatusGone, "ROOM_CLOSED", "房间已关闭")
		return
	}
	info := rm.Info()
	// 配对码只对房主与房间成员可见（房间 ID 本身不可猜，但仍按最小暴露原则处理）。
	if u := userFrom(r); u != nil && u.ID != rm.HostID() {
		if _, isMember := rm.MemberState(u.ID); !isMember {
			info.Code = ""
		}
	}
	writeJSON(w, http.StatusOK, info)
}

// hostRoom 取房间并校验房主身份（非房主返回 FORBIDDEN）。
func (a *API) hostRoom(w http.ResponseWriter, r *http.Request) (*room.Room, bool) {
	u := userFrom(r)
	rm, err := a.rooms.ByID(r.PathValue("roomId"))
	if err != nil {
		writeErr(w, err)
		return nil, false
	}
	if rm.Closed() {
		writeError(w, http.StatusGone, "ROOM_CLOSED", "房间已关闭")
		return nil, false
	}
	if rm.HostID() != u.ID {
		writeError(w, http.StatusForbidden, "FORBIDDEN", "仅房主可执行此操作")
		return nil, false
	}
	return rm, true
}

// handleCloseRoom POST /api/rooms/{roomId}/close（房主）。
func (a *API) handleCloseRoom(w http.ResponseWriter, r *http.Request) {
	rm, ok := a.hostRoom(w, r)
	if !ok {
		return
	}
	rm.Close("host.closed")
	noContent(w)
}

// handleKick POST /api/rooms/{roomId}/kick（房主）。
func (a *API) handleKick(w http.ResponseWriter, r *http.Request) {
	u := userFrom(r)
	rm, ok := a.hostRoom(w, r)
	if !ok {
		return
	}
	var req struct {
		TargetUserID string `json:"targetUserId"`
	}
	if err := decodeJSON(w, r, &req); err != nil {
		if errors.Is(err, io.EOF) {
			writeError(w, http.StatusBadRequest, "BAD_REQUEST", "缺少 targetUserId")
		}
		return
	}
	if strings.TrimSpace(req.TargetUserID) == "" {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", "缺少 targetUserId")
		return
	}
	if err := rm.Kick(u.ID, req.TargetUserID); err != nil {
		writeErr(w, err)
		return
	}
	noContent(w)
}

// handleMute POST /api/rooms/{roomId}/mute（房主）。
func (a *API) handleMute(w http.ResponseWriter, r *http.Request) {
	u := userFrom(r)
	rm, ok := a.hostRoom(w, r)
	if !ok {
		return
	}
	var req struct {
		TargetUserID string `json:"targetUserId"`
		Muted        bool   `json:"muted"`
	}
	if err := decodeJSON(w, r, &req); err != nil {
		if errors.Is(err, io.EOF) {
			writeError(w, http.StatusBadRequest, "BAD_REQUEST", "缺少 targetUserId")
		}
		return
	}
	if strings.TrimSpace(req.TargetUserID) == "" {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", "缺少 targetUserId")
		return
	}
	if err := rm.Mute(u.ID, req.TargetUserID, req.Muted); err != nil {
		writeErr(w, err)
		return
	}
	noContent(w)
}

// handleControl POST /api/rooms/{roomId}/control（房主；targetUserId=null 收回）。
func (a *API) handleControl(w http.ResponseWriter, r *http.Request) {
	u := userFrom(r)
	rm, ok := a.hostRoom(w, r)
	if !ok {
		return
	}
	var req struct {
		TargetUserID *string `json:"targetUserId"`
	}
	if err := decodeJSON(w, r, &req); err != nil && !errors.Is(err, io.EOF) {
		return
	}
	target := ""
	if req.TargetUserID != nil {
		target = strings.TrimSpace(*req.TargetUserID)
	}
	if err := rm.GrantControl(u.ID, target); err != nil {
		writeErr(w, err)
		return
	}
	noContent(w)
}

// handleQuality POST /api/rooms/{roomId}/quality（房客/房主自己）。
func (a *API) handleQuality(w http.ResponseWriter, r *http.Request) {
	u := userFrom(r)
	rm, err := a.rooms.ByID(r.PathValue("roomId"))
	if err != nil {
		writeErr(w, err)
		return
	}
	if rm.Closed() {
		writeError(w, http.StatusGone, "ROOM_CLOSED", "房间已关闭")
		return
	}
	var req struct {
		Layer string `json:"layer"`
	}
	if err := decodeJSON(w, r, &req); err != nil {
		if errors.Is(err, io.EOF) {
			writeError(w, http.StatusBadRequest, "BAD_REQUEST", "缺少 layer")
		}
		return
	}
	switch rtc.Layer(strings.TrimSpace(req.Layer)) {
	case rtc.LayerQ, rtc.LayerHD, rtc.LayerSD, rtc.LayerAuto:
	default:
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", "layer 只能是 q/hd/sd/auto")
		return
	}
	if _, _, err := rm.SetQuality(u.ID, req.Layer); err != nil {
		writeErr(w, err)
		return
	}
	noContent(w)
}

// limited 限流检查（统一返回 429 RATE_LIMITED）。
func (a *API) limited(w http.ResponseWriter, r *http.Request, name string, ratePerSec float64, burst int) bool {
	if a.limiter.allow(name+"|"+clientIP(r), ratePerSec, burst) {
		return false
	}
	writeError(w, http.StatusTooManyRequests, "RATE_LIMITED", "请求过于频繁，请稍后再试")
	return true
}

// normalizeDevice 设备类型白名单。
func normalizeDevice(d string) string {
	switch strings.ToLower(strings.TrimSpace(d)) {
	case "windows":
		return "windows"
	case "android":
		return "android"
	case "androidtv", "tv":
		return "androidtv"
	case "web", "browser":
		return "web"
	case "":
		return ""
	default:
		return "web"
	}
}

// sanitizeTitle 房间标题：去空白、限 60 字符。
func sanitizeTitle(s string) string {
	s = strings.TrimSpace(s)
	runes := []rune(s)
	if len(runes) > 60 {
		s = string(runes[:60])
	}
	return s
}
