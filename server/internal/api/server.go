package api

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net"
	"net/http"
	"os"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"quickshare/server/internal/auth"
	"quickshare/server/internal/room"
	"quickshare/server/internal/rtc"
	"quickshare/server/internal/store"
)

// Options API 构造参数。
type Options struct {
	Config *Config
	// Store 已打开的持久化存储（生命周期由调用方管理）。
	Store *store.Store
	// MediaFactory 媒体层构造函数；为 nil 时不启用媒体（纯信令模式，便于测试）。
	MediaFactory func(rtc.Config, rtc.Events) (rtc.Server, error)
	// Logger 可选的 slog logger。
	Logger *slog.Logger
	// Now 可注入时钟（测试用）。
	Now func() time.Time
}

// API 业务层服务：HTTP + WebSocket + 媒体层回调。
type API struct {
	cfg   *Config
	log   *slog.Logger
	store *store.Store
	rooms *room.Manager
	media rtc.Server
	now   func() time.Time

	limiter *rateLimiter
	handler http.Handler

	wsMu sync.Mutex
	ws   map[string]*wsClient

	httpServer *http.Server
	tlsServer  *http.Server
	httpLn     net.Listener
	tlsLn      net.Listener

	cancel  context.CancelFunc
	started atomic.Bool
	closed  atomic.Bool
}

// New 构造业务层服务。
func New(opts Options) (*API, error) {
	if opts.Config == nil {
		return nil, errors.New("api: 缺少配置")
	}
	if opts.Store == nil {
		return nil, errors.New("api: 缺少存储")
	}
	cfg := opts.Config
	if err := cfg.Validate(); err != nil {
		return nil, err
	}
	logger := opts.Logger
	if logger == nil {
		logger = slog.New(slog.NewTextHandler(os.Stdout, &slog.HandlerOptions{Level: slog.LevelInfo}))
	}
	now := opts.Now
	if now == nil {
		now = time.Now
	}
	a := &API{
		cfg:     cfg,
		log:     logger,
		store:   opts.Store,
		now:     now,
		limiter: newRateLimiter(),
		ws:      map[string]*wsClient{},
	}
	a.rooms = room.NewManager(room.Options{
		MaxMembers:  cfg.MaxMembers,
		ChatHistory: cfg.ChatHistory,
		CodeTTL:     time.Duration(cfg.CodeTTLHours) * time.Hour,
		Layers:      cfg.Layers,
		Now:         now,
		Logf:        func(format string, args ...any) { logger.Debug(fmt.Sprintf(format, args...)) },
	})
	if opts.MediaFactory != nil {
		media, err := opts.MediaFactory(cfg.RTCConfig(), a.rooms.Events())
		if err != nil {
			return nil, fmt.Errorf("api: 初始化媒体层失败: %w", err)
		}
		a.media = media
		a.rooms.SetMedia(media)
	}
	a.handler = a.buildHandler()
	return a, nil
}

// Rooms 暴露房间管理器（测试/诊断用）。
func (a *API) Rooms() *room.Manager { return a.rooms }

// Media 暴露媒体层（可能为 nil）。
func (a *API) Media() rtc.Server { return a.media }

// Config 返回配置副本指针。
func (a *API) Config() *Config { return a.cfg }

// Handler 返回组装好的 HTTP handler（供 httptest 使用）。
func (a *API) Handler() http.Handler { return a.handler }

