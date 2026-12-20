package api_test

import (
	"bytes"
	"io"
	"net/http"
	"strings"
	"testing"

	"quickshare/server/internal/api"
)

func TestSessionAndUsername(t *testing.T) {
	e := newEnv(t)

	a := e.session("windows")
	if !strings.HasPrefix(a.Username, "用户") || len([]rune(a.Username)) != 6 {
		t.Fatalf("默认用户名应为「用户」+4 位数字，实际 %q", a.Username)
	}
	if !a.IsNew {
		t.Fatalf("新会话 isNew 应为 true")
	}

	// /api/me
	var me struct {
		UserID    string `json:"userId"`
		Username  string `json:"username"`
		CreatedAt int64  `json:"createdAt"`
	}
	e.req("GET", "/api/me", a.Token, nil).want(t, 200).JSON(t, &me)
	if me.UserID != a.UserID || me.Username != a.Username || me.CreatedAt <= 0 {
		t.Fatalf("/api/me 内容不符: %+v", me)
	}

	// 改名成功
	var renamed struct {
		Username string `json:"username"`
	}
	e.req("POST", "/api/username", a.Token, map[string]string{"username": "  小明的电脑  "}).
		want(t, 200).JSON(t, &renamed)
	if renamed.Username != "小明的电脑" {
		t.Fatalf("用户名未去空白/未生效: %q", renamed.Username)
	}

	// 大小写不敏感冲突
	b := e.session("android")
	e.req("POST", "/api/username", b.Token, map[string]string{"username": "Alice"}).want(t, 200)
	e.req("POST", "/api/username", a.Token, map[string]string{"username": "alice"}).
		wantCode(t, 409, "USERNAME_TAKEN")

	// 非法用户名
	for _, bad := range []string{"a", "abcdefghijklmnopq", "坏 名字", "name!", "ab@c", ""} {
		r := e.req("POST", "/api/username", a.Token, map[string]string{"username": bad})
		r.wantCode(t, 400, "USERNAME_INVALID")
	}

	// 允许的字符集
	for _, good := range []string{"ab", "中文名字", "A_1-b", "用户1234"} {
		e.req("POST", "/api/username", a.Token, map[string]string{"username": good}).want(t, 200)
	}

	// 默认用户名全服唯一
	seen := map[string]bool{a.Username: true}
	for i := 0; i < 15; i++ {
		s := e.session("")
		if seen[s.Username] {
			t.Fatalf("默认用户名重复: %s", s.Username)
		}
		seen[s.Username] = true
	}
}

func TestAuthRequired(t *testing.T) {
	e := newEnv(t)
	e.req("GET", "/api/me", "", nil).wantCode(t, 401, "UNAUTHORIZED")
	e.req("GET", "/api/me", "not-a-token", nil).wantCode(t, 401, "UNAUTHORIZED")
	e.req("POST", "/api/rooms", "", map[string]string{}).wantCode(t, 401, "UNAUTHORIZED")
	e.req("GET", "/api/ice", "", nil).wantCode(t, 401, "UNAUTHORIZED")
	e.req("POST", "/api/username", "", map[string]string{"username": "abc"}).wantCode(t, 401, "UNAUTHORIZED")

	// 公共接口不需 token
	e.do("GET", "/api/health", "", nil, nil).want(t, 200)
	e.do("GET", "/api/time", "", nil, nil).want(t, 200)
	e.do("GET", "/api/diag/ping", "", nil, nil).want(t, 204)
	e.do("GET", "/api/nope", "", nil, nil).wantCode(t, 404, "NOT_FOUND")
}

