//go:build !nosfu

// 媒体层装配：默认构建链接 server/internal/sfu（T2 实现）。
// 若媒体层尚未就绪，可用 `go build -tags nosfu` 得到纯信令版本（仅供业务层调试）。
package main

import (
	"quickshare/server/internal/rtc"
	"quickshare/server/internal/sfu"
)

func newMediaServer(cfg rtc.Config, ev rtc.Events) (rtc.Server, error) {
	return sfu.New(cfg, ev)
}
