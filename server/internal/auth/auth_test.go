package auth

import (
	"errors"
	"strings"
	"testing"
)

func TestNormalizeUsername(t *testing.T) {
	good := map[string]string{
		"ab":     "ab",
		"  小明  ": "小明",
		"Alice":  "Alice",
		"A_1-b":  "A_1-b",
		"用户1234": "用户1234",
		"一二三四五六七八九十一二三四五六": "一二三四五六七八九十一二三四五六", // 16 个字符
	}
	for in, want := range good {
		got, err := NormalizeUsername(in)
		if err != nil || got != want {
			t.Fatalf("NormalizeUsername(%q) = (%q,%v)，期望 %q", in, got, err, want)
		}
	}

	bad := []string{"a", "", "   ", "abcdefghijklmnopq", "坏 名字", "name!", "a\tb", "a\nb", "🙂🙂", "a/b"}
	for _, in := range bad {
		if _, err := NormalizeUsername(in); !errors.Is(err, ErrUsernameInvalid) && !errors.Is(err, ErrUsernameEmpty) {
			t.Fatalf("NormalizeUsername(%q) 应报错，实际 %v", in, err)
		}
	}
}

func TestTokenAndIDs(t *testing.T) {
	seen := map[string]bool{}
	for i := 0; i < 50; i++ {
		tok, err := NewToken()
		if err != nil {
			t.Fatalf("生成 token 失败: %v", err)
		}
		if len(tok) < 43 {
			t.Fatalf("token 太短: %q", tok)
		}
		if seen[tok] {
			t.Fatalf("token 重复")
		}
		seen[tok] = true
	}
	id, err := NewUserID()
	if err != nil || !strings.HasPrefix(id, "u_") || len(id) != 10 {
		t.Fatalf("用户 ID 格式异常: %q %v", id, err)
	}
	rid, err := NewRoomID()
	if err != nil || !strings.HasPrefix(rid, "r_") {
		t.Fatalf("房间 ID 格式异常: %q %v", rid, err)
	}
	name, err := DefaultUsername()
	if err != nil || !strings.HasPrefix(name, "用户") || len([]rune(name)) != 6 {
		t.Fatalf("默认用户名异常: %q %v", name, err)
	}
}

func TestIsValidCode(t *testing.T) {
	if !IsValidCode("123456") || !IsValidCode("000000") {
		t.Fatalf("合法配对码被拒")
	}
	for _, bad := range []string{"12345", "1234567", "abcdef", "12345a", ""} {
		if IsValidCode(bad) {
			t.Fatalf("非法配对码被接受: %q", bad)
		}
	}
}

func TestBearerToken(t *testing.T) {
	if got := BearerToken("Bearer abc123"); got != "abc123" {
		t.Fatalf("解析失败: %q", got)
	}
	if got := BearerToken("bearer xyz"); got != "xyz" {
		t.Fatalf("大小写不敏感解析失败: %q", got)
	}
	for _, bad := range []string{"", "Basic abc", "Bearer ", "Token abc"} {
		if got := BearerToken(bad); got != "" {
			t.Fatalf("%q 不应解析出 token: %q", bad, got)
		}
	}
}
