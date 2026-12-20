package api_test

import (
	"encoding/json"
	"net/url"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"

	"quickshare/server/internal/rtc"
)

func decodeInto(t *testing.T, e evt, v interface{}) {
	t.Helper()
	if err := json.Unmarshal(e.D, v); err != nil {
		t.Fatalf("解析 %s 失败: %v d=%s", e.T, err, string(e.D))
	}
}

func waitSubscribed(t *testing.T, f *fakeMedia, sub, pub string, layer rtc.Layer) {
	t.Helper()
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		if l, ok := f.subscribed(sub, pub); ok && (layer == "" || l == layer) {
			return
		}
		time.Sleep(5 * time.Millisecond)
	}
	got, ok := f.subscribed(sub, pub)
	t.Fatalf("订阅未建立 sub=%s pub=%s（实际 %q ok=%v，期望 %q）", sub, pub, got, ok, layer)
}

func waitRemoved(t *testing.T, f *fakeMedia, userID string) {
	t.Helper()
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		f.mu.Lock()
		_, exists := f.added[userID]
		f.mu.Unlock()
		if !exists {
			return
		}
		time.Sleep(5 * time.Millisecond)
	}
	t.Fatalf("媒体层未移除参与者 %s", userID)
}

type chatEvt struct {
	Message struct {
		ID       string `json:"id"`
		UserID   string `json:"userId"`
		Username string `json:"username"`
		Text     string `json:"text"`
		Kind     string `json:"kind"`
		TS       int64  `json:"ts"`
	} `json:"message"`
}

type errorEvt struct {
	Code    string `json:"code"`
	Message string `json:"message"`
}

type memberUpdatedEvt struct {
	UserID string `json:"userId"`
	Patch  struct {
		MicOn        *bool   `json:"micOn"`
		Muted        *bool   `json:"muted"`
		Quality      *string `json:"quality"`
		IsController *bool   `json:"isController"`
	} `json:"patch"`
}

type memberLeftEvt struct {
	UserID string `json:"userId"`
	Reason string `json:"reason"`
}

type joinedEvt struct {
	Member struct {
		UserID   string `json:"userId"`
		Username string `json:"username"`
		Role     string `json:"role"`
	} `json:"member"`
}