func TestDiagnostics(t *testing.T) {
	e := newEnv(t)

	var health struct {
		OK      bool   `json:"ok"`
		Version string `json:"version"`
		TS      int64  `json:"ts"`
		Rooms   int    `json:"rooms"`
		Users   int    `json:"users"`
	}
	e.do("GET", "/api/health", "", nil, nil).want(t, 200).JSON(t, &health)
	if !health.OK || health.Version == "" || health.TS <= 0 {
		t.Fatalf("health 内容异常: %+v", health)
	}

	// 用户数随会话增长
	before := health.Users
	e.session("windows")
	e.do("GET", "/api/health", "", nil, nil).want(t, 200).JSON(t, &health)
	if health.Users != before+1 {
		t.Fatalf("users 计数未增长: %d → %d", before, health.Users)
	}

	e.do("GET", "/api/time", "", nil, nil).want(t, 200)
	e.do("GET", "/api/diag/ping", "", nil, nil).want(t, 204)

	// 上行实测：2 MiB
	e.ip = "10.99.0.1"
	body := strings.Repeat("q", 2<<20)
	var up struct {
		Received int64 `json:"received"`
		MS       int64 `json:"ms"`
	}
	// 用原始 body 发一次真实数据
	res := e.rawUpload("/api/diag/upload", []byte(body))
	res.want(t, 200).JSON(t, &up)
	if up.Received != int64(len(body)) {
		t.Fatalf("received 不符: %d != %d", up.Received, len(body))
	}
	if up.MS < 1 {
		t.Fatalf("ms 应 ≥1，实际 %d", up.MS)
	}
	// 同 IP 立刻再来一次 → 429（1/s 限流）
	e.rawUpload("/api/diag/upload", []byte("x")).wantCode(t, 429, "RATE_LIMITED")
}

func TestICEServers(t *testing.T) {
	e := newEnv(t)
	s := e.session("windows")

	var ice struct {
		ICEServers []struct {
			URLs       []string `json:"urls"`
			Username   string   `json:"username"`
			Credential string   `json:"credential"`
		} `json:"iceServers"`
	}
	e.req("GET", "/api/ice", s.Token, nil).want(t, 200).JSON(t, &ice)
	if len(ice.ICEServers) != 2 {
		t.Fatalf("应返回 stun + turn 两组，实际 %d: %+v", len(ice.ICEServers), ice)
	}
	if got := ice.ICEServers[0].URLs[0]; got != "stun:127.0.0.1:40000" {
		t.Fatalf("stun url 异常: %s", got)
	}
	turnSrv := ice.ICEServers[1]
	if len(turnSrv.URLs) != 2 || !strings.HasPrefix(turnSrv.URLs[0], "turn:127.0.0.1:3478?transport=udp") {
		t.Fatalf("turn urls 异常: %+v", turnSrv.URLs)
	}
	parts := strings.SplitN(turnSrv.Username, ":", 2)
	if len(parts) != 2 || parts[1] != s.UserID || len(parts[0]) < 10 {
		t.Fatalf("turn 临时凭据 username 异常: %s", turnSrv.Username)
	}
	if turnSrv.Credential == "" {
		t.Fatalf("turn credential 为空")
	}

	// 未配置 turnSecret 时只返回 stun
	e2 := newEnv(t, func(c *api.Config) { c.TurnSecret = "" })
	s2 := e2.session("windows")
	var ice2 struct {
		ICEServers []struct {
			URLs []string `json:"urls"`
		} `json:"iceServers"`
	}
	e2.req("GET", "/api/ice", s2.Token, nil).want(t, 200).JSON(t, &ice2)
	if len(ice2.ICEServers) != 1 || !strings.HasPrefix(ice2.ICEServers[0].URLs[0], "stun:") {
		t.Fatalf("未配置 TURN 时应只有 stun: %+v", ice2.ICEServers)
	}
}

