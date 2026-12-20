package api

import (
	"crypto/hmac"
	"crypto/sha1"
	"encoding/base64"
	"fmt"
	"net"
	"net/http"
	"strconv"
	"strings"
	"time"
)

// ICEserver WebRTC iceServers 条目（协议 3.1）。
type ICEserver struct {
	URLs       []string `json:"urls"`
	Username   string   `json:"username,omitempty"`
	Credential string   `json:"credential,omitempty"`
}

// turnCredentialTTL TURN 临时凭据有效期（协议：3600s）。
const turnCredentialTTL = time.Hour

// iceHost 计算对客户端可见的 ICE 主机名：
// publicIp（1:1 NAT）> host（外部域名/IP）> 回落请求 Host。
func (a *API) iceHost(reqHost string) string {
	pick := func(s string) string {
		s = strings.TrimSpace(s)
		if s == "" || IsPlaceholder(s) {
			return ""
		}
		return s
	}
	if h := pick(a.cfg.PublicIP); h != "" {
		return h
	}
	if h := pick(a.cfg.Host); h != "" {
		return h
	}
	h := reqHost
	if host, _, err := net.SplitHostPort(reqHost); err == nil {
		h = host
	}
	if h == "" {
		h = "127.0.0.1"
	}
	return h
}

// iceServers 构造 iceServers 列表：STUN 总是返回；TURN 仅在配置了密钥时返回
// （HMAC-SHA1 临时凭据，username=<expiryUnix>:<userId>）。
func (a *API) iceServers(host, userID string) []ICEserver {
	// STUN/TURN 使用独立的媒体域名（mediaHost），可与 HTTP/WS 的 host 不同；
	// STUN 与媒体 UDP 端口复用（服务端在媒体端口内置了最小 STUN 应答器）。
	mediaHost := a.cfg.EffectiveMediaHost()
	mediaPort := strconv.Itoa(a.cfg.EffectiveMediaUDPPort())
	out := []ICEserver{
		{URLs: []string{"stun:" + net.JoinHostPort(mediaHost, mediaPort)}},
	}
	port := strconv.Itoa(a.cfg.EffectiveTurnPort())
	secret := a.cfg.effectiveTurnSecret()
	if secret == "" {
		return out
	}
	expiry := a.now().Add(turnCredentialTTL).Unix()
	username := fmt.Sprintf("%d:%s", expiry, userID)
	mac := hmac.New(sha1.New, []byte(secret))
	mac.Write([]byte(username))
	credential := base64.StdEncoding.EncodeToString(mac.Sum(nil))
	out = append(out, ICEserver{
		URLs: []string{
			"turn:" + net.JoinHostPort(mediaHost, port) + "?transport=udp",
			"turn:" + net.JoinHostPort(mediaHost, port) + "?transport=tcp",
		},
		Username:   username,
		Credential: credential,
	})
	return out
}

// requestHost 取请求的 Host（用于 ICE 回退）。
func requestHost(r *http.Request) string {
	if r == nil {
		return ""
	}
	return r.Host
}