func TestWSChatMuteKick(t *testing.T) {
	e := newEnv(t)
	host := e.session("windows")
	viewer := e.session("android")
	ri := e.createRoom(host.Token, map[string]string{"title": "测试房"})
	e.joinRoom(viewer.Token, ri.Code)

	hw := e.ws(host.Token)
	hSnap := decodeSnapshot(t, e.wsJoin(hw, ri.RoomID))
	if !hasMember(hSnap, host.UserID) {
		t.Fatalf("快照缺少房主: %+v", hSnap.Members)
	}
	if hSnap.Code != ri.Code {
		t.Fatalf("快照配对码应与建房一致: %s != %s", hSnap.Code, ri.Code)
	}
	if hSnap.Room["roomId"] != ri.RoomID {
		t.Fatalf("快照嵌套 room 字段缺失: %+v", hSnap.Room)
	}

	vw := e.ws(viewer.Token)
	vSnap := decodeSnapshot(t, e.wsJoin(vw, ri.RoomID))
	if len(vSnap.Members) != 2 || !hasMember(vSnap, viewer.UserID) {
		t.Fatalf("房客快照成员数应为 2: %+v", vSnap.Members)
	}

	// 房主收到 member.joined
	var je joinedEvt
	decodeInto(t, hw.waitFor("member.joined"), &je)
	if je.Member.UserID != viewer.UserID || je.Member.Role != "viewer" {
		t.Fatalf("member.joined 内容异常: %+v", je.Member)
	}

	// 聊天广播（含发送者自己）
	hw.send("chat.send", map[string]string{"text": "大家好", "kind": "chat"})
	var he chatEvt
	decodeInto(t, hw.waitFor("chat.message"), &he)
	if he.Message.Text != "大家好" || he.Message.Kind != "chat" || he.Message.UserID != host.UserID {
		t.Fatalf("聊天消息异常: %+v", he.Message)
	}
	if he.Message.ID == "" || he.Message.TS <= 0 {
		t.Fatalf("聊天消息缺少 id/ts: %+v", he.Message)
	}
	var ve chatEvt
	decodeInto(t, vw.waitFor("chat.message"), &ve)
	if ve.Message.ID != he.Message.ID {
		t.Fatalf("广播消息 id 不一致: %s vs %s", ve.Message.ID, he.Message.ID)
	}

	// 弹幕
	vw.send("chat.send", map[string]string{"text": "弹幕来了", "kind": "danmaku"})
	decodeInto(t, hw.waitFor("chat.message"), &he)
	if he.Message.Kind != "danmaku" || he.Message.Username != viewer.Username {
		t.Fatalf("弹幕消息异常: %+v", he.Message)
	}

	// 禁言
	e.req("POST", "/api/rooms/"+ri.RoomID+"/mute", host.Token,
		map[string]interface{}{"targetUserId": viewer.UserID, "muted": true}).want(t, 204)
	var me struct {
		Muted bool   `json:"muted"`
		By    string `json:"by"`
	}
	decodeInto(t, vw.waitFor("moderation.muted"), &me)
	if !me.Muted || me.By != host.UserID {
		t.Fatalf("禁言通知异常: %+v", me)
	}
	var ue memberUpdatedEvt
	decodeInto(t, hw.waitFor("member.updated"), &ue)
	if ue.UserID != viewer.UserID || ue.Patch.Muted == nil || !*ue.Patch.Muted {
		t.Fatalf("member.updated 禁言标记异常: %+v", ue)
	}

	// 被禁言：聊天与开麦都被拒绝
	var ee errorEvt
	vw.send("chat.send", map[string]string{"text": "还能说话吗", "kind": "chat"})
	decodeInto(t, vw.waitFor("error"), &ee)
	if ee.Code != "MUTED" {
		t.Fatalf("被禁言发聊天错误码应为 MUTED: %+v", ee)
	}
	vw.send("mic.state", map[string]interface{}{"on": true})
	decodeInto(t, vw.waitFor("error"), &ee)
	if ee.Code != "MUTED" {
		t.Fatalf("被禁言开麦错误码应为 MUTED: %+v", ee)
	}

	// 解禁后可发言
	e.req("POST", "/api/rooms/"+ri.RoomID+"/mute", host.Token,
		map[string]interface{}{"targetUserId": viewer.UserID, "muted": false}).want(t, 204)
	decodeInto(t, vw.waitFor("moderation.muted"), &me)
	if me.Muted {
		t.Fatalf("解禁通知异常: %+v", me)
	}
	vw.send("chat.send", map[string]string{"text": "谢谢", "kind": "chat"})
	decodeInto(t, vw.waitFor("chat.message"), &he)
	if he.Message.Text != "谢谢" {
		t.Fatalf("解禁后消息异常: %+v", he.Message)
	}

	// 踢人：先收到 moderation.kicked，随后连接被关闭
	e.req("POST", "/api/rooms/"+ri.RoomID+"/kick", host.Token,
		map[string]interface{}{"targetUserId": viewer.UserID}).want(t, 204)
	var ke struct {
		By     string `json:"by"`
		Reason string `json:"reason"`
	}
	decodeInto(t, vw.waitFor("moderation.kicked"), &ke)
	if ke.By != host.UserID || ke.Reason != "kicked" {
		t.Fatalf("踢人通知异常: %+v", ke)
	}
	vw.expectClosed()

	var le memberLeftEvt
	decodeInto(t, hw.waitFor("member.left"), &le)
	if le.UserID != viewer.UserID || le.Reason != "kicked" {
		t.Fatalf("member.left 异常: %+v", le)
	}
	waitRemoved(t, e.media, viewer.UserID)

	// 被踢后不能再进房（进房资格已被收回）
	vw2 := e.ws(viewer.Token)
	vw2.send("join", map[string]string{"roomId": ri.RoomID})
	decodeInto(t, vw2.waitFor("error"), &ee)
	if ee.Code != "FORBIDDEN" {
		t.Fatalf("被踢后重新加入应 FORBIDDEN，实际 %+v", ee)
	}
}

