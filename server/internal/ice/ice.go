// Package ice 为媒体层提供"单 UDP 端口复用 + NAT 1:1"所需的 ICE 基础设施。
//
// 背景：pion/ice 默认的 stdnet.NewNet() 会调用 github.com/wlynxg/anet，而 anet 在
// 部分受限运行环境（Android 容器、精简 Linux）里通过 netlink 路由查询网卡列表时
// 可能失败甚至阻塞。这里提供一个只依赖 Go 标准库 net 的 transport.Net 最小实现，
// 显式注入 SettingEngine / UDPMux / TURN relay generator，避免依赖 anet。
//
// 单端口模型：整个 SFU 只有一个 UDP socket（mediaUdpPort），所有 PeerConnection
// 通过 ice.UDPMux 复用同一个端口；Host 候选地址由本包的 Net 提供。
package ice

import (
	"context"
	"errors"
	"fmt"
	"net"
	"sync"

	pice "github.com/pion/ice/v4"
	"github.com/pion/transport/v5"
	"github.com/pion/webrtc/v4"
)

// ErrNoAdvertiseAddress 表示无法确定对外广播的 ICE Host 候选地址。
var ErrNoAdvertiseAddress = errors.New("ice: no usable advertise address")

// Net 是 transport.Net 的最小实现。
//
// 它只把"对外广播的 IP 列表"包装成单个合成网卡（名字 qs0），Interfaces() 不访问
// netlink，因此在该容器/受限环境里稳定。真实收发仍然走 Go 标准库 net。
type Net struct {
	ifaces []*transport.Interface
}

// NewNet 用给定 IP 列表构造一个只包含这些地址的合成网卡。
func NewNet(ips []net.IP) *Net {
	ifc := net.Interface{Index: 1, MTU: 1500, Name: "qs0", Flags: net.FlagUp}
	ti := transport.NewInterface(ifc)
	seen := make(map[string]struct{}, len(ips))
	for _, ip := range ips {
		if ip == nil {
			continue
		}
		key := ip.String()
		if _, ok := seen[key]; ok {
			continue
		}
		seen[key] = struct{}{}
		bits := 32
		if ip.To4() == nil {
			bits = 128
		}
		ti.AddAddress(&net.IPNet{IP: ip, Mask: net.CIDRMask(bits, bits)})
	}
	if len(seen) == 0 {
		ti.AddAddress(&net.IPNet{IP: net.IPv4(127, 0, 0, 1), Mask: net.CIDRMask(8, 32)})
	}

	return &Net{ifaces: []*transport.Interface{ti}}
}

// LoopbackNet 返回只广播 127.0.0.1 的 Net，用于本机环回测试/自检。
func LoopbackNet() *Net { return NewNet([]net.IP{net.IPv4(127, 0, 0, 1)}) }

// InterfaceAddrs 返回可用于对外广播的本机 IPv4 地址（不含回环/链路本地）。
func LocalIPv4Addrs() ([]net.IP, error) {
	addrs, err := net.InterfaceAddrs()
	if err != nil {
		return nil, fmt.Errorf("ice: list interface addrs: %w", err)
	}

	out := make([]net.IP, 0, len(addrs))
	seen := make(map[string]struct{}, len(addrs))
	for _, addr := range addrs {
		var ip net.IP
		switch a := addr.(type) {
		case *net.IPNet:
			ip = a.IP
		case *net.IPAddr:
			ip = a.IP
		default:
			continue
		}
		v4 := ip.To4()
		if v4 == nil || v4.IsLoopback() || v4.IsUnspecified() || v4.IsLinkLocalUnicast() {
			continue
		}
		key := v4.String()
		if _, ok := seen[key]; ok {
			continue
		}
		seen[key] = struct{}{}
		out = append(out, v4)
	}

	return out, nil
}

