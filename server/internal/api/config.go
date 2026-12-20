package api

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"

	"quickshare/server/internal/rtc"
)

// Version 服务端版本号（构建期可被 -ldflags -X 覆盖）。
var Version = "1.0.0"

// TLSConfig TLS 配置。证书为空时启动阶段自动生成自签名证书（仅建议用于内网/测试）。
type TLSConfig struct {
	Enabled  bool
	Port     int
	CertFile string
	KeyFile  string
}

// Config 业务层配置：来自 config/quickshare.config.json 的 server/room/quality 段，
// 并允许 QS_* 环境变量覆盖（优先级：环境变量 > 文件 > 默认值）。
type Config struct {
	Host         string // 客户端 HTTP/WS 域名（NAT 外侧）
	MediaHost    string // 客户端 UDP/ICE 域名（可与 Host 不同，例如 media.example.com）
	PublicIP     string
	InternalHost string
	APIPort      int
	MediaUDPPort int
	TurnPort     int
	// 对外端口（NAT 端口映射时与监听端口不同；0 表示与监听端口一致，仅影响客户端构建与 /api/ice）
	PublicAPIPort      int
	PublicMediaUDPPort int
	PublicTurnPort     int
	Bind               string
	DataDir            string
	TokenSecret        string
	TurnSecret         string
	TLS                TLSConfig
	MaxMembers         int
	CodeTTLHours       int
	ChatHistory        int
	Layers             []rtc.LayerSpec
	LogLevel           string
}

// fileConfig 与仓库根 config/quickshare.config.json 对齐。
type fileConfig struct {
	Server struct {
		Host               string `json:"host"`
		MediaHost          string `json:"mediaHost"`
		PublicIP           string `json:"publicIp"`
		InternalHost       string `json:"internalHost"`
		APIPort            int    `json:"apiPort"`
		MediaUDPPort       int    `json:"mediaUdpPort"`
		TurnPort           int    `json:"turnPort"`
		PublicAPIPort      int    `json:"publicApiPort"`
		PublicMediaUDPPort int    `json:"publicMediaUdpPort"`
		PublicTurnPort     int    `json:"publicTurnPort"`
		TLS                struct {
			Enabled  bool   `json:"enabled"`
			Port     int    `json:"port"`
			CertFile string `json:"certFile"`
			KeyFile  string `json:"keyFile"`
		} `json:"tls"`
		Bind        string `json:"bind"`
		DataDir     string `json:"dataDir"`
		TokenSecret string `json:"tokenSecret"`
		TurnSecret  string `json:"turnSecret"`
	} `json:"server"`
	Room struct {
		MaxMembers   int `json:"maxMembers"`
		CodeTTLHours int `json:"codeTtlHours"`
		ChatHistory  int `json:"chatHistory"`
	} `json:"room"`
	Quality struct {
		Layers []rtc.LayerSpec `json:"layers"`
	} `json:"quality"`
}

// DefaultConfig 返回内置默认配置（等同于仓库配置文件）。
func DefaultConfig() *Config {
	return &Config{
		Host:         "",
		PublicIP:     "",
		InternalHost: "",
		APIPort:      8080,
		MediaUDPPort: 40000,
		TurnPort:     3478,
		Bind:         "0.0.0.0",
		DataDir:      "./data",
		TLS:          TLSConfig{Enabled: false, Port: 8443},
		MaxMembers:   50,
		CodeTTLHours: 24,
		ChatHistory:  100,
		Layers:       defaultLayers(),
	}
}

func defaultLayers() []rtc.LayerSpec {
	return []rtc.LayerSpec{
		{ID: rtc.LayerQ, Name: "原画", MaxHeight: 2160, MaxFPS: 120, BitrateKbps: 30000},
		{ID: rtc.LayerHD, Name: "高清", MaxHeight: 1080, MaxFPS: 60, BitrateKbps: 8000},
		{ID: rtc.LayerSD, Name: "流畅", MaxHeight: 720, MaxFPS: 30, BitrateKbps: 2500},
	}
}