func TestControlGrantExclusive(t *testing.T) {
	e := newEnv(t)
	host := e.session("windows")
	a := e.session("android")
	b := e.session("androidtv")
	ri := e.createRoom(host.Token, nil)
	e.joinRoom(a.Token, ri.Code)
	e.joinRoom(b.Token, ri.Code)

	hw := e.ws(host.Token)
	e.wsJoin(hw, ri.RoomID)
	aw := e.ws(a.Token)
	e.wsJoin(aw, ri.RoomID)
	bw := e.ws(b.Token)
	e.wsJoin(bw, ri.RoomID)

	// 授予 a
	e.req("POST", "/api/rooms/"+ri.RoomID+"/control", host.Token,
		map[string]interface{}{"targetUserId": a.UserID}).want(t, 204)
	var ge struct {
		ControllerID   string `json:"controllerId"`
		ControllerName string `json:"controllerName"`
	}
	decodeInto(t, hw.waitFor("control.granted"), &ge)
	if ge.ControllerID != a.UserID || ge.ControllerName != a.Username {
		t.Fatalf("control.granted 异常: %+v", ge)
	}
	aw.waitFor("control.granted")

	// a 的控制事件转发给房主
	aw.send("control.event", map[string]interface{}{"kind": "mouse.move", "x": 0.5, "y": 0.4, "seq": 7})
	var ce map[string]interface{}
	decodeInto(t, hw.waitFor("control.event"), &ce)
	if ce["kind"] != "mouse.move" || ce["seq"].(float64) != 7 || ce["x"].(float64) != 0.5 {
		t.Fatalf("control.event 转发内容异常: %+v", ce)
	}

	// b 不是控制者 → NOT_CONTROLLER
	var ee errorEvt
	bw.send("control.event", map[string]interface{}{"kind": "mouse.move", "x": 0.1, "y": 0.1, "seq": 1})
	decodeInto(t, bw.waitFor("error"), &ee)
	if ee.Code != "NOT_CONTROLLER" {
		t.Fatalf("非控制者错误码异常: %+v", ee)
	}

	// 房主自己是被控端，不能发控制事件
	hw.send("control.event", map[string]interface{}{"kind": "mouse.move", "x": 0.1, "y": 0.1, "seq": 2})
	decodeInto(t, hw.waitFor("error"), &ee)
	if ee.Code != "NOT_CONTROLLER" {
		t.Fatalf("房主不应能发控制事件: %+v", ee)
	}

	// 改授 b → a 被收回且失去权限
	e.req("POST", "/api/rooms/"+ri.RoomID+"/control", host.Token,
		map[string]interface{}{"targetUserId": b.UserID}).want(t, 204)
	aw.waitFor("control.revoked")
	decodeInto(t, bw.waitFor("control.granted"), &ge)
	if ge.ControllerID != b.UserID {
		t.Fatalf("改授后 control.granted 异常: %+v", ge)
	}
	aw.send("control.event", map[string]interface{}{"kind": "key", "code": "KeyA", "down": true, "seq": 3})
	decodeInto(t, aw.waitFor("error"), &ee)
	if ee.Code != "NOT_CONTROLLER" {
		t.Fatalf("被收回后应 NOT_CONTROLLER: %+v", ee)
	}
	bw.send("control.event", map[string]interface{}{"kind": "mouse.wheel", "dx": 0, "dy": 120, "seq": 4})
	decodeInto(t, hw.waitFor("control.event"), &ce)
	if ce["kind"] != "mouse.wheel" {
		t.Fatalf("b 的控制事件未转发: %+v", ce)
	}

	// 收回控制权
	e.req("POST", "/api/rooms/"+ri.RoomID+"/control", host.Token,
		map[string]interface{}{"targetUserId": nil}).want(t, 204)
	bw.waitFor("control.revoked")
}

func TestChatHistory(t *testing.T) {
	e := newEnv(t)
	host := e.session("windows")
	viewer := e.session("android")
	ri := e.createRoom(host.Token, nil)

	hw := e.ws(host.Token)
	e.wsJoin(hw, ri.RoomID)
	for _, msg := range []struct{ text, kind string }{
		{"第一条", "chat"},
		{"第二条弹幕", "danmaku"},
		{"第三条", "chat"},
	} {
		hw.send("chat.send", map[string]string{"text": msg.text, "kind": msg.kind})
		hw.waitFor("chat.message")
	}

	// 后进房者从快照拿到历史
	e.joinRoom(viewer.Token, ri.Code)
	vw := e.ws(viewer.Token)
	snap := decodeSnapshot(t, e.wsJoin(vw, ri.RoomID))
	if len(snap.ChatHistory) != 3 {
		t.Fatalf("聊天历史条数应为 3，实际 %d: %+v", len(snap.ChatHistory), snap.ChatHistory)
	}
	if snap.ChatHistory[1]["kind"] != "danmaku" || snap.ChatHistory[1]["text"] != "第二条弹幕" {
		t.Fatalf("历史消息内容/顺序异常: %+v", snap.ChatHistory)
	}
	if snap.ChatHistory[2]["text"] != "第三条" {
		t.Fatalf("历史消息最后一条异常: %+v", snap.ChatHistory[2])
	}
}

