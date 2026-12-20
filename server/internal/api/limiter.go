package api

import (
	"sync"
	"time"
)

// rateLimiter 简易令牌桶限流（按 key，通常是 "接口|IP"）。
type rateLimiter struct {
	mu      sync.Mutex
	buckets map[string]*bucket
	lastGC  time.Time
}

type bucket struct {
	tokens float64
	last   time.Time
	rate   float64 // 每秒补充的令牌数
	burst  float64 // 桶容量
}

func newRateLimiter() *rateLimiter {
	return &rateLimiter{buckets: map[string]*bucket{}, lastGC: time.Now()}
}

// allow 判断是否允许一次请求。
func (l *rateLimiter) allow(key string, ratePerSec float64, burst int) bool {
	now := time.Now()
	l.mu.Lock()
	defer l.mu.Unlock()
	if now.Sub(l.lastGC) > 10*time.Minute {
		l.gcLocked(now)
	}
	b, ok := l.buckets[key]
	if !ok {
		b = &bucket{tokens: float64(burst), last: now, rate: ratePerSec, burst: float64(burst)}
		l.buckets[key] = b
	}
	elapsed := now.Sub(b.last).Seconds()
	if elapsed > 0 {
		b.tokens += elapsed * b.rate
		if b.tokens > b.burst {
			b.tokens = b.burst
		}
		b.last = now
	}
	if b.tokens < 1 {
		return false
	}
	b.tokens--
	return true
}

func (l *rateLimiter) gcLocked(now time.Time) {
	for k, b := range l.buckets {
		if now.Sub(b.last) > 30*time.Minute {
			delete(l.buckets, k)
		}
	}
	l.lastGC = now
}

// 限流参数（协议/T3 要求）：session 10/min/IP，upload 1/s/IP。
const (
	sessionRatePerSec = 10.0 / 60.0
	sessionBurst      = 10
	uploadRatePerSec  = 1.0
	uploadBurst       = 1
)