// SearchConfigPaths 默认配置文件搜索顺序（相对当前工作目录）。
var SearchConfigPaths = []string{
	"config/quickshare.config.json",
	filepath.Join("..", "config", "quickshare.config.json"),
	filepath.Join("..", "..", "config", "quickshare.config.json"),
	filepath.Join("server", "configs", "quickshare.config.json"),
	filepath.Join("configs", "quickshare.config.json"),
	"quickshare.config.json",
}

// ResolveConfigPath 解析配置文件路径：显式路径优先，否则按搜索顺序找第一个存在的文件。
// 返回空字符串表示未找到（此时使用默认配置）。
func ResolveConfigPath(explicit string) (string, error) {
	if explicit == "" {
		explicit = os.Getenv("QS_CONFIG")
	}
	if explicit != "" {
		if _, err := os.Stat(explicit); err != nil {
			return "", fmt.Errorf("配置文件不可读: %s: %w", explicit, err)
		}
		return explicit, nil
	}
	for _, p := range SearchConfigPaths {
		if st, err := os.Stat(p); err == nil && !st.IsDir() {
			return p, nil
		}
	}
	return "", nil
}

// LoadConfig 读取配置文件并应用环境变量覆盖。path 为空时按默认顺序搜索。
func LoadConfig(path string) (*Config, error) {
	cfg := DefaultConfig()
	resolved, err := ResolveConfigPath(path)
	if err != nil {
		return nil, err
	}
	if resolved != "" {
		raw, err := os.ReadFile(resolved)
		if err != nil {
			return nil, fmt.Errorf("读取配置失败: %w", err)
		}
		var fc fileConfig
		if err := json.Unmarshal(raw, &fc); err != nil {
			return nil, fmt.Errorf("解析配置失败 %s: %w", resolved, err)
		}
		applyFileConfig(cfg, &fc)
	}
	applyEnvConfig(cfg)
	if err := cfg.Validate(); err != nil {
		return nil, err
	}
	return cfg, nil
}

func applyFileConfig(cfg *Config, fc *fileConfig) {
	if fc.Server.Host != "" {
		cfg.Host = fc.Server.Host
	}
	cfg.MediaHost = fc.Server.MediaHost
	if fc.Server.PublicIP != "" {
		cfg.PublicIP = fc.Server.PublicIP
	}
	cfg.InternalHost = fc.Server.InternalHost
	if fc.Server.APIPort != 0 {
		cfg.APIPort = fc.Server.APIPort
	}
	if fc.Server.MediaUDPPort != 0 {
		cfg.MediaUDPPort = fc.Server.MediaUDPPort
	}
	if fc.Server.TurnPort != 0 {
		cfg.TurnPort = fc.Server.TurnPort
	}
	cfg.PublicAPIPort = fc.Server.PublicAPIPort
	cfg.PublicMediaUDPPort = fc.Server.PublicMediaUDPPort
	cfg.PublicTurnPort = fc.Server.PublicTurnPort
	if fc.Server.Bind != "" {
		cfg.Bind = fc.Server.Bind
	}
	if fc.Server.DataDir != "" {
		cfg.DataDir = fc.Server.DataDir
	}
	cfg.TokenSecret = fc.Server.TokenSecret
	cfg.TurnSecret = fc.Server.TurnSecret
	cfg.TLS = TLSConfig{
		Enabled:  fc.Server.TLS.Enabled,
		Port:     orInt(fc.Server.TLS.Port, 8443),
		CertFile: fc.Server.TLS.CertFile,
		KeyFile:  fc.Server.TLS.KeyFile,
	}
	if fc.Room.MaxMembers > 0 {
		cfg.MaxMembers = fc.Room.MaxMembers
	}
	if fc.Room.CodeTTLHours > 0 {
		cfg.CodeTTLHours = fc.Room.CodeTTLHours
	}
	if fc.Room.ChatHistory > 0 {
		cfg.ChatHistory = fc.Room.ChatHistory
	}
	if len(fc.Quality.Layers) > 0 {
		cfg.Layers = sanitizeLayers(fc.Quality.Layers)
	}
}