func TestHostDisconnectClosesRoom(t *testing.T) {
	e := newEnv(t)
	host := e.session("windows")
	viewer := e.session("android")
	ri := e.createRoom(host.Token, nil)
	e.joinRoom(viewer.Token, ri.Code)

	hw := e.ws(host.Token)
	e.wsJoin(hw, ri.RoomID)
	vw := e.ws(viewer.Token)
	e.wsJoin(vw, ri.RoomID)

	// 房主断开 → 房间立即关闭
	_ = hw.c.Close()

	var ce struct {
		Reason string `json:"reason"`
	}
	decodeInto(t, vw.waitFor("room.closed"), &ce)
	if ce.Reason == "" {
		t.Fatalf("room.closed 原因异常: %+v", ce)
	}
	vw.expectClosed()

	// 房间回收：HTTP 查询 410
	deadline := time.Now().Add(3 * time.Second)
	for {
		r := e.req("GET", "/api/rooms/"+ri.RoomID, viewer.Token, nil)
		if r.Status == 410 && r.ErrCode(t) == "ROOM_CLOSED" {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("房主断线后房间未回收: status=%d body=%s", r.Status, string(r.Body))
		}
		time.Sleep(20 * time.Millisecond)
	}
	waitRemoved(t, e.media, host.UserID)
}

func TestPublishStateAndAutoQuality(t *testing.T) {
	e := newEnv(t)
	host := e.session("windows")
	viewer := e.session("android")
	ri := e.createRoom(host.Token, map[string]string{"maxOriginalLayer": "q"})
	e.joinRoom(viewer.Token, ri.Code)

	hw := e.ws(host.Token)
	e.wsJoin(hw, ri.RoomID)
	vw := e.ws(viewer.Token)
	e.wsJoin(vw, ri.RoomID)

	// 房主开始共享：3 层 simulcast + 系统声音 + 麦克风
	e.media.publish(host.UserID, rtc.PublishState{
		Video:       true,
		SystemAudio: true,
		Mic:         true,
		Layers:      []rtc.Layer{rtc.LayerQ, rtc.LayerHD, rtc.LayerSD},
		MaxHeight:   2160,
		MaxFPS:      120,
	})
	var hs struct {
		MaxOriginalLayer string   `json:"maxOriginalLayer"`
		Publishing       bool     `json:"publishing"`
		Layers           []string `json:"layers"`
	}
	decodeInto(t, hw.waitFor("host.state"), &hs)
	if !hs.Publishing || len(hs.Layers) != 3 || hs.Layers[0] != "q" {
		t.Fatalf("host.state 异常: %+v", hs)
	}
	vw.waitFor("host.state")

	// 房主发布后，房客自动订阅房主（auto → 最高可用 q）
	waitSubscribed(t, e.media, viewer.UserID, host.UserID, rtc.LayerQ)

	// 连续 3 次质量差 → 自动降一档（q → hd）
	for i := 0; i < 3; i++ {
		e.media.statsEvent(viewer.UserID, host.UserID, rtc.Stats{
			BitrateKbps: 200, LossPct: 12, RTTMs: 600, Layer: rtc.LayerQ,
		})
	}
	var qe struct {
		UserID string `json:"userId"`
		Layer  string `json:"layer"`
		Reason string `json:"reason"`
	}
	decodeInto(t, vw.waitFor("quality.changed"), &qe)
	if qe.Layer != "hd" || qe.Reason != "auto" || qe.UserID != viewer.UserID {
		t.Fatalf("首次自动降档异常: %+v", qe)
	}
	waitSubscribed(t, e.media, viewer.UserID, host.UserID, rtc.LayerHD)

	// 再连续 3 次差 → 降到 sd
	for i := 0; i < 3; i++ {
		e.media.statsEvent(viewer.UserID, host.UserID, rtc.Stats{
			BitrateKbps: 200, LossPct: 12, RTTMs: 600, Layer: rtc.LayerHD,
		})
	}
	decodeInto(t, vw.waitFor("quality.changed"), &qe)
	if qe.Layer != "sd" {
		t.Fatalf("第二次自动降档应到 sd: %+v", qe)
	}

	// 连续 10 次良好 → 回升一档
	for i := 0; i < 10; i++ {
		e.media.statsEvent(viewer.UserID, host.UserID, rtc.Stats{
			BitrateKbps: 3000, LossPct: 0, RTTMs: 40, Layer: rtc.LayerSD,
		})
	}
	decodeInto(t, vw.waitFor("quality.changed"), &qe)
	if qe.Layer != "hd" || qe.Reason != "auto" {
		t.Fatalf("网络恢复后应回升 hd: %+v", qe)
	}

	// 房主停止共享 → publishing=false
	e.media.publish(host.UserID, rtc.PublishState{})
	decodeInto(t, hw.waitFor("host.state"), &hs)
	if hs.Publishing {
		t.Fatalf("停止共享后 publishing 应为 false: %+v", hs)
	}
}

