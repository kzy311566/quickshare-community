package chat

import (
	"strings"
	"testing"
	"time"
)

func TestNormalize(t *testing.T) {
	if _, _, err := Normalize("   ", KindChat); err != ErrEmpty {
		t.Fatalf("空白消息应报错，实际 %v", err)
	}
	if _, _, err := Normalize(strings.Repeat("字", MaxTextRunes+1), KindChat); err != ErrTooLong {
		t.Fatalf("超长消息应报错，实际 %v", err)
	}
	text, kind, err := Normalize("  你好  ", KindDanmaku)
	if err != nil || text != "你好" || kind != KindDanmaku {
		t.Fatalf("去空白/弹幕类型保留失败: %q %q %v", text, kind, err)
	}
	_, kind, _ = Normalize("hi", "bogus")
	if kind != KindChat {
		t.Fatalf("未知 kind 应回落 chat，实际 %q", kind)
	}
}

func TestHistoryCap(t *testing.T) {
	h := NewHistory(3)
	now := time.Now()
	for i := 0; i < 5; i++ {
		h.Add(NewMessage("u_1", "用户1234", "msg"+string(rune('0'+i)), KindChat, now.Add(time.Duration(i)*time.Millisecond)))
	}
	got := h.Snapshot()
	if len(got) != 3 {
		t.Fatalf("历史应只保留 3 条，实际 %d", len(got))
	}
	if got[0].Text != "msg2" || got[2].Text != "msg4" {
		t.Fatalf("历史应为最近 3 条且按旧→新排序: %+v", got)
	}
	if h.Len() != 3 {
		t.Fatalf("Len 应为 3，实际 %d", h.Len())
	}
	// 副本隔离
	got[0].Text = "changed"
	if h.Snapshot()[0].Text == "changed" {
		t.Fatalf("Snapshot 应返回副本")
	}
	if NewHistory(0).limit != 100 {
		t.Fatalf("limit<=0 应回落 100")
	}
}
