package api_test

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"net/url"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/gorilla/websocket"

	"quickshare/server/internal/api"
	"quickshare/server/internal/rtc"
	"quickshare/server/internal/store"
)

// ---------- fake 媒体层 ----------

type fakeMedia struct {
	mu       sync.Mutex
	ev       rtc.Events
	added    map[string]rtc.Participant
	removed  []string
	subs     map[string]rtc.Layer // "sub|pub" -> layer
	sets     []string             // "sub|pub|layer"
	signals  []signalRec
	layers   map[string][]rtc.Layer
	pubState map[string]rtc.PublishState
}

type signalRec struct {
	ID  string
	Sig rtc.Signal
}

func newFakeMedia() *fakeMedia {
	return &fakeMedia{
		added:    map[string]rtc.Participant{},
		subs:     map[string]rtc.Layer{},
		layers:   map[string][]rtc.Layer{},
		pubState: map[string]rtc.PublishState{},
	}
}

func (f *fakeMedia) Start(context.Context) error { return nil }
func (f *fakeMedia) Close() error                { return nil }

func (f *fakeMedia) AddParticipant(p rtc.Participant) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.added[p.ID] = p
	return nil
}

func (f *fakeMedia) RemoveParticipant(id string) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	delete(f.added, id)
	f.removed = append(f.removed, id)
	return nil
}

func (f *fakeMedia) HandleSignal(id string, sig rtc.Signal) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.signals = append(f.signals, signalRec{ID: id, Sig: sig})
	return nil
}

func (f *fakeMedia) Subscribe(sub, pub string, layer rtc.Layer) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.subs[sub+"|"+pub] = layer
	return nil
}

func (f *fakeMedia) Unsubscribe(sub, pub string) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	delete(f.subs, sub+"|"+pub)
	return nil
}

func (f *fakeMedia) SetLayer(sub, pub string, layer rtc.Layer) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.sets = append(f.sets, sub+"|"+pub+"|"+string(layer))
	f.subs[sub+"|"+pub] = layer
	return nil
}

func (f *fakeMedia) PublishState(id string) rtc.PublishState {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.pubState[id]
}

func (f *fakeMedia) Stats(sub, pub string) rtc.Stats { return rtc.Stats{} }

func (f *fakeMedia) Layers(id string) []rtc.Layer {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.layers[id]
}

// publish 触发 OnPublishState 回调。
func (f *fakeMedia) publish(id string, st rtc.PublishState) {
	f.mu.Lock()
	f.pubState[id] = st
	f.layers[id] = st.Layers
	f.mu.Unlock()
	f.ev.OnPublishState(id, st)
}

// statsEvent 触发 OnStats 回调。
func (f *fakeMedia) statsEvent(sub, pub string, st rtc.Stats) {
	f.ev.OnStats(sub, pub, st)
}

// signal 触发 OnSignal 回调。
func (f *fakeMedia) signal(id string, sig rtc.Signal) error {
	return f.ev.OnSignal(id, sig)
}

func (f *fakeMedia) lastSignal() (signalRec, bool) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if len(f.signals) == 0 {
		return signalRec{}, false
	}
	return f.signals[len(f.signals)-1], true
}

func (f *fakeMedia) subscribed(sub, pub string) (rtc.Layer, bool) {
	f.mu.Lock()
	defer f.mu.Unlock()
	l, ok := f.subs[sub+"|"+pub]
	return l, ok
}

func (f *fakeMedia) setLog() []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	out := make([]string, len(f.sets))
	copy(out, f.sets)
	return out
}

// ---------- 测试环境 ----------

type env struct {
	t     *testing.T
	api   *api.API
	srv   *httptest.Server
	media *fakeMedia
	cfg   *api.Config
	ipSeq atomic.Int64
	ip    string // 当前请求使用的 X-Forwarded-For（空表示用真实 IP）
}

func newEnv(t *testing.T, mutate ...func(*api.Config)) *env {
	t.Helper()
	dir := t.TempDir()
	cfg := api.DefaultConfig()
	cfg.DataDir = dir
	cfg.APIPort = 0
	cfg.Host = "127.0.0.1"
	cfg.TurnSecret = "test-turn-secret"
	for _, m := range mutate {
		m(cfg)
	}
	if err := cfg.Validate(); err != nil {
		t.Fatalf("配置不合法: %v", err)
	}
	st, err := store.Open(filepath.Join(dir, "test.db"))
	if err != nil {
		t.Fatalf("打开存储失败: %v", err)
	}
	fm := newFakeMedia()
	a, err := api.New(api.Options{
		Config: cfg,
		Store:  st,
		MediaFactory: func(c rtc.Config, ev rtc.Events) (rtc.Server, error) {
			fm.ev = ev
			return fm, nil
		},
		Logger: slog.New(slog.NewTextHandler(io.Discard, nil)),
	})
	if err != nil {
		t.Fatalf("创建 API 失败: %v", err)
	}
	srv := httptest.NewServer(a.Handler())
	e := &env{t: t, api: a, srv: srv, media: fm, cfg: cfg}
	t.Cleanup(func() {
		srv.Close()
		_ = a.Close()
		_ = st.Close()
	})
	return e
}