func TestMicPublishAutoSubscribe(t *testing.T) {
	e := newEnv(t)
	host := e.session("windows")
	v1 := e.session("android")
	v2 := e.session("androidtv")
	ri := e.createRoom(host.Token, nil)
	e.joinRoom(v1.Token, ri.Code)
	e.joinRoom(v2.Token, ri.Code)

	hw := e.ws(host.Token)
	e.wsJoin(hw, ri.RoomID)
	w1 := e.ws(v1.Token)
	e.wsJoin(w1, ri.RoomID)
	w2 := e.ws(v2.Token)
	e.wsJoin(w2, ri.RoomID)

	// 房客开麦：房主与其他房客都订阅该房客
	w1.send("mic.state", map[string]interface{}{"on": true})
	var ue memberUpdatedEvt
	decodeInto(t, hw.waitFor("member.updated"), &ue)
	if ue.UserID != v1.UserID || ue.Patch.MicOn == nil || !*ue.Patch.MicOn {
		t.Fatalf("mic.state 广播异常: %+v", ue)
	}
	waitSubscribed(t, e.media, host.UserID, v1.UserID, rtc.LayerAuto)
	waitSubscribed(t, e.media, v2.UserID, v1.UserID, rtc.LayerAuto)

	// 媒体层确认发布后同样触发自动订阅（幂等）
	e.media.publish(v1.UserID, rtc.PublishState{Mic: true, MicID: "mic-1"})
	waitSubscribed(t, e.media, host.UserID, v1.UserID, rtc.LayerAuto)

	// 关麦 → 取消订阅
	w1.send("mic.state", map[string]interface{}{"on": false})
	decodeInto(t, hw.waitFor("member.updated"), &ue)
	if ue.Patch.MicOn == nil || *ue.Patch.MicOn {
		t.Fatalf("关麦广播异常: %+v", ue)
	}
	deadline := time.Now().Add(3 * time.Second)
	for {
		if _, ok := e.media.subscribed(host.UserID, v1.UserID); !ok {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("关麦后未取消订阅")
		}
		time.Sleep(5 * time.Millisecond)
	}
}