// AdvertiseIPs 决定 ICE Host 候选对外使用的 IP 列表。
//
//   - publicIp 非空：只广播公网 IP（1:1 NAT 场景，配合 SetNAT1To1IPs）。
//   - bind 是具体 IP（非 0.0.0.0/::）：广播该 IP（本机环回/单网卡部署）。
//   - bind 未指定：广播本机全部可用 IPv4（服务器直接可达/LAN）。
func AdvertiseIPs(bind, publicIP string) ([]net.IP, bool, error) {
	loopback := false
	if publicIP != "" {
		ip := net.ParseIP(publicIP)
		if ip == nil || ip.To4() == nil {
			return nil, false, fmt.Errorf("ice: invalid public ip %q", publicIP)
		}
		// 同时广播公网 IP 与局域网 IP：公网给互联网房客（NAT 端口映射），
		// 局域网地址给同内网设备（避免 NAT 发夹回环不可用）。
		ips, err := LocalIPv4Addrs()
		if err != nil || len(ips) == 0 {
			ips = []net.IP{ip.To4()}
		} else {
			ips = append(ips, ip.To4())
		}
		return ips, false, nil
	}

	if bind != "" {
		ip := net.ParseIP(bind)
		if ip == nil {
			return nil, false, fmt.Errorf("ice: invalid bind address %q", bind)
		}
		if !ip.IsUnspecified() {
			return []net.IP{ip}, ip.IsLoopback(), nil
		}
	}

	ips, err := LocalIPv4Addrs()
	if err != nil {
		return nil, false, err
	}
	if len(ips) == 0 {
		return nil, false, ErrNoAdvertiseAddress
	}

	return ips, loopback, nil
}

// Stack 是 SFU 的共享 UDP 端口与 UDPMux。
type Stack struct {
	// Conn 是唯一监听的 UDP socket（mediaUdpPort）。
	Conn *net.UDPConn
	// Mux 由 Conn 构造，所有 PeerConnection 共享。
	Mux *pice.UDPMuxDefault
	// Net 是提供给 pion 的网卡视图（合成网卡）。
	Net *Net

	closeOnce sync.Once
}

// NewUDPStack 在 bind:port 上监听一个 UDP socket 并构造共享 UDPMux。
// port 传 0 时由操作系统分配（测试用），实际端口见 Stack.Port()。
func NewUDPStack(bind string, port int, publicIP string) (*Stack, error) {
	if bind == "" {
		bind = "0.0.0.0"
	}
	if port < 0 || port > 65535 {
		return nil, fmt.Errorf("ice: invalid udp port %d", port)
	}

	ips, _, err := AdvertiseIPs(bind, publicIP)
	if err != nil {
		return nil, err
	}

	laddr := &net.UDPAddr{IP: net.ParseIP(bind), Port: port}
	conn, err := net.ListenUDP("udp4", laddr)
	if err != nil {
		return nil, fmt.Errorf("ice: listen udp %s: %w", laddr, err)
	}

	udpMux := pice.NewUDPMuxDefault(pice.UDPMuxParams{
		UDPConn: NewSTUNPacketConn(conn),
		Net:     NewNet(ips),
	})

	return &Stack{Conn: conn, Mux: udpMux, Net: NewNet(ips)}, nil
}

// Port 返回实际监听的 UDP 端口。
func (s *Stack) Port() int {
	if s == nil || s.Conn == nil {
		return 0
	}
	if addr, ok := s.Conn.LocalAddr().(*net.UDPAddr); ok {
		return addr.Port
	}

	return 0
}

// LocalAddr 返回实际监听地址。
func (s *Stack) LocalAddr() *net.UDPAddr {
	if s == nil || s.Conn == nil {
		return nil
	}
	if addr, ok := s.Conn.LocalAddr().(*net.UDPAddr); ok {
		return addr
	}

	return nil
}

// Close 关闭 UDPMux（同时关闭其持有的 UDP socket）。
func (s *Stack) Close() error {
	if s == nil || s.Mux == nil {
		return nil
	}
	var err error
	s.closeOnce.Do(func() { err = s.Mux.Close() })

	return err
}