type resp struct {
	Status int
	Body   []byte
}

func (r resp) JSON(t *testing.T, v interface{}) {
	t.Helper()
	if err := json.Unmarshal(r.Body, v); err != nil {
		t.Fatalf("解析响应失败: %v body=%s", err, string(r.Body))
	}
}

func (r resp) ErrCode(t *testing.T) string {
	t.Helper()
	var body struct {
		Error struct {
			Code string `json:"code"`
		} `json:"error"`
	}
	_ = json.Unmarshal(r.Body, &body)
	return body.Error.Code
}

func (r resp) want(t *testing.T, status int) resp {
	t.Helper()
	if r.Status != status {
		t.Fatalf("状态码不符: 期望 %d 实际 %d body=%s", status, r.Status, string(r.Body))
	}
	return r
}

func (r resp) wantCode(t *testing.T, status int, code string) resp {
	t.Helper()
	r.want(t, status)
	if got := r.ErrCode(t); got != code {
		t.Fatalf("错误码不符: 期望 %s 实际 %s body=%s", code, got, string(r.Body))
	}
	return r
}

func (e *env) do(method, path, token string, payload interface{}, headers map[string]string) resp {
	e.t.Helper()
	var body io.Reader
	if payload != nil {
		b, err := json.Marshal(payload)
		if err != nil {
			e.t.Fatalf("序列化请求失败: %v", err)
		}
		body = bytes.NewReader(b)
	}
	req, err := http.NewRequest(method, e.srv.URL+path, body)
	if err != nil {
		e.t.Fatalf("构造请求失败: %v", err)
	}
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	if payload != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if e.ip != "" {
		req.Header.Set("X-Forwarded-For", e.ip)
	}
	for k, v := range headers {
		req.Header.Set(k, v)
	}
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		e.t.Fatalf("请求失败 %s %s: %v", method, path, err)
	}
	defer res.Body.Close()
	data, err := io.ReadAll(res.Body)
	if err != nil {
		e.t.Fatalf("读取响应失败: %v", err)
	}
	return resp{Status: res.StatusCode, Body: data}
}

func (e *env) req(method, path, token string, payload interface{}) resp {
	return e.do(method, path, token, payload, nil)
}

type session struct {
	Token    string `json:"token"`
	UserID   string `json:"userId"`
	Username string `json:"username"`
	IsNew    bool   `json:"isNew"`
}

// newIP 让每个会话来自不同 IP，避免触发 session 10/min 限流。
func (e *env) newIP() {
	n := e.ipSeq.Add(1)
	e.ip = fmt.Sprintf("10.10.%d.%d", n/200, n%200+1)
}

func (e *env) session(device string) session {
	e.t.Helper()
	e.newIP()
	r := e.do("POST", "/api/session", "", map[string]string{"device": device}, nil).want(e.t, http.StatusCreated)
	var s session
	r.JSON(e.t, &s)
	if len(s.Token) < 32 {
		e.t.Fatalf("token 熵不足: %q", s.Token)
	}
	if s.UserID == "" || s.Username == "" {
		e.t.Fatalf("session 响应缺字段: %s", string(r.Body))
	}
	return s
}

type roomInfo struct {
	RoomID string `json:"roomId"`
	Code   string `json:"code"`
	Role   string `json:"role"`
}

func (e *env) createRoom(token string, payload interface{}) roomInfo {
	e.t.Helper()
	r := e.req("POST", "/api/rooms", token, payload).want(e.t, http.StatusCreated)
	var ri roomInfo
	r.JSON(e.t, &ri)
	if ri.RoomID == "" || len(ri.Code) != 6 {
		e.t.Fatalf("建房响应异常: %s", string(r.Body))
	}
	return ri
}

func (e *env) joinRoom(token, code string) map[string]interface{} {
	e.t.Helper()
	r := e.req("POST", "/api/rooms/join", token, map[string]string{"code": code, "role": "viewer"}).want(e.t, http.StatusOK)
	var m map[string]interface{}
	r.JSON(e.t, &m)
	return m
}

// ---------- WebSocket 测试客户端 ----------

type evt struct {
	T  string          `json:"t"`
	D  json.RawMessage `json:"d"`
	TS int64           `json:"ts"`
}

type wsClient struct {
	t *testing.T
	c *websocket.Conn
}

