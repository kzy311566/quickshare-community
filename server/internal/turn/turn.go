// Package turn 提供内嵌 TURN 服务端与临时凭据生成，作为 NAT 穿透兜底。
//
// 认证使用 TURN REST API 风格的临时凭据（RFC draft-uberti-behave-turn-rest）：
//
//	username   = "<unix 过期时间戳>:<任意用户标识>"
//	credential = base64( HMAC-SHA1(sharedSecret, username) )
//
// 与业务层 GET /api/ice 共用同一 sharedSecret（配置文件 server.turnSecret）。
//
// 端口说明（未写入文档，按任务要求在此注释）：
//   - TURN 监听 cfg.TurnPort，同时开 UDP + TCP（默认 3478）。
//   - TURN relay 使用 UDP 端口小范围 [TurnPort+1, TurnPort+100]（relayPortRange），
//     避免占用过多端口；部署时防火墙需要放行这段范围。relay 仅用于 UDP
//     （WebRTC 媒体不依赖 RFC6062 TCP relay）。
package turn

import (
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha1" //nolint:gosec,gci
	"encoding/base64"
	"encoding/hex"
	"fmt"
	"net"
	"strconv"
	"sync"
	"time"

	"github.com/pion/logging"
	transportv4 "github.com/pion/transport/v4"
	pturn "github.com/pion/turn/v4"
)

// relayPortRange 是 TURN relay 分配使用的 UDP 端口范围大小。
const relayPortRange = 100

// Config 内嵌 TURN 配置。
type Config struct {
	BindAddress string // 监听地址，默认 0.0.0.0
	PublicIP    string // relay 对外广播 IP；空则用 bind 地址
	Port        int    // UDP+TCP 监听端口
	Secret      string // HMAC shared secret；空表示禁用
}

// Server 是内嵌 TURN 服务端句柄。
type Server struct {
	srv  *pturn.Server
	addr string

	closeOnce sync.Once
}

// Start 启动内嵌 TURN（UDP + TCP）。cfg.Secret 为空时返回 (nil, nil) 表示禁用。
func Start(cfg Config) (*Server, error) {
	if cfg.Secret == "" || cfg.Port <= 0 {
		return nil, nil
	}
	bind := cfg.BindAddress
	if bind == "" {
		bind = "0.0.0.0"
	}

	udpConn, err := net.ListenPacket("udp4", net.JoinHostPort(bind, strconv.Itoa(cfg.Port)))
	if err != nil {
		return nil, fmt.Errorf("turn: listen udp %d: %w", cfg.Port, err)
	}
	tcpListener, err := net.Listen("tcp4", net.JoinHostPort(bind, strconv.Itoa(cfg.Port)))
	if err != nil {
		_ = udpConn.Close()

		return nil, fmt.Errorf("turn: listen tcp %d: %w", cfg.Port, err)
	}

	relayIP := relayAddress(bind, cfg.PublicIP, udpConn.LocalAddr())
	minPort := cfg.Port + 1
	maxPort := cfg.Port + relayPortRange
	if maxPort > 65535 {
		maxPort = 65535
	}
	relayGen := func() *pturn.RelayAddressGeneratorPortRange {
		return &pturn.RelayAddressGeneratorPortRange{
			RelayAddress: relayIP,
			Address:      bind,
			MinPort:      uint16(minPort), //nolint:gosec // 端口已校验 <=65535
			MaxPort:      uint16(maxPort), //nolint:gosec // 端口已校验 <=65535
			Net:          hostNet{},
		}
	}

	srv, err := pturn.NewServer(pturn.ServerConfig{
		Realm:       "quickshare",
		AuthHandler: pturn.LongTermTURNRESTAuthHandler(cfg.Secret, logging.NewDefaultLoggerFactory().NewLogger("turn")),
		PacketConnConfigs: []pturn.PacketConnConfig{{
			PacketConn:            udpConn,
			RelayAddressGenerator: relayGen(),
		}},
		ListenerConfigs: []pturn.ListenerConfig{{
			Listener:              tcpListener,
			RelayAddressGenerator: relayGen(),
		}},
	})
	if err != nil {
		_ = udpConn.Close()
		_ = tcpListener.Close()

		return nil, fmt.Errorf("turn: start server: %w", err)
	}

	return &Server{srv: srv, addr: net.JoinHostPort(bind, strconv.Itoa(cfg.Port))}, nil
}

func relayAddress(bind, publicIP string, local net.Addr) net.IP {
	if publicIP != "" {
		if ip := net.ParseIP(publicIP); ip != nil {
			return ip
		}
	}
	if ip := net.ParseIP(bind); ip != nil && !ip.IsUnspecified() {
		return ip
	}
	if udpAddr, ok := local.(*net.UDPAddr); ok && udpAddr.IP != nil && !udpAddr.IP.IsUnspecified() {
		return udpAddr.IP
	}

	return net.IPv4(127, 0, 0, 1)
}