// Start 启动媒体层与 HTTP/HTTPS 监听，并开始房间 TTL 回收。
func (a *API) Start() error {
	if !a.started.CompareAndSwap(false, true) {
		return errors.New("api: 已启动")
	}
	ctx, cancel := context.WithCancel(context.Background())
	a.cancel = cancel

	if a.media != nil {
		if err := a.media.Start(ctx); err != nil {
			cancel()
			return fmt.Errorf("api: 启动媒体层失败: %w", err)
		}
		a.log.Info("媒体层已启动", "udpPort", a.cfg.MediaUDPPort, "turn", a.cfg.TurnEnabled())
	} else {
		a.log.Warn("媒体层未启用（纯信令模式）")
	}

	ln, err := net.Listen("tcp", a.cfg.ListenAddr())
	if err != nil {
		cancel()
		if a.media != nil {
			_ = a.media.Close()
		}
		return fmt.Errorf("api: 监听 %s 失败: %w", a.cfg.ListenAddr(), err)
	}
	a.httpLn = ln
	a.httpServer = &http.Server{
		Handler:           a.handler,
		ReadHeaderTimeout: 10 * time.Second,
		IdleTimeout:       120 * time.Second,
		MaxHeaderBytes:    1 << 20,
	}
	a.log.Info("HTTP 服务已启动", "addr", ln.Addr().String(), "version", Version)
	go func() {
		if err := a.httpServer.Serve(ln); err != nil && !errors.Is(err, http.ErrServerClosed) {
			a.log.Error("HTTP 服务异常退出", "err", err)
		}
	}()

	if a.cfg.TLS.Enabled {
		tlsCfg, err := buildTLSConfig(a.cfg.TLS)
		if err != nil {
			a.log.Error("TLS 初始化失败，仅提供 HTTP", "err", err)
		} else {
			tlsLn, err := net.Listen("tcp", a.cfg.TLSListenAddr())
			if err != nil {
				a.log.Error("HTTPS 监听失败，仅提供 HTTP", "addr", a.cfg.TLSListenAddr(), "err", err)
			} else {
				a.tlsLn = tlsLn
				a.tlsServer = &http.Server{
					Handler:           a.handler,
					TLSConfig:         tlsCfg,
					ReadHeaderTimeout: 10 * time.Second,
					IdleTimeout:       120 * time.Second,
				}
				a.log.Info("HTTPS 服务已启动", "addr", tlsLn.Addr().String())
				go func() {
					if err := a.tlsServer.ServeTLS(tlsLn, "", ""); err != nil && !errors.Is(err, http.ErrServerClosed) {
						a.log.Error("HTTPS 服务异常退出", "err", err)
					}
				}()
			}
		}
	}

	go a.rooms.RunGC(ctx, time.Minute)
	return nil
}

// Addr 返回 HTTP 实际监听地址（Start 之后可用）。
func (a *API) Addr() string {
	if a.httpLn != nil {
		return a.httpLn.Addr().String()
	}
	return a.cfg.ListenAddr()
}

// TLSAddr 返回 HTTPS 实际监听地址。
func (a *API) TLSAddr() string {
	if a.tlsLn != nil {
		return a.tlsLn.Addr().String()
	}
	return a.cfg.TLSListenAddr()
}

// Shutdown 优雅退出：通知房间关闭、停止 HTTP、关闭媒体层。
func (a *API) Shutdown(ctx context.Context) error {
	if !a.closed.CompareAndSwap(false, true) {
		return nil
	}
	a.log.Info("开始优雅退出")
	if a.cancel != nil {
		a.cancel()
	}
	a.rooms.CloseAll("server.shutdown")

	var firstErr error
	if a.httpServer != nil {
		if err := a.httpServer.Shutdown(ctx); err != nil {
			firstErr = err
		}
	}
	if a.tlsServer != nil {
		if err := a.tlsServer.Shutdown(ctx); err != nil && firstErr == nil {
			firstErr = err
		}
	}
	a.closeAllWS()
	if a.media != nil {
		if err := a.media.Close(); err != nil && firstErr == nil {
			firstErr = err
		}
	}
	a.log.Info("服务已退出")
	return firstErr
}

// Close 便捷关闭（测试用，3 秒超时）。
func (a *API) Close() error {
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	return a.Shutdown(ctx)
}

// buildHandler 组装路由与中间件。
func (a *API) buildHandler() http.Handler {
	mux := http.NewServeMux()

	// 公共接口（协议 §0 白名单）。
	mux.HandleFunc("GET /api/health", a.handleHealth)
	mux.HandleFunc("GET /api/time", a.handleTime)
	mux.HandleFunc("GET /api/diag/ping", a.handlePing)
	mux.HandleFunc("POST /api/diag/upload", a.handleUpload)

	// 需鉴权接口。
	mux.HandleFunc("GET /api/ice", a.requireAuth(a.handleICE))
	mux.HandleFunc("POST /api/session", a.handleSession)
	mux.HandleFunc("GET /api/me", a.requireAuth(a.handleMe))
	mux.HandleFunc("POST /api/username", a.requireAuth(a.handleUsername))

	mux.HandleFunc("POST /api/rooms", a.requireAuth(a.handleCreateRoom))
	mux.HandleFunc("POST /api/rooms/join", a.requireAuth(a.handleJoinRoom))
	mux.HandleFunc("GET /api/rooms/{roomId}", a.requireAuth(a.handleGetRoom))
	mux.HandleFunc("POST /api/rooms/{roomId}/close", a.requireAuth(a.handleCloseRoom))
	mux.HandleFunc("POST /api/rooms/{roomId}/kick", a.requireAuth(a.handleKick))
	mux.HandleFunc("POST /api/rooms/{roomId}/mute", a.requireAuth(a.handleMute))
	mux.HandleFunc("POST /api/rooms/{roomId}/control", a.requireAuth(a.handleControl))
	mux.HandleFunc("POST /api/rooms/{roomId}/quality", a.requireAuth(a.handleQuality))

	// WebSocket。
	mux.HandleFunc("GET /ws", a.handleWS)

	mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		writeError(w, http.StatusNotFound, "NOT_FOUND", "接口不存在")
	})

	var h http.Handler = mux
	h = a.corsMiddleware(h)
	h = recoverMiddleware(a.log, h)
	h = a.logMiddleware(h)
	return h
}