func TestRoomLifecycle(t *testing.T) {
	e := newEnv(t)
	host := e.session("windows")
	viewer := e.session("android")
	other := e.session("androidtv")

	ri := e.createRoom(host.Token, map[string]string{"title": "客厅电视", "maxOriginalLayer": "hd"})

	joined := e.joinRoom(viewer.Token, ri.Code)
	if joined["roomId"] != ri.RoomID || joined["role"] != "viewer" {
		t.Fatalf("进房响应异常: %+v", joined)
	}
	if joined["maxOriginalLayer"] != "hd" || joined["hostName"] != host.Username {
		t.Fatalf("进房元数据异常: %+v", joined)
	}

	// 房主用配对码进自己的房间 → 角色 host
	own := e.joinRoom(host.Token, ri.Code)
	if own["role"] != "host" {
		t.Fatalf("房主进自己房间角色应为 host: %+v", own)
	}

	// GET /api/rooms/{id}
	var meta struct {
		RoomID           string `json:"roomId"`
		HostID           string `json:"hostId"`
		HostName         string `json:"hostName"`
		MaxOriginalLayer string `json:"maxOriginalLayer"`
		MemberCount      int    `json:"memberCount"`
		CreatedAt        int64  `json:"createdAt"`
	}
	e.req("GET", "/api/rooms/"+ri.RoomID, other.Token, nil).want(t, 200).JSON(t, &meta)
	if meta.HostID != host.UserID || meta.MaxOriginalLayer != "hd" || meta.CreatedAt <= 0 {
		t.Fatalf("房间元数据异常: %+v", meta)
	}

	// 错误配对码 / 不存在房间
	e.req("POST", "/api/rooms/join", other.Token, map[string]string{"code": "000000"}).
		wantCode(t, 404, "ROOM_NOT_FOUND")
	e.req("POST", "/api/rooms/join", other.Token, map[string]string{"code": "abc"}).
		wantCode(t, 404, "ROOM_NOT_FOUND")
	e.req("GET", "/api/rooms/r_not_exist", other.Token, nil).wantCode(t, 404, "ROOM_NOT_FOUND")

	// 非法 maxOriginalLayer
	e.req("POST", "/api/rooms", host.Token, map[string]string{"maxOriginalLayer": "zzz"}).
		wantCode(t, 400, "BAD_REQUEST")

	// 房主关房 → 房间关闭
	e.req("POST", "/api/rooms/"+ri.RoomID+"/close", host.Token, nil).want(t, 204)
	e.req("GET", "/api/rooms/"+ri.RoomID, other.Token, nil).wantCode(t, 410, "ROOM_CLOSED")
	e.req("POST", "/api/rooms/join", other.Token, map[string]string{"code": ri.Code}).
		wantCode(t, 410, "ROOM_CLOSED")
}

func TestRoomFull(t *testing.T) {
	e := newEnv(t, func(c *api.Config) { c.MaxMembers = 2 })
	host := e.session("windows")
	v1 := e.session("android")
	v2 := e.session("androidtv")

	ri := e.createRoom(host.Token, nil)
	e.joinRoom(v1.Token, ri.Code)
	e.req("POST", "/api/rooms/join", v2.Token, map[string]string{"code": ri.Code}).
		wantCode(t, 409, "ROOM_FULL")
}

func TestForbiddenMatrix(t *testing.T) {
	e := newEnv(t)
	host := e.session("windows")
	viewer := e.session("android")
	ri := e.createRoom(host.Token, nil)
	e.joinRoom(viewer.Token, ri.Code)
	// 房客需要真正加入（WS attach）后才可被禁言/踢出
	vw := e.ws(viewer.Token)
	e.wsJoin(vw, ri.RoomID)

	// 房客越权：踢人 / 禁言 / 授权 / 关房
	e.req("POST", "/api/rooms/"+ri.RoomID+"/kick", viewer.Token,
		map[string]interface{}{"targetUserId": host.UserID}).wantCode(t, 403, "FORBIDDEN")
	e.req("POST", "/api/rooms/"+ri.RoomID+"/mute", viewer.Token,
		map[string]interface{}{"targetUserId": host.UserID, "muted": true}).wantCode(t, 403, "FORBIDDEN")
	e.req("POST", "/api/rooms/"+ri.RoomID+"/control", viewer.Token,
		map[string]interface{}{"targetUserId": viewer.UserID}).wantCode(t, 403, "FORBIDDEN")
	e.req("POST", "/api/rooms/"+ri.RoomID+"/close", viewer.Token, nil).wantCode(t, 403, "FORBIDDEN")

	// 房主操作缺少 targetUserId
	e.req("POST", "/api/rooms/"+ri.RoomID+"/kick", host.Token, map[string]string{}).
		wantCode(t, 400, "BAD_REQUEST")
	// 目标不存在
	e.req("POST", "/api/rooms/"+ri.RoomID+"/kick", host.Token,
		map[string]interface{}{"targetUserId": "u_nobody"}).wantCode(t, 404, "ROOM_NOT_FOUND")
	// 不能踢自己
	e.req("POST", "/api/rooms/"+ri.RoomID+"/kick", host.Token,
		map[string]interface{}{"targetUserId": host.UserID}).wantCode(t, 400, "BAD_REQUEST")

	// 房主可正常禁言/解禁/授权/收回
	e.req("POST", "/api/rooms/"+ri.RoomID+"/mute", host.Token,
		map[string]interface{}{"targetUserId": viewer.UserID, "muted": true}).want(t, 204)
	e.req("POST", "/api/rooms/"+ri.RoomID+"/mute", host.Token,
		map[string]interface{}{"targetUserId": viewer.UserID, "muted": false}).want(t, 204)
	e.req("POST", "/api/rooms/"+ri.RoomID+"/control", host.Token,
		map[string]interface{}{"targetUserId": viewer.UserID}).want(t, 204)
	e.req("POST", "/api/rooms/"+ri.RoomID+"/control", host.Token,
		map[string]interface{}{"targetUserId": nil}).want(t, 204)
}