func (e *env) ws(token string) *wsClient {
	e.t.Helper()
	u := strings.Replace(e.srv.URL, "http://", "ws://", 1) + "/ws?token=" + url.QueryEscape(token)
	c, _, err := websocket.DefaultDialer.Dial(u, nil)
	if err != nil {
		e.t.Fatalf("WS 连接失败: %v", err)
	}
	w := &wsClient{t: e.t, c: c}
	e.t.Cleanup(func() { _ = c.Close() })
	return w
}

func (w *wsClient) send(t string, d interface{}) {
	w.t.Helper()
	env := map[string]interface{}{"t": t, "d": d}
	b, err := json.Marshal(env)
	if err != nil {
		w.t.Fatalf("序列化 WS 消息失败: %v", err)
	}
	if err := w.c.WriteMessage(websocket.TextMessage, b); err != nil {
		w.t.Fatalf("发送 WS 消息失败: %v", err)
	}
}

func (w *wsClient) read(timeout time.Duration) (evt, error) {
	_ = w.c.SetReadDeadline(time.Now().Add(timeout))
	_, data, err := w.c.ReadMessage()
	if err != nil {
		return evt{}, err
	}
	var e evt
	if err := json.Unmarshal(data, &e); err != nil {
		return evt{}, err
	}
	return e, nil
}

// waitFor 等到指定类型的消息（跳过其它消息）。
func (w *wsClient) waitFor(t string) evt {
	w.t.Helper()
	deadline := time.Now().Add(8 * time.Second)
	for {
		remain := time.Until(deadline)
		if remain <= 0 {
			w.t.Fatalf("等待 WS 消息 %s 超时", t)
		}
		e, err := w.read(remain)
		if err != nil {
			w.t.Fatalf("等待 %s 时读失败: %v", t, err)
		}
		if e.T == t {
			return e
		}
	}
}

// waitForAny 等待多个可能类型中的一个。
func (w *wsClient) waitForAny(types ...string) evt {
	w.t.Helper()
	want := map[string]bool{}
	for _, t := range types {
		want[t] = true
	}
	deadline := time.Now().Add(8 * time.Second)
	for {
		remain := time.Until(deadline)
		if remain <= 0 {
			w.t.Fatalf("等待 WS 消息 %v 超时", types)
		}
		e, err := w.read(remain)
		if err != nil {
			w.t.Fatalf("等待 %v 时读失败: %v", types, err)
		}
		if want[e.T] {
			return e
		}
	}
}

// expectNo 在给定窗口内不应收到某类型消息。
func (w *wsClient) expectNo(t string, window time.Duration) {
	w.t.Helper()
	deadline := time.Now().Add(window)
	for {
		remain := time.Until(deadline)
		if remain <= 0 {
			return
		}
		e, err := w.read(remain)
		if err != nil {
			return
		}
		if e.T == t {
			w.t.Fatalf("不应收到 %s: %s", t, string(e.D))
		}
	}
}

// expectClosed 连接应被服务端关闭。
func (w *wsClient) expectClosed() {
	w.t.Helper()
	_ = w.c.SetReadDeadline(time.Now().Add(5 * time.Second))
	if _, _, err := w.c.ReadMessage(); err == nil {
		w.t.Fatalf("连接应已关闭，但仍可读")
	}
}

// join 走 WS join 并返回 room.snapshot。
func (e *env) wsJoin(w *wsClient, roomID string) evt {
	e.t.Helper()
	w.send("join", map[string]string{"roomId": roomID})
	ready := w.waitFor("ready")
	var rd struct {
		UserID     string        `json:"userId"`
		ServerTs   int64         `json:"serverTs"`
		ICEServers []interface{} `json:"iceServers"`
	}
	if err := json.Unmarshal(ready.D, &rd); err != nil {
		e.t.Fatalf("ready 解析失败: %v", err)
	}
	if len(rd.ICEServers) == 0 {
		e.t.Fatalf("ready 缺少 iceServers")
	}
	return w.waitFor("room.snapshot")
}

type snapshot struct {
	RoomID       string                   `json:"roomId"`
	Code         string                   `json:"code"`
	HostID       string                   `json:"hostId"`
	HostName     string                   `json:"hostName"`
	Members      []map[string]interface{} `json:"members"`
	ChatHistory  []map[string]interface{} `json:"chatHistory"`
	ControllerID *string                  `json:"controllerId"`
	Layers       []string                 `json:"layers"`
	Room         map[string]interface{}   `json:"room"`
}

func decodeSnapshot(t *testing.T, e evt) snapshot {
	t.Helper()
	var s snapshot
	if err := json.Unmarshal(e.D, &s); err != nil {
		t.Fatalf("snapshot 解析失败: %v", err)
	}
	return s
}

func memberIDs(s snapshot) []string {
	out := make([]string, 0, len(s.Members))
	for _, m := range s.Members {
		id, _ := m["userId"].(string)
		out = append(out, id)
	}
	return out
}

func hasMember(s snapshot, userID string) bool {
	for _, id := range memberIDs(s) {
		if id == userID {
			return true
		}
	}
	return false
}
