// Command quickshare-server 快享 Quick Share 业务服务端。
//
// 职责：身份 / 用户名 / 房间配对码 / WebSocket 信令与聊天 / 媒体层生命周期 / 带宽诊断。
// 媒体面（WebRTC SFU + TURN）由 server/internal/sfu 提供，本程序只做装配与信令转发。
package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"log/slog"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"quickshare/server/internal/api"
	"quickshare/server/internal/store"
)

func main() {
	if err := run(); err != nil {
		fmt.Fprintf(os.Stderr, "启动失败: %v\n", err)
		os.Exit(1)
	}
}

func run() error {
	var (
		configPath string
		dataDir    string
		showVer    bool
		checkOnly  bool
	)
	flag.StringVar(&configPath, "config", "", "配置文件路径（默认搜索 config/quickshare.config.json，可用 QS_CONFIG 指定）")
	flag.StringVar(&dataDir, "data-dir", "", "数据目录（覆盖配置文件里的 server.dataDir）")
	flag.BoolVar(&showVer, "version", false, "打印版本后退出")
	flag.BoolVar(&checkOnly, "check", false, "仅校验配置文件并打印摘要（不启动服务）")
	flag.Parse()

	if showVer {
		fmt.Println("quickshare-server", api.Version)
		return nil
	}

	logger := slog.New(slog.NewTextHandler(os.Stdout, &slog.HandlerOptions{Level: slog.LevelInfo}))
	slog.SetDefault(logger)

	cfg, err := api.LoadConfig(configPath)
	if err != nil {
		return err
	}
	if dataDir != "" {
		cfg.DataDir = dataDir
	}
	if checkOnly {
		fmt.Printf("配置校验通过\n  host=%s\n  publicIp=%s\n  apiPort=%d (对外 %d)\n  mediaUdpPort=%d (对外 %d)\n  turnPort=%d (对外 %d)\n  dataDir=%s\n  tls=%v\n  maxMembers=%d\n",
			cfg.Host, cfg.PublicIP, cfg.APIPort, cfg.EffectiveAPIPort(),
			cfg.MediaUDPPort, cfg.EffectiveMediaUDPPort(), cfg.TurnPort, cfg.EffectiveTurnPort(),
			cfg.DataDir, cfg.TLS.Enabled, cfg.MaxMembers)
		if cfg.MediaUDPPort != cfg.EffectiveMediaUDPPort() {
			fmt.Fprintln(os.Stderr, "警告：媒体 UDP 端口内外不一致，ICE 候选会失配")
		}
		return nil
	}

	if err := os.MkdirAll(cfg.DataDir, 0o755); err != nil {
		return fmt.Errorf("创建数据目录 %s 失败: %w", cfg.DataDir, err)
	}
	if len(cfg.TokenSecret) < 32 {
		logger.Warn("tokenSecret 过短或仍是占位符（建议 32+ 字节随机串）；部署到公网前务必替换，否则 token 可被伪造",
			"tokenSecretLen", len(cfg.TokenSecret))
	}
	if cfg.Host == "" || strings.HasPrefix(cfg.Host, "__") {
		logger.Warn("server.host 未配置（客户端连接地址），/api/ice 将无法给出正确的 STUN/TURN 地址")
	}

	st, err := store.Open(filepath.Join(cfg.DataDir, "quickshare.db"))
	if err != nil {
		return err
	}
	defer func() {
		if err := st.Close(); err != nil {
			logger.Error("关闭存储失败", "err", err)
		}
	}()

	app, err := api.New(api.Options{
		Config:       cfg,
		Store:        st,
		MediaFactory: newMediaServer,
		Logger:       logger,
	})
	if err != nil {
		return err
	}

	// 配置摘要（绝不打印 tokenSecret / turnSecret）。
	resolved, _ := api.ResolveConfigPath(configPath)
	logger.Info("配置已加载",
		"file", resolvedOrDefault(resolved),
		"dataDir", cfg.DataDir,
		"apiPort", cfg.APIPort,
		"mediaUdpPort", cfg.MediaUDPPort,
		"turnPort", cfg.TurnPort,
		"turnEnabled", cfg.TurnEnabled(),
		"tls", cfg.TLS.Enabled,
		"maxMembers", cfg.MaxMembers,
		"version", api.Version,
	)

	if err := app.Start(); err != nil {
		return err
	}

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	<-ctx.Done()
	logger.Info("收到退出信号，开始优雅退出")

	shutdownCtx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if err := app.Shutdown(shutdownCtx); err != nil && !errors.Is(err, context.DeadlineExceeded) {
		logger.Error("优雅退出未完全成功", "err", err)
	}
	return nil
}

func resolvedOrDefault(path string) string {
	if path == "" {
		return "(内置默认配置，未找到配置文件)"
	}
	return path
}
