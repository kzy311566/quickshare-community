// Package store 用 bbolt 持久化用户 / token / 用户名占用索引。
//
// 设计要点：
//   - 三个 bucket：users（userId → User JSON）、tokens（token → userId）、
//     names（小写用户名 → userId），后两者是查询索引，保证全服唯一。
//   - 所有写操作在单个 bolt 事务内完成，保证唯一性校验与写入原子。
package store

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"

	bolt "go.etcd.io/bbolt"
)

var (
	// ErrNotFound 记录不存在。
	ErrNotFound = errors.New("store: not found")
	// ErrUsernameTaken 用户名（大小写不敏感）已被占用。
	ErrUsernameTaken = errors.New("store: username taken")
)

var (
	bucketUsers  = []byte("users")
	bucketTokens = []byte("tokens")
	bucketNames  = []byte("names")
)

// User 持久化的用户记录。
type User struct {
	ID        string `json:"id"`
	Username  string `json:"username"`
	Token     string `json:"token"`
	Device    string `json:"device,omitempty"`
	ClientID  string `json:"clientId,omitempty"`
	CreatedAt int64  `json:"createdAt"`
}

// Store bbolt 存储句柄（并发安全，由 bbolt 保证）。
type Store struct {
	db   *bolt.DB
	path string
}

// Open 打开（或创建）数据库文件；父目录不存在时自动创建。
func Open(path string) (*Store, error) {
	if path == "" {
		return nil, errors.New("store: empty db path")
	}
	if dir := filepath.Dir(path); dir != "" && dir != "." {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			return nil, fmt.Errorf("store: mkdir %s: %w", dir, err)
		}
	}
	db, err := bolt.Open(path, 0o600, &bolt.Options{Timeout: 5 * time.Second})
	if err != nil {
		return nil, fmt.Errorf("store: open %s: %w", path, err)
	}
	err = db.Update(func(tx *bolt.Tx) error {
		for _, name := range [][]byte{bucketUsers, bucketTokens, bucketNames} {
			if _, err := tx.CreateBucketIfNotExists(name); err != nil {
				return err
			}
		}
		return nil
	})
	if err != nil {
		_ = db.Close()
		return nil, fmt.Errorf("store: init buckets: %w", err)
	}
	return &Store{db: db, path: path}, nil
}

// Path 数据库文件路径。
func (s *Store) Path() string { return s.path }

// Close 关闭数据库。
func (s *Store) Close() error {
	if s == nil || s.db == nil {
		return nil
	}
	return s.db.Close()
}

// CreateUser 创建用户；用户名（大小写不敏感）冲突返回 ErrUsernameTaken。
func (s *Store) CreateUser(u *User) (*User, error) {
	if u == nil || u.ID == "" || u.Token == "" {
		return nil, errors.New("store: invalid user")
	}
	u.Username = strings.TrimSpace(u.Username)
	key := nameKey(u.Username)
	if key == "" {
		return nil, errors.New("store: empty username")
	}
	copyUser := *u
	err := s.db.Update(func(tx *bolt.Tx) error {
		users := tx.Bucket(bucketUsers)
		tokens := tx.Bucket(bucketTokens)
		names := tx.Bucket(bucketNames)
		if users.Get([]byte(copyUser.ID)) != nil {
			return errors.New("store: user id conflict")
		}
		if tokens.Get([]byte(copyUser.Token)) != nil {
			return errors.New("store: token conflict")
		}
		if names.Get([]byte(key)) != nil {
			return ErrUsernameTaken
		}
		raw, err := json.Marshal(&copyUser)
		if err != nil {
			return err
		}
		if err := users.Put([]byte(copyUser.ID), raw); err != nil {
			return err
		}
		if err := tokens.Put([]byte(copyUser.Token), []byte(copyUser.ID)); err != nil {
			return err
		}
		return names.Put([]byte(key), []byte(copyUser.ID))
	})
	if err != nil {
		return nil, err
	}
	return &copyUser, nil
}

// GetByToken 用 token 查用户。
func (s *Store) GetByToken(token string) (*User, error) {
	if token == "" {
		return nil, ErrNotFound
	}
	var u *User
	err := s.db.View(func(tx *bolt.Tx) error {
		id := tx.Bucket(bucketTokens).Get([]byte(token))
		if len(id) == 0 {
			return ErrNotFound
		}
		raw := tx.Bucket(bucketUsers).Get(id)
		if raw == nil {
			return ErrNotFound
		}
		var out User
		if err := json.Unmarshal(raw, &out); err != nil {
			return err
		}
		u = &out
		return nil
	})
	if err != nil {
		return nil, err
	}
	return u, nil
}

// Get 用 userId 查用户。
func (s *Store) Get(id string) (*User, error) {
	if id == "" {
		return nil, ErrNotFound
	}
	var u *User
	err := s.db.View(func(tx *bolt.Tx) error {
		raw := tx.Bucket(bucketUsers).Get([]byte(id))
		if raw == nil {
			return ErrNotFound
		}
		var out User
		if err := json.Unmarshal(raw, &out); err != nil {
			return err
		}
		u = &out
		return nil
	})
	if err != nil {
		return nil, err
	}
	return u, nil
}

// Rename 修改用户名（已规范化），大小写不敏感唯一；冲突返回 ErrUsernameTaken。
func (s *Store) Rename(id, username string) (*User, error) {
	username = strings.TrimSpace(username)
	key := nameKey(username)
	if key == "" {
		return nil, errors.New("store: empty username")
	}
	var out *User
	err := s.db.Update(func(tx *bolt.Tx) error {
		users := tx.Bucket(bucketUsers)
		names := tx.Bucket(bucketNames)
		raw := users.Get([]byte(id))
		if raw == nil {
			return ErrNotFound
		}
		var u User
		if err := json.Unmarshal(raw, &u); err != nil {
			return err
		}
		owner := names.Get([]byte(key))
		if len(owner) > 0 && string(owner) != id {
			return ErrUsernameTaken
		}
		oldKey := nameKey(u.Username)
		if oldKey != "" && oldKey != key {
			if err := names.Delete([]byte(oldKey)); err != nil {
				return err
			}
		}
		if err := names.Put([]byte(key), []byte(id)); err != nil {
			return err
		}
		u.Username = username
		updated, err := json.Marshal(&u)
		if err != nil {
			return err
		}
		if err := users.Put([]byte(id), updated); err != nil {
			return err
		}
		out = &u
		return nil
	})
	if err != nil {
		return nil, err
	}
	return out, nil
}

// CountUsers 用户总数。
func (s *Store) CountUsers() int {
	n := 0
	_ = s.db.View(func(tx *bolt.Tx) error {
		n = tx.Bucket(bucketUsers).Stats().KeyN
		return nil
	})
	return n
}

// nameKey 用户名唯一性索引 key：大小写不敏感。
func nameKey(name string) string {
	return strings.ToLower(strings.TrimSpace(name))
}
