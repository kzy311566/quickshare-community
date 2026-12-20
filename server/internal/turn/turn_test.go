package turn

import (
	"crypto/hmac"
	"crypto/sha1" //nolint:gosec,gci
	"encoding/base64"
	"net"
	"strconv"
	"strings"
	"testing"
	"time"

	pturn "github.com/pion/turn/v4"
)

func TestCredentials(t *testing.T) {
	const secret = "test-secret"
	username, credential := Credentials(secret, time.Hour)
	fields := strings.Split(username, ":")
	if len(fields) != 2 {
		t.Fatalf("username format = %q", username)
	}
	expiry, err := strconv.ParseInt(fields[0], 10, 64)
	if err != nil {
		t.Fatalf("parse expiry: %v", err)
	}
	delta := time.Until(time.Unix(expiry, 0))
	if delta < 50*time.Minute || delta > 70*time.Minute {
		t.Fatalf("credential ttl = %v", delta)
	}

	mac := hmac.New(sha1.New, []byte(secret))
	_, _ = mac.Write([]byte(username))
	want := base64.StdEncoding.EncodeToString(mac.Sum(nil))
	if credential != want {
		t.Fatalf("credential = %q, want %q", credential, want)
	}

	if u, c := Credentials("", time.Hour); u != "" || c != "" {
		t.Fatalf("empty secret should disable turn: %q %q", u, c)
	}
}

// TestTURNServerAllocation 用真实 pion/turn 客户端完成一次 Allocate，验证
// 内嵌 TURN 的监听、HMAC 认证与 relay 端口范围。
func TestTURNServerAllocation(t *testing.T) {
	const secret = "turn-test-secret"
	port := freePort(t)

	srv, err := Start(Config{
		BindAddress: "127.0.0.1",
		PublicIP:    "127.0.0.1",
		Port:        port,
		Secret:      secret,
	})
	if err != nil {
		t.Fatalf("Start: %v", err)
	}
	defer func() { _ = srv.Close() }()
	if srv.Address() == "" {
		t.Fatal("empty turn address")
	}

	username, credential := Credentials(secret, time.Minute)
	conn, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen client udp: %v", err)
	}
	defer func() { _ = conn.Close() }()

	client, err := pturn.NewClient(&pturn.ClientConfig{
		STUNServerAddr: net.JoinHostPort("127.0.0.1", strconv.Itoa(port)),
		TURNServerAddr: net.JoinHostPort("127.0.0.1", strconv.Itoa(port)),
		Username:       username,
		Password:       credential,
		Conn:           conn,
		Net:            hostNet{},
		RTO:            500 * time.Millisecond,
	})
	if err != nil {
		t.Fatalf("NewClient: %v", err)
	}
	defer client.Close()
	if err := client.Listen(); err != nil {
		t.Fatalf("Listen: %v", err)
	}
	relay, err := client.Allocate()
	if err != nil {
		t.Fatalf("Allocate: %v", err)
	}
	relayAddr, ok := relay.LocalAddr().(*net.UDPAddr)
	if !ok {
		t.Fatalf("relay addr = %T", relay.LocalAddr())
	}
	if relayAddr.Port <= port || relayAddr.Port > port+relayPortRange {
		t.Fatalf("relay port %d outside range (%d, %d]", relayAddr.Port, port, port+relayPortRange)
	}

	// 错误凭据必须被拒绝。
	badConn, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen bad client udp: %v", err)
	}
	defer func() { _ = badConn.Close() }()
	bad, err := pturn.NewClient(&pturn.ClientConfig{
		STUNServerAddr: net.JoinHostPort("127.0.0.1", strconv.Itoa(port)),
		TURNServerAddr: net.JoinHostPort("127.0.0.1", strconv.Itoa(port)),
		Username:       username,
		Password:       "wrong-credential",
		Conn:           badConn,
		Net:            hostNet{},
		RTO:            300 * time.Millisecond,
	})
	if err != nil {
		t.Fatalf("NewClient(bad): %v", err)
	}
	defer bad.Close()
	if err := bad.Listen(); err != nil {
		t.Fatalf("Listen(bad): %v", err)
	}
	if _, err := bad.Allocate(); err == nil {
		t.Fatal("Allocate with wrong credential should fail")
	}
}

// TestStartDisabled 空 secret 时 TURN 不启动。
func TestStartDisabled(t *testing.T) {
	srv, err := Start(Config{BindAddress: "127.0.0.1", Port: 3478, Secret: ""})
	if err != nil {
		t.Fatalf("Start: %v", err)
	}
	if srv != nil {
		t.Fatal("turn should be disabled without secret")
	}
}

func freePort(t *testing.T) int {
	t.Helper()
	for i := 0; i < 20; i++ {
		udpConn, err := net.ListenPacket("udp4", "127.0.0.1:0")
		if err != nil {
			continue
		}
		port := udpConn.LocalAddr().(*net.UDPAddr).Port
		_ = udpConn.Close()
		tcpListener, err := net.Listen("tcp4", net.JoinHostPort("127.0.0.1", strconv.Itoa(port)))
		if err != nil {
			continue
		}
		_ = tcpListener.Close()

		return port
	}
	t.Fatal("no free port")

	return 0
}