// --- 中间件 ---

// corsMiddleware 允许三端（file:// 的 Origin 为 null、Android WebView、localhost）跨域。
func (a *API) corsMiddleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h := w.Header()
		h.Set("Access-Control-Allow-Origin", "*")
		h.Set("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
		h.Set("Access-Control-Allow-Headers", "Authorization, Content-Type, X-Requested-With")
		h.Set("Access-Control-Max-Age", "600")
		h.Set("X-Content-Type-Options", "nosniff")
		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		next.ServeHTTP(w, r)
	})
}

// recoverMiddleware panic 兜底。
func recoverMiddleware(logger *slog.Logger, next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		defer func() {
			if rec := recover(); rec != nil {
				logger.Error("请求处理 panic", "path", r.URL.Path, "panic", rec)
				writeError(w, http.StatusInternalServerError, "INTERNAL", "服务端内部错误")
			}
		}()
		next.ServeHTTP(w, r)
	})
}

// statusRecorder 记录状态码用于访问日志。
type statusRecorder struct {
	http.ResponseWriter
	status int
}

func (s *statusRecorder) WriteHeader(code int) {
	s.status = code
	s.ResponseWriter.WriteHeader(code)
}

// Hijack 支持 WebSocket 升级。
func (s *statusRecorder) Hijack() (net.Conn, *bufio.ReadWriter, error) {
	h, ok := s.ResponseWriter.(http.Hijacker)
	if !ok {
		return nil, nil, errors.New("不支持 Hijack")
	}
	return h.Hijack()
}

// logMiddleware 访问日志（只记 path，绝不记 query：WS token 在 query 里）。
func (a *API) logMiddleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		rec := &statusRecorder{ResponseWriter: w, status: http.StatusOK}
		next.ServeHTTP(rec, r)
		if strings.HasPrefix(r.URL.Path, "/ws") {
			return
		}
		a.log.Info("请求", "method", r.Method, "path", r.URL.Path, "status", rec.status, "ms", time.Since(start).Milliseconds())
	})
}

// requireAuth Bearer token 校验中间件。
func (a *API) requireAuth(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		token := bearerToken(r)
		if token == "" {
			writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "缺少 Authorization: Bearer 令牌")
			return
		}
		u, err := a.store.GetByToken(token)
		if err != nil {
			writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "token 无效或已过期")
			return
		}
		next(w, r.WithContext(withUser(r.Context(), u)))
	}
}

// bearerToken 从 Authorization 头取 token。
func bearerToken(r *http.Request) string {
	return auth.BearerToken(r.Header.Get("Authorization"))
}

// clientIP 客户端 IP（兼容 X-Forwarded-For）。
func clientIP(r *http.Request) string {
	if xff := r.Header.Get("X-Forwarded-For"); xff != "" {
		if i := strings.IndexByte(xff, ','); i > 0 {
			return strings.TrimSpace(xff[:i])
		}
		return strings.TrimSpace(xff)
	}
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		return r.RemoteAddr
	}
	return host
}

// withUser / userFrom 在 context 里携带已认证用户。
type ctxKey int

const userCtxKey ctxKey = iota

func withUser(ctx context.Context, u *store.User) context.Context {
	return context.WithValue(ctx, userCtxKey, u)
}

func userFrom(r *http.Request) *store.User {
	u, _ := r.Context().Value(userCtxKey).(*store.User)
	return u
}
