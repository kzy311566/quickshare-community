package ice

import (
	"encoding/binary"
	"fmt"
	"net"
)

// 本文件在媒体 UDP 端口上复用了一个最小 STUN Binding 服务器。
//
// 目的：部署环境往往只映射了一个 UDP 端口（例如外部 40001 → 内部 40000），
// 没有额外的 STUN/TURN 端口可用。浏览器/客户端需要 STUN 才能得到自己的
// 服务器反射（srflx）候选，否则 NAT 后的房客只有内网地址，服务端无法回连，
// ICE 会一直 connecting。
//
// 做法：在同一个 UDP socket 上识别“没有 USERNAME / MESSAGE-INTEGRITY 属性的
// STUN Binding Request”（即普通 STUN 客户端请求），直接回 XOR-MAPPED-ADDRESS；
// ICE 的连通性检查带 USERNAME 属性，会原样交给 pion UDPMux 处理。

const (
	stunHeaderLen     = 20
	stunMagicCookie   = 0x2112A442
	stunTypeRequest   = 0x0001
	stunTypeSuccess   = 0x0101
	attrXORMappedAddr = 0x0020
	attrUsername      = 0x0006
	attrIntegrity     = 0x0008
)

// stunPacketConn 包装底层 UDP 连接，在读取路径上拦截普通 STUN 请求并直接应答。
type stunPacketConn struct {
	net.PacketConn
}

// NewSTUNPacketConn 返回带 STUN 应答能力的 PacketConn。
func NewSTUNPacketConn(conn net.PacketConn) net.PacketConn {
	if conn == nil {
		return nil
	}
	return &stunPacketConn{PacketConn: conn}
}

func (c *stunPacketConn) ReadFrom(p []byte) (int, net.Addr, error) {
	for {
		n, addr, err := c.PacketConn.ReadFrom(p)
		if err != nil {
			return n, addr, err
		}
		if reply, ok := buildSTUNReply(p[:n], addr); ok {
			if _, werr := c.PacketConn.WriteTo(reply, addr); werr != nil {
				// 应答失败不致命：继续读下一包。
				_ = werr
			}
			continue
		}
		return n, addr, nil
	}
}

// isPlainSTUNRequest 判断是否为无需 ICE 认证的 STUN Binding Request。
func isPlainSTUNRequest(b []byte) (txID [12]byte, ok bool) {
	if len(b) < stunHeaderLen {
		return txID, false
	}
	if binary.BigEndian.Uint16(b[0:2]) != stunTypeRequest {
		return txID, false
	}
	if binary.BigEndian.Uint32(b[4:8]) != stunMagicCookie {
		return txID, false
	}
	copy(txID[:], b[8:20])

	length := int(binary.BigEndian.Uint16(b[2:4]))
	if stunHeaderLen+length > len(b) {
		return txID, false
	}
	// 带 USERNAME/MESSAGE-INTEGRITY 的是 ICE 检查，交给 pion。
	for off := stunHeaderLen; off+4 <= stunHeaderLen+length; {
		attrType := binary.BigEndian.Uint16(b[off : off+2])
		attrLen := int(binary.BigEndian.Uint16(b[off+2 : off+4]))
		if attrType == attrUsername || attrType == attrIntegrity {
			return txID, false
		}
		off += 4 + ((attrLen + 3) &^ 3)
	}
	return txID, true
}

// buildSTUNReply 构造带 XOR-MAPPED-ADDRESS 的 Binding Success Response。
func buildSTUNReply(req []byte, addr net.Addr) ([]byte, bool) {
	txID, ok := isPlainSTUNRequest(req)
	if !ok {
		return nil, false
	}
	udp, ok := addr.(*net.UDPAddr)
	if !ok || udp == nil {
		return nil, false
	}
	ip4 := udp.IP.To4()
	if ip4 == nil {
		return nil, false
	}

	resp := make([]byte, stunHeaderLen+12)
	binary.BigEndian.PutUint16(resp[0:2], stunTypeSuccess)
	binary.BigEndian.PutUint16(resp[2:4], 12) // attribute length
	binary.BigEndian.PutUint32(resp[4:8], stunMagicCookie)
	copy(resp[8:20], txID[:])

	binary.BigEndian.PutUint16(resp[20:22], attrXORMappedAddr)
	binary.BigEndian.PutUint16(resp[22:24], 8)
	// reserved(1) + family(1) + x-port(2) + x-address(4)
	resp[24] = 0
	resp[25] = 0x01
	xport := uint16(udp.Port) ^ 0x2112
	binary.BigEndian.PutUint16(resp[26:28], xport)
	ipVal := binary.BigEndian.Uint32(ip4)
	binary.BigEndian.PutUint32(resp[28:32], ipVal^stunMagicCookie)
	return resp, true
}

// STUNURL 返回对客户端可见的 STUN 地址（与媒体端口复用）。
func STUNURL(host string, port int) string {
	return fmt.Sprintf("stun:%s", net.JoinHostPort(host, fmt.Sprintf("%d", port)))
}