func TestQualityHTTP(t *testing.T) {
	e := newEnv(t)
	host := e.session("windows")
	viewer := e.session("android")
	ri := e.createRoom(host.Token, map[string]string{"maxOriginalLayer": "hd"})
	e.joinRoom(viewer.Token, ri.Code)

	e.req("POST", "/api/rooms/"+ri.RoomID+"/quality", viewer.Token,
		map[string]string{"layer": "q"}).want(t, 204)
	e.req("POST", "/api/rooms/"+ri.RoomID+"/quality", viewer.Token,
		map[string]string{"layer": "auto"}).want(t, 204)
	e.req("POST", "/api/rooms/"+ri.RoomID+"/quality", viewer.Token,
		map[string]string{"layer": "zzz"}).wantCode(t, 400, "BAD_REQUEST")
	// 非成员选画质
	outsider := e.session("web")
	e.req("POST", "/api/rooms/"+ri.RoomID+"/quality", outsider.Token,
		map[string]string{"layer": "hd"}).wantCode(t, 403, "FORBIDDEN")
}

func TestCORS(t *testing.T) {
	e := newEnv(t)
	req, err := http.NewRequest("OPTIONS", e.srv.URL+"/api/session", nil)
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Origin", "https://appassets.androidplatform.net")
	req.Header.Set("Access-Control-Request-Method", "POST")
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer res.Body.Close()
	if res.StatusCode != 204 {
		t.Fatalf("OPTIONS 预检应 204，实际 %d", res.StatusCode)
	}
	if got := res.Header.Get("Access-Control-Allow-Origin"); got != "*" {
		t.Fatalf("CORS Allow-Origin 异常: %q", got)
	}
	if !strings.Contains(res.Header.Get("Access-Control-Allow-Headers"), "Authorization") {
		t.Fatalf("CORS Allow-Headers 应包含 Authorization: %q", res.Header.Get("Access-Control-Allow-Headers"))
	}
}

// rawUpload 用原始字节发 POST（测 /api/diag/upload）。
func (e *env) rawUpload(path string, data []byte) resp {
	e.t.Helper()
	req, err := http.NewRequest("POST", e.srv.URL+path, bytes.NewReader(data))
	if err != nil {
		e.t.Fatalf("构造请求失败: %v", err)
	}
	req.Header.Set("Content-Type", "application/octet-stream")
	if e.ip != "" {
		req.Header.Set("X-Forwarded-For", e.ip)
	}
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		e.t.Fatalf("上传请求失败: %v", err)
	}
	defer res.Body.Close()
	b, _ := io.ReadAll(res.Body)
	return resp{Status: res.StatusCode, Body: b}
}