func TestSignalRelay(t *testing.T) {
	e := newEnv(t)
	host := e.session("windows")
	viewer := e.session("android")
	ri := e.createRoom(host.Token, nil)
	e.joinRoom(viewer.Token, ri.Code)

	hw := e.ws(host.Token)
	e.wsJoin(hw, ri.RoomID)
	vw := e.ws(viewer.Token)
	e.wsJoin(vw, ri.RoomID)

	// 客户端 → 服务端 → media.HandleSignal（type 字段保留）
	vw.send("rtc.signal", map[string]interface{}{
		"peer": "sub", "kind": "answer", "sdp": "v=0\r\n", "type": "answer",
		"sdpMid": "0", "sdpMLineIndex": 0, "candidate": "candidate:1 1 udp",
	})
	deadline := time.Now().Add(3 * time.Second)
	var rec signalRec
	for {
		if got, ok := e.media.lastSignal(); ok && got.ID == viewer.UserID {
			rec = got
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("media.HandleSignal 未收到客户端信令")
		}
		time.Sleep(5 * time.Millisecond)
	}
	if rec.Sig.Peer != "sub" || rec.Sig.Kind != "answer" || rec.Sig.Type != "answer" || rec.Sig.SDP != "v=0\r\n" {
		t.Fatalf("信令字段未原样透传: %+v", rec.Sig)
	}
	if rec.Sig.SDPMLineIndex == nil || *rec.Sig.SDPMLineIndex != 0 {
		t.Fatalf("sdpMLineIndex 未透传: %+v", rec.Sig.SDPMLineIndex)
	}

	// media → 服务端 → 客户端
	if err := e.media.signal(viewer.UserID, rtc.Signal{
		Peer: "sub", Kind: "offer", SDP: "v=0\r\n", Type: "offer", Candidate: "cand", SDPMid: "0",
	}); err != nil {
		t.Fatalf("OnSignal 转发失败: %v", err)
	}
	var se struct {
		Peer      string `json:"peer"`
		Kind      string `json:"kind"`
		SDP       string `json:"sdp"`
		Type      string `json:"type"`
		Candidate string `json:"candidate"`
		SDPMid    string `json:"sdpMid"`
	}
	decodeInto(t, vw.waitFor("rtc.signal"), &se)
	if se.Peer != "sub" || se.Kind != "offer" || se.Type != "offer" || se.SDP != "v=0\r\n" || se.Candidate != "cand" {
		t.Fatalf("下发信令内容异常: %+v", se)
	}
}

func TestWSGuardsAndReconnect(t *testing.T) {
	e := newEnv(t)
	host := e.session("windows")
	viewer := e.session("android")
	ri := e.createRoom(host.Token, nil)

	// 未通过 HTTP join 就 WS join → FORBIDDEN
	vw := e.ws(viewer.Token)
	var ee errorEvt
	vw.send("join", map[string]string{"roomId": ri.RoomID})
	decodeInto(t, vw.waitFor("error"), &ee)
	if ee.Code != "FORBIDDEN" {
		t.Fatalf("未取得进房资格应 FORBIDDEN: %+v", ee)
	}

	// 未 join 就发聊天 → BAD_REQUEST
	vw.send("chat.send", map[string]string{"text": "hi", "kind": "chat"})
	decodeInto(t, vw.waitFor("error"), &ee)
	if ee.Code != "BAD_REQUEST" {
		t.Fatalf("未 join 发消息应 BAD_REQUEST: %+v", ee)
	}

	// 无效 token 拒绝升级
	u := strings.Replace(e.srv.URL, "http://", "ws://", 1) + "/ws?token=" + url.QueryEscape("bogus-token")
	if c, _, err := websocket.DefaultDialer.Dial(u, nil); err == nil {
		_ = c.Close()
		t.Fatalf("无效 token 不应能建立 WS")
	}

	// 正常进房 → 断线 → 重连直接 join（服务端保留进房资格）
	hw := e.ws(host.Token)
	e.wsJoin(hw, ri.RoomID)
	e.joinRoom(viewer.Token, ri.Code)
	v2 := e.ws(viewer.Token)
	snap := decodeSnapshot(t, e.wsJoin(v2, ri.RoomID))
	if !hasMember(snap, viewer.UserID) {
		t.Fatalf("首次进房快照缺少房客")
	}
	_ = v2.c.Close()
	// 房主收到离开
	var le memberLeftEvt
	decodeInto(t, hw.waitFor("member.left"), &le)
	if le.UserID != viewer.UserID {
		t.Fatalf("断线未广播 member.left: %+v", le)
	}

	v3 := e.ws(viewer.Token)
	snap = decodeSnapshot(t, e.wsJoin(v3, ri.RoomID))
	if !hasMember(snap, viewer.UserID) {
		t.Fatalf("断线重连后快照缺少房客（进房资格未保留）")
	}
}

func TestSessionRateLimit(t *testing.T) {
	e := newEnv(t)
	e.ip = "10.42.42.42"
	for i := 0; i < 10; i++ { // 与 session 10/min/IP 的 burst 对齐
		e.do("POST", "/api/session", "", map[string]string{"device": "web"}, nil).want(t, 201)
	}
	e.do("POST", "/api/session", "", map[string]string{"device": "web"}, nil).
		wantCode(t, 429, "RATE_LIMITED")
	// 其他 IP 不受影响
	e.ip = "10.42.42.43"
	e.do("POST", "/api/session", "", map[string]string{"device": "web"}, nil).want(t, 201)
}