// ApplyTo 把单端口 UDPMux / NAT 1:1 / 网卡视图写入 SettingEngine。
// loopback 为 true 时允许收集/使用回环候选（本机测试）。
func (s *Stack) ApplyTo(se *webrtc.SettingEngine, publicIP string, loopback bool) {
	se.SetNet(s.Net)
	se.SetICEUDPMux(s.Mux)
	se.SetNetworkTypes([]webrtc.NetworkType{webrtc.NetworkTypeUDP4})
	se.SetICEMulticastDNSMode(pice.MulticastDNSModeDisabled)
	if loopback {
		se.SetIncludeLoopbackCandidate(true)
	}
	// 说明：不再使用 SetNAT1To1IPs（它会把所有 host 候选 IP 都替换成公网 IP，
	// 导致内网设备无法直连）。公网 IP 已作为合成网卡地址加入 Net，候选端口
	// 由 sfu 层按“对外媒体端口”改写。
}

// Compile-time assertion：Net 必须实现 transport.Net。
var _ transport.Net = (*Net)(nil)

// ---------- transport.Net 实现（只依赖标准库 net） ----------

func (n *Net) Interfaces() ([]*transport.Interface, error) { return n.ifaces, nil }

func (n *Net) InterfaceByIndex(index int) (*transport.Interface, error) {
	for _, ifc := range n.ifaces {
		if ifc.Index == index {
			return ifc, nil
		}
	}

	return nil, fmt.Errorf("%w: index=%d", transport.ErrInterfaceNotFound, index)
}

func (n *Net) InterfaceByName(name string) (*transport.Interface, error) {
	for _, ifc := range n.ifaces {
		if ifc.Name == name {
			return ifc, nil
		}
	}

	return nil, fmt.Errorf("%w: %s", transport.ErrInterfaceNotFound, name)
}

func (n *Net) ListenPacket(network string, address string) (net.PacketConn, error) {
	return net.ListenPacket(network, address) //nolint:noctx
}

func (n *Net) ListenUDP(network string, laddr *net.UDPAddr) (transport.UDPConn, error) {
	return net.ListenUDP(network, laddr)
}

func (n *Net) ListenTCP(network string, laddr *net.TCPAddr) (transport.TCPListener, error) {
	l, err := net.ListenTCP(network, laddr)
	if err != nil {
		return nil, err
	}

	return tcpListener{l}, nil
}

func (n *Net) Dial(network, address string) (net.Conn, error) {
	return net.Dial(network, address) //nolint:noctx
}

func (n *Net) DialUDP(network string, laddr, raddr *net.UDPAddr) (transport.UDPConn, error) {
	return net.DialUDP(network, laddr, raddr)
}

func (n *Net) DialTCP(network string, laddr, raddr *net.TCPAddr) (transport.TCPConn, error) {
	return net.DialTCP(network, laddr, raddr)
}

func (n *Net) ResolveIPAddr(network, address string) (*net.IPAddr, error) {
	return net.ResolveIPAddr(network, address)
}

func (n *Net) ResolveUDPAddr(network, address string) (*net.UDPAddr, error) {
	return net.ResolveUDPAddr(network, address)
}

func (n *Net) ResolveTCPAddr(network, address string) (*net.TCPAddr, error) {
	return net.ResolveTCPAddr(network, address)
}

func (n *Net) CreateDialer(d *net.Dialer) transport.Dialer { return stdDialer{d} }

func (n *Net) CreateListenConfig(lc *net.ListenConfig) transport.ListenConfig {
	return stdListenConfig{lc}
}

type tcpListener struct {
	*net.TCPListener
}

func (l tcpListener) AcceptTCP() (transport.TCPConn, error) { return l.TCPListener.AcceptTCP() }

type stdDialer struct {
	*net.Dialer
}

func (d stdDialer) Dial(network, address string) (net.Conn, error) {
	return d.Dialer.Dial(network, address)
}

type stdListenConfig struct {
	*net.ListenConfig
}

func (lc stdListenConfig) Listen(ctx context.Context, network, address string) (net.Listener, error) {
	return lc.ListenConfig.Listen(ctx, network, address)
}

func (lc stdListenConfig) ListenPacket(ctx context.Context, network, address string) (net.PacketConn, error) {
	return lc.ListenConfig.ListenPacket(ctx, network, address)
}
