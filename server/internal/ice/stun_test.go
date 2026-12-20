package ice

import (
	"encoding/binary"
	"net"
	"testing"
)

func TestBuildSTUNReply(t *testing.T) {
	req := make([]byte, 20)
	binary.BigEndian.PutUint16(req[0:2], stunTypeRequest)
	binary.BigEndian.PutUint16(req[2:4], 0)
	binary.BigEndian.PutUint32(req[4:8], stunMagicCookie)
	copy(req[8:20], []byte("abcdefghijkl"))

	addr := &net.UDPAddr{IP: net.IPv4(203, 0, 113, 7), Port: 54321}
	resp, ok := buildSTUNReply(req, addr)
	if !ok {
		t.Fatal("expected reply")
	}
	if binary.BigEndian.Uint16(resp[0:2]) != stunTypeSuccess {
		t.Fatalf("bad type: %x", resp[0:2])
	}
	// 解析 XOR-MAPPED-ADDRESS 验证端口/IP
	if binary.BigEndian.Uint16(resp[20:22]) != attrXORMappedAddr {
		t.Fatal("missing xor-mapped-address")
	}
	gotPort := binary.BigEndian.Uint16(resp[26:28]) ^ 0x2112
	if gotPort != 54321 {
		t.Fatalf("port mismatch: %d", gotPort)
	}
	gotIP := binary.BigEndian.Uint32(resp[28:32]) ^ stunMagicCookie
	if net.IPv4(byte(gotIP>>24), byte(gotIP>>16), byte(gotIP>>8), byte(gotIP)).String() != "203.0.113.7" {
		t.Fatalf("ip mismatch: %s", net.IPv4(byte(gotIP>>24), byte(gotIP>>16), byte(gotIP>>8), byte(gotIP)))
	}
}

func TestPlainSTUNDetection(t *testing.T) {
	req := make([]byte, 28)
	binary.BigEndian.PutUint16(req[0:2], stunTypeRequest)
	binary.BigEndian.PutUint16(req[2:4], 8)
	binary.BigEndian.PutUint32(req[4:8], stunMagicCookie)
	// username attr → ICE, should pass through
	binary.BigEndian.PutUint16(req[20:22], attrUsername)
	binary.BigEndian.PutUint16(req[22:24], 4)
	copy(req[24:28], "abcd")
	if _, ok := isPlainSTUNRequest(req); ok {
		t.Fatal("ICE request with USERNAME must not be answered as plain STUN")
	}
	binary.BigEndian.PutUint16(req[2:4], 0)
	if _, ok := isPlainSTUNRequest(req[:20]); !ok {
		t.Fatal("plain binding request should be recognized")
	}
}