func sanitizeLayers(in []rtc.LayerSpec) []rtc.LayerSpec {
	out := make([]rtc.LayerSpec, 0, len(in))
	seen := map[rtc.Layer]bool{}
	for _, spec := range in {
		switch spec.ID {
		case rtc.LayerQ, rtc.LayerHD, rtc.LayerSD:
			if seen[spec.ID] {
				continue
			}
			seen[spec.ID] = true
			if spec.Name == "" {
				spec.Name = string(spec.ID)
			}
			out = append(out, spec)
		}
	}
	if len(out) == 0 {
		return defaultLayers()
	}
	return out
}

// EffectiveMediaHost 返回客户端用于 STUN/TURN 的域名：mediaHost > host > publicIp。
func (c *Config) EffectiveMediaHost() string {
	for _, v := range []string{c.MediaHost, c.Host} {
		v = strings.TrimSpace(v)
		if v != "" && !IsPlaceholder(v) {
			return v
		}
	}
	if c.PublicIP != "" && !IsPlaceholder(c.PublicIP) {
		return c.PublicIP
	}
	return "127.0.0.1"
}

// EffectiveAPIPort 客户端应连接的 HTTP/WS 端口（端口映射时取 publicApiPort）。
func (c *Config) EffectiveAPIPort() int {
	if c.PublicAPIPort > 0 {
		return c.PublicAPIPort
	}
	return c.APIPort
}

// EffectiveMediaUDPPort 客户端应连接的媒体 UDP 端口。
// 注意：WebRTC ICE 候选端口来自服务端监听 socket，NAT 必须把外部端口原样映射到该端口
// （即 mediaUdpPort 必须等于对外端口），因此 publicMediaUdpPort 仅用于文档/校验。
func (c *Config) EffectiveMediaUDPPort() int {
	if c.PublicMediaUDPPort > 0 {
		return c.PublicMediaUDPPort
	}
	return c.MediaUDPPort
}

// EffectiveTurnPort 客户端应连接的 STUN/TURN 端口。
func (c *Config) EffectiveTurnPort() int {
	if c.PublicTurnPort > 0 {
		return c.PublicTurnPort
	}
	return c.TurnPort
}

// applyEnvConfig 应用 QS_* 环境变量覆盖。
func applyEnvConfig(cfg *Config) {
	cfg.Host = envStr("QS_HOST", cfg.Host)
	cfg.PublicIP = envStr("QS_PUBLIC_IP", cfg.PublicIP)
	cfg.MediaHost = envStr("QS_MEDIA_HOST", cfg.MediaHost)
	cfg.InternalHost = envStr("QS_INTERNAL_HOST", cfg.InternalHost)
	cfg.APIPort = envInt("QS_API_PORT", cfg.APIPort)
	cfg.MediaUDPPort = envInt("QS_MEDIA_UDP_PORT", cfg.MediaUDPPort)
	cfg.TurnPort = envInt("QS_TURN_PORT", cfg.TurnPort)
	cfg.PublicAPIPort = envInt("QS_PUBLIC_API_PORT", cfg.PublicAPIPort)
	cfg.PublicMediaUDPPort = envInt("QS_PUBLIC_MEDIA_UDP_PORT", cfg.PublicMediaUDPPort)
	cfg.PublicTurnPort = envInt("QS_PUBLIC_TURN_PORT", cfg.PublicTurnPort)
	cfg.Bind = envStr("QS_BIND", cfg.Bind)
	cfg.DataDir = envStr("QS_DATA_DIR", cfg.DataDir)
	cfg.TokenSecret = envStr("QS_TOKEN_SECRET", cfg.TokenSecret)
	cfg.TurnSecret = envStr("QS_TURN_SECRET", cfg.TurnSecret)
	cfg.MaxMembers = envInt("QS_MAX_MEMBERS", cfg.MaxMembers)
	cfg.CodeTTLHours = envInt("QS_CODE_TTL_HOURS", cfg.CodeTTLHours)
	cfg.ChatHistory = envInt("QS_CHAT_HISTORY", cfg.ChatHistory)
	cfg.TLS.Enabled = envBool("QS_TLS_ENABLED", cfg.TLS.Enabled)
	cfg.TLS.Port = envInt("QS_TLS_PORT", cfg.TLS.Port)
	cfg.TLS.CertFile = envStr("QS_TLS_CERT", cfg.TLS.CertFile)
	cfg.TLS.KeyFile = envStr("QS_TLS_KEY", cfg.TLS.KeyFile)
	cfg.LogLevel = envStr("QS_LOG_LEVEL", cfg.LogLevel)
}

