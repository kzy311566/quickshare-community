package store

import (
	"errors"
	"path/filepath"
	"testing"
)

func TestUserLifecycle(t *testing.T) {
	path := filepath.Join(t.TempDir(), "test.db")
	st, err := Open(path)
	if err != nil {
		t.Fatalf("打开存储失败: %v", err)
	}

	u1, err := st.CreateUser(&User{ID: "u_1", Username: "Alice", Token: "tok-1", CreatedAt: 1})
	if err != nil {
		t.Fatalf("创建用户失败: %v", err)
	}
	if u1.ID != "u_1" || u1.Username != "Alice" {
		t.Fatalf("创建用户返回异常: %+v", u1)
	}

	// 大小写不敏感重名
	if _, err := st.CreateUser(&User{ID: "u_2", Username: "alice", Token: "tok-2"}); !errors.Is(err, ErrUsernameTaken) {
		t.Fatalf("大小写重名应返回 ErrUsernameTaken，实际 %v", err)
	}

	// token 查询
	got, err := st.GetByToken("tok-1")
	if err != nil || got.ID != "u_1" {
		t.Fatalf("token 查询失败: %+v %v", got, err)
	}
	if _, err := st.GetByToken("nope"); !errors.Is(err, ErrNotFound) {
		t.Fatalf("未知 token 应 ErrNotFound，实际 %v", err)
	}

	// 同一用户改大小写允许
	if _, err := st.CreateUser(&User{ID: "u_2", Username: "Bob", Token: "tok-2"}); err != nil {
		t.Fatalf("创建第二个用户失败: %v", err)
	}
	if _, err := st.Rename("u_1", "ALICE"); err != nil {
		t.Fatalf("同一用户改大小写应允许: %v", err)
	}
	// 其他人抢名
	if _, err := st.Rename("u_2", "alice"); !errors.Is(err, ErrUsernameTaken) {
		t.Fatalf("改名冲突应 ErrUsernameTaken，实际 %v", err)
	}
	if _, err := st.Rename("u_2", "Carol"); err != nil {
		t.Fatalf("改名失败: %v", err)
	}
	renamed, err := st.Get("u_2")
	if err != nil || renamed.Username != "Carol" {
		t.Fatalf("改名未持久化: %+v %v", renamed, err)
	}

	if n := st.CountUsers(); n != 2 {
		t.Fatalf("用户数应为 2，实际 %d", n)
	}

	// 重开验证持久化
	if err := st.Close(); err != nil {
		t.Fatalf("关闭失败: %v", err)
	}
	st2, err := Open(path)
	if err != nil {
		t.Fatalf("重新打开失败: %v", err)
	}
	defer st2.Close()
	if _, err := st2.GetByToken("tok-1"); err != nil {
		t.Fatalf("token 未持久化: %v", err)
	}
	got2, err := st2.Get("u_1")
	if err != nil || got2.Username != "ALICE" {
		t.Fatalf("改名未持久化: %+v %v", got2, err)
	}
	if _, err := st2.CreateUser(&User{ID: "u_3", Username: "ALICE", Token: "tok-3"}); !errors.Is(err, ErrUsernameTaken) {
		t.Fatalf("重开后重名索引丢失: %v", err)
	}
}

func TestCreateUserValidation(t *testing.T) {
	st, err := Open(filepath.Join(t.TempDir(), "t.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	if _, err := st.CreateUser(nil); err == nil {
		t.Fatalf("nil 用户应报错")
	}
	if _, err := st.CreateUser(&User{ID: "u_1", Username: "  ", Token: "t"}); err == nil {
		t.Fatalf("空用户名应报错")
	}
	if _, err := st.CreateUser(&User{ID: "", Username: "abc", Token: "t"}); err == nil {
		t.Fatalf("空 ID 应报错")
	}
}