// Address 返回 TURN 监听地址（host:port）。
func (s *Server) Address() string {
	if s == nil {
		return ""
	}

	return s.addr
}

// Close 关闭 TURN 监听与全部分配。
func (s *Server) Close() error {
	if s == nil || s.srv == nil {
		return nil
	}
	var err error
	s.closeOnce.Do(func() { err = s.srv.Close() })

	return err
}

// Credentials 生成 TURN 临时凭据（供业务层 GET /api/ice 使用）。
// secret 为空时返回空字符串（表示未启用 TURN）。
func Credentials(secret string, ttl time.Duration) (username, credential string) {
	if secret == "" {
		return "", ""
	}
	if ttl <= 0 {
		ttl = time.Hour
	}
	expiry := time.Now().Add(ttl).Unix()
	username = fmt.Sprintf("%d:%s", expiry, randomSuffix())

	mac := hmac.New(sha1.New, []byte(secret))
	_, _ = mac.Write([]byte(username))
	credential = base64.StdEncoding.EncodeToString(mac.Sum(nil))

	return username, credential
}

func randomSuffix() string {
	var b [6]byte
	if _, err := rand.Read(b[:]); err != nil {
		return "u"
	}

	return "u_" + hex.EncodeToString(b[:])
}

// hostNet 是 transport/v4.Net 的最小实现，只为 pion/turn 的 relay 分配提供
// "不依赖 anet/stdnet" 的网络层。pion/turn 只用到 ListenPacket。
type hostNet struct{}

var _ transportv4.Net = hostNet{}

func hostNetErr(op string) error { return fmt.Errorf("turn: %s: %w", op, transportv4.ErrNotSupported) }

func (hostNet) ListenPacket(network string, address string) (net.PacketConn, error) {
	return net.ListenPacket(network, address) //nolint:noctx
}

func (hostNet) ListenUDP(network string, locAddr *net.UDPAddr) (transportv4.UDPConn, error) {
	return net.ListenUDP(network, locAddr)
}

func (hostNet) ListenTCP(network string, laddr *net.TCPAddr) (transportv4.TCPListener, error) {
	l, err := net.ListenTCP(network, laddr)
	if err != nil {
		return nil, err
	}

	return hostTCPListener{l}, nil
}

type hostTCPListener struct{ *net.TCPListener }

func (l hostTCPListener) AcceptTCP() (transportv4.TCPConn, error) {
	return l.TCPListener.AcceptTCP()
}

func (hostNet) Dial(network, address string) (net.Conn, error) {
	return net.Dial(network, address) //nolint:noctx
}

func (hostNet) DialUDP(network string, laddr, raddr *net.UDPAddr) (transportv4.UDPConn, error) {
	return net.DialUDP(network, laddr, raddr)
}

func (hostNet) DialTCP(network string, laddr, raddr *net.TCPAddr) (transportv4.TCPConn, error) {
	return net.DialTCP(network, laddr, raddr)
}

func (hostNet) ResolveIPAddr(network, address string) (*net.IPAddr, error) {
	return net.ResolveIPAddr(network, address)
}

func (hostNet) ResolveUDPAddr(network, address string) (*net.UDPAddr, error) {
	return net.ResolveUDPAddr(network, address)
}

func (hostNet) ResolveTCPAddr(network, address string) (*net.TCPAddr, error) {
	return net.ResolveTCPAddr(network, address)
}

func (hostNet) Interfaces() ([]*transportv4.Interface, error) {
	return nil, hostNetErr("Interfaces")
}

func (hostNet) InterfaceByIndex(int) (*transportv4.Interface, error) {
	return nil, hostNetErr("InterfaceByIndex")
}

func (hostNet) InterfaceByName(string) (*transportv4.Interface, error) {
	return nil, hostNetErr("InterfaceByName")
}

func (hostNet) CreateDialer(d *net.Dialer) transportv4.Dialer { return hostDialer{d} }

func (hostNet) CreateListenConfig(lc *net.ListenConfig) transportv4.ListenConfig {
	return hostListenConfig{lc}
}

type hostDialer struct{ *net.Dialer }

func (d hostDialer) Dial(network, address string) (net.Conn, error) {
	return d.Dialer.Dial(network, address)
}

type hostListenConfig struct{ *net.ListenConfig }

func (c hostListenConfig) Listen(ctx context.Context, network, address string) (net.Listener, error) {
	return c.ListenConfig.Listen(ctx, network, address)
}

func (c hostListenConfig) ListenPacket(ctx context.Context, network, address string) (net.PacketConn, error) {
	return c.ListenConfig.ListenPacket(ctx, network, address)
}