// Validate 校验关键字段。
func (c *Config) Validate() error {
	if c.APIPort < 0 || c.APIPort > 65535 {
		return fmt.Errorf("apiPort 非法: %d", c.APIPort)
	}
	if c.MediaUDPPort <= 0 || c.MediaUDPPort > 65535 {
		return fmt.Errorf("mediaUdpPort 非法: %d", c.MediaUDPPort)
	}
	if c.TurnPort <= 0 || c.TurnPort > 65535 {
		return fmt.Errorf("turnPort 非法: %d", c.TurnPort)
	}
	if c.TLS.Enabled {
		if c.TLS.Port <= 0 || c.TLS.Port > 65535 {
			return fmt.Errorf("tls.port 非法: %d", c.TLS.Port)
		}
	}
	if c.Bind == "" {
		c.Bind = "0.0.0.0"
	}
	if c.MaxMembers < 2 {
		c.MaxMembers = 2
	}
	if c.ChatHistory < 1 {
		c.ChatHistory = 100
	}
	if c.CodeTTLHours < 1 {
		c.CodeTTLHours = 24
	}
	c.Layers = sanitizeLayers(c.Layers)
	return nil
}

// ListenAddr HTTP 监听地址。
func (c *Config) ListenAddr() string {
	return fmt.Sprintf("%s:%d", c.Bind, c.APIPort)
}

// TLSListenAddr HTTPS 监听地址。
func (c *Config) TLSListenAddr() string {
	return fmt.Sprintf("%s:%d", c.Bind, c.TLS.Port)
}

// RTCConfig 转成媒体层配置。
func (c *Config) RTCConfig() rtc.Config {
	return rtc.Config{
		MediaUDPPort:       c.MediaUDPPort,
		MediaAdvertisePort: c.EffectiveMediaUDPPort(),
		TurnPort:           c.TurnPort,
		PublicIP:           c.PublicIP,
		BindAddress:        c.Bind,
		TurnSecret:         c.effectiveTurnSecret(),
		Layers:             c.Layers,
	}
}

// effectiveTurnSecret 过滤占位符：TURN 仅在真正配置了密钥时启用。
func (c *Config) effectiveTurnSecret() string {
	s := strings.TrimSpace(c.TurnSecret)
	if s == "" || IsPlaceholder(s) {
		return ""
	}
	return s
}

// TurnEnabled 是否启用内嵌 TURN。
func (c *Config) TurnEnabled() bool { return c.effectiveTurnSecret() != "" }

// IsPlaceholder 判断配置占位符（如 __SERVER_HOST__、__TOKEN_SECRET__）。
func IsPlaceholder(s string) bool {
	return strings.HasPrefix(s, "__") && strings.HasSuffix(s, "__")
}

func envStr(key, def string) string {
	if v, ok := os.LookupEnv(key); ok {
		return v
	}
	return def
}

func envInt(key string, def int) int {
	v, ok := os.LookupEnv(key)
	if !ok || strings.TrimSpace(v) == "" {
		return def
	}
	n, err := strconv.Atoi(strings.TrimSpace(v))
	if err != nil {
		return def
	}
	return n
}

func envBool(key string, def bool) bool {
	v, ok := os.LookupEnv(key)
	if !ok {
		return def
	}
	switch strings.ToLower(strings.TrimSpace(v)) {
	case "1", "true", "yes", "on":
		return true
	case "0", "false", "no", "off":
		return false
	}
	return def
}

func orInt(v, def int) int {
	if v == 0 {
		return def
	}
	return v
}
