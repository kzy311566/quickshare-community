package room

import (
	"testing"

	"quickshare/server/internal/rtc"
)

func TestClampLayer(t *testing.T) {
	cfg := DefaultLayers()
	all := []rtc.Layer{rtc.LayerQ, rtc.LayerHD, rtc.LayerSD}
	onlyQ := []rtc.Layer{rtc.LayerQ}

	cases := []struct {
		name      string
		requested rtc.Layer
		ceiling   rtc.Layer
		available []rtc.Layer
		want      rtc.Layer
		wantWhy   string
	}{
		{"auto取最高", rtc.LayerAuto, rtc.LayerQ, all, rtc.LayerQ, "auto"},
		{"显式在原画", rtc.LayerQ, rtc.LayerQ, all, rtc.LayerQ, "user"},
		{"显式在高清", rtc.LayerHD, rtc.LayerQ, all, rtc.LayerHD, "user"},
		{"上限hd时请求q", rtc.LayerQ, rtc.LayerHD, all, rtc.LayerHD, "ceiling"},
		{"上限sd时请求q", rtc.LayerQ, rtc.LayerSD, all, rtc.LayerSD, "ceiling"},
		{"上限hd时auto", rtc.LayerAuto, rtc.LayerHD, all, rtc.LayerHD, "auto"},
		{"只有q可用却请求sd", rtc.LayerSD, rtc.LayerQ, onlyQ, rtc.LayerQ, "user"},
		{"空请求视为auto", "", rtc.LayerQ, all, rtc.LayerQ, "auto"},
		{"未知请求视为auto", "zzz", rtc.LayerQ, all, rtc.LayerQ, "auto"},
		{"未发布视频时按配置层", rtc.LayerAuto, rtc.LayerQ, nil, rtc.LayerQ, "auto"},
		{"上限为空默认q", rtc.LayerHD, "", all, rtc.LayerHD, "user"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got, why := ClampLayer(tc.requested, tc.ceiling, tc.available, cfg)
			if got != tc.want || why != tc.wantWhy {
				t.Fatalf("ClampLayer(%q,%q,%v) = (%q,%q)，期望 (%q,%q)",
					tc.requested, tc.ceiling, tc.available, got, why, tc.want, tc.wantWhy)
			}
		})
	}
}

func TestNextLayers(t *testing.T) {
	cfg := DefaultLayers()
	all := []rtc.Layer{rtc.LayerQ, rtc.LayerHD, rtc.LayerSD}
	if got := nextLowerLayer(rtc.LayerQ, all, cfg); got != rtc.LayerHD {
		t.Fatalf("q 降一档应为 hd，实际 %q", got)
	}
	if got := nextLowerLayer(rtc.LayerSD, all, cfg); got != "" {
		t.Fatalf("sd 已是最低档，不应再降，实际 %q", got)
	}
	if got := nextLowerLayer(rtc.LayerAuto, all, cfg); got != "" {
		t.Fatalf("auto 不应降档，实际 %q", got)
	}
	if got := nextHigherLayer(rtc.LayerSD, all, cfg); got != rtc.LayerHD {
		t.Fatalf("sd 升一档应为 hd，实际 %q", got)
	}
	if got := nextHigherLayer(rtc.LayerQ, all, cfg); got != "" {
		t.Fatalf("q 已最高，不应再升，实际 %q", got)
	}
	if got := bitrateOf(rtc.LayerQ, cfg); got != 30000 {
		t.Fatalf("q 目标码率应为 30000，实际 %d", got)
	}
}

func TestLayerIndex(t *testing.T) {
	if LayerIndex(rtc.LayerQ) != 0 || LayerIndex(rtc.LayerHD) != 1 || LayerIndex(rtc.LayerSD) != 2 {
		t.Fatalf("层序号异常")
	}
	if LayerIndex(rtc.LayerAuto) != -1 || LayerIndex("zzz") != -1 {
		t.Fatalf("未知层应返回 -1")
	}
}

func TestManagerCreateAndLookup(t *testing.T) {
	m := NewManager(Options{MaxMembers: 3, ChatHistory: 5, Layers: DefaultLayers()})
	rm, err := m.Create("u_host", "房主", "windows", "标题", rtc.LayerHD)
	if err != nil {
		t.Fatalf("建房失败: %v", err)
	}
	if len(rm.Code()) != 6 {
		t.Fatalf("配对码应为 6 位: %q", rm.Code())
	}
	if got, err := m.ByCode(rm.Code()); err != nil || got != rm {
		t.Fatalf("按配对码查询失败: %v", err)
	}
	if got, err := m.ByID(rm.ID()); err != nil || got != rm {
		t.Fatalf("按 ID 查询失败: %v", err)
	}
	if _, err := m.ByCode("000000"); err != ErrRoomNotFound {
		t.Fatalf("不存在的配对码应返回 ROOM_NOT_FOUND，实际 %v", err)
	}
	if m.Count() != 1 {
		t.Fatalf("活跃房间数应为 1，实际 %d", m.Count())
	}

	// 关闭后：配对码保留期返回 ROOM_CLOSED
	rm.Close("test")
	if _, err := m.ByCode(rm.Code()); err != ErrRoomClosed {
		t.Fatalf("关闭后配对码应返回 ROOM_CLOSED，实际 %v", err)
	}
	if m.Count() != 0 {
		t.Fatalf("关闭后活跃房间数应为 0，实际 %d", m.Count())
	}
	// 关闭后建房不能复用该配对码（保留期内）
	rm2, err := m.Create("u_host2", "房主2", "windows", "", rtc.LayerQ)
	if err != nil {
		t.Fatalf("再次建房失败: %v", err)
	}
	if rm2.Code() == rm.Code() {
		t.Fatalf("关闭房间的配对码在保留期内不应被复用")
	}
}
