//go:build nosfu

// 纯信令构建：不链接媒体层，用于业务层单独调试 / CI 在媒体层未就绪时跑业务测试。
package main

import (
	"quickshare/server/internal/rtc"
)

func newMediaServer(cfg rtc.Config, ev rtc.Events) (rtc.Server, error) {
	return nil, nil
}
