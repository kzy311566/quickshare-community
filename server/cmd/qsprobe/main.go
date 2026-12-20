package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"strings"
	"time"

	"github.com/gorilla/websocket"
	"github.com/pion/webrtc/v4"

	qsice "quickshare/server/internal/ice"
)

var base = envOr("QS_BASE", "http://share.example.com:18081")
var wsBase = envOr("QS_WS", "ws://share.example.com:18081/ws")

func envOr(k, def string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return def
}

type session struct {
	Token  string `json:"token"`
	UserID string `json:"userId"`
}
type room struct {
	RoomID string `json:"roomId"`
	Code   string `json:"code"`
}

func postJSON(path, token string, body any, out any) error {
	b, _ := json.Marshal(body)
	req, _ := http.NewRequest("POST", base+path, bytes.NewReader(b))
	req.Header.Set("Content-Type", "application/json")
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	data, _ := io.ReadAll(resp.Body)
	if resp.StatusCode >= 300 {
		return fmt.Errorf("%s %s", resp.Status, string(data))
	}
	return json.Unmarshal(data, out)
}

func main() {
	var s session
	if err := postJSON("/api/session", "", map[string]string{"device": "windows"}, &s); err != nil {
		fmt.Println("session err:", err)
		os.Exit(1)
	}
	var r room
	if err := postJSON("/api/rooms", s.Token, map[string]any{"maxOriginalLayer": "q"}, &r); err != nil {
		fmt.Println("room err:", err)
		os.Exit(1)
	}
	fmt.Printf("session ok user=%s room=%s code=%s\n", s.UserID, r.RoomID, r.Code)

	type iceResp struct {
		ICEServers []webrtc.ICEServer `json:"iceServers"`
	}
	var ice iceResp
	func() {
		req, _ := http.NewRequest("GET", base+"/api/ice", nil)
		req.Header.Set("Authorization", "Bearer "+s.Token)
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			return
		}
		defer resp.Body.Close()
		_ = json.NewDecoder(resp.Body).Decode(&ice)
	}()
	fmt.Println("ice servers:", ice.ICEServers)

	conn, _, err := websocket.DefaultDialer.Dial(wsBase+"?token="+s.Token, nil)
	if err != nil {
		fmt.Println("ws err:", err)
		os.Exit(1)
	}
	defer conn.Close()
	writeCh := make(chan []byte, 200)
	go func() {
		for b := range writeCh {
			if err := conn.WriteMessage(websocket.TextMessage, b); err != nil {
				return
			}
		}
	}()
	send := func(t string, d any) error {
		b, err := json.Marshal(map[string]any{"t": t, "d": d})
		if err != nil {
			return err
		}
		writeCh <- b
		return nil
	}
	if err := send("join", map[string]string{"roomId": r.RoomID}); err != nil {
		fmt.Println("join err:", err)
		os.Exit(1)
	}

	ips, err := qsice.LocalIPv4Addrs()
	if err != nil || len(ips) == 0 {
		fmt.Println("no local ips:", err)
		os.Exit(1)
	}
	fmt.Println("advertise ips:", ips)

	se := webrtc.SettingEngine{}
	se.SetNet(qsice.NewNet(ips))
	api := webrtc.NewAPI(webrtc.WithSettingEngine(se))
	pc, err := api.NewPeerConnection(webrtc.Configuration{ICEServers: ice.ICEServers})
	if err != nil {
		fmt.Println("pc err:", err)
		os.Exit(1)
	}
	defer pc.Close()

	video, _ := webrtc.NewTrackLocalStaticRTP(webrtc.RTPCodecCapability{MimeType: webrtc.MimeTypeVP8, ClockRate: 90000}, "video", s.UserID)
	if _, err := pc.AddTrack(video); err != nil {
		fmt.Println("addtrack err:", err)
		os.Exit(1)
	}

	pc.OnICECandidate(func(c *webrtc.ICECandidate) {
		if c == nil {
			fmt.Println("client candidate gathering done")
			return
		}
		ci := c.ToJSON()
		fmt.Println("client ice:", ci.Candidate)
		mid := "0"
		if ci.SDPMid != nil && *ci.SDPMid != "" {
			mid = *ci.SDPMid
		}
		idx := uint16(0)
		if ci.SDPMLineIndex != nil {
			idx = *ci.SDPMLineIndex
		}
		_ = send("rtc.signal", map[string]any{"peer": "pub", "kind": "ice", "candidate": ci.Candidate, "sdpMid": mid, "sdpMLineIndex": idx})
	})
	states := make(chan string, 8)
	pc.OnConnectionStateChange(func(st webrtc.PeerConnectionState) {
		fmt.Println("pub state:", st)
		states <- st.String()
	})

	// 收消息
	go func() {
		for {
			var msg struct {
				T string          `json:"t"`
				D json.RawMessage `json:"d"`
			}
			if err := conn.ReadJSON(&msg); err != nil {
				fmt.Println("ws read end:", err)
				return
			}
			switch msg.T {
			case "rtc.signal":
				var sig struct {
					Peer          string  `json:"peer"`
					Kind          string  `json:"kind"`
					SDP           string  `json:"sdp"`
					Type          string  `json:"type"`
					Candidate     string  `json:"candidate"`
					SDPMid        string  `json:"sdpMid"`
					SDPMLineIndex *uint16 `json:"sdpMLineIndex"`
				}
				if err := json.Unmarshal(msg.D, &sig); err != nil {
					continue
				}
				if sig.Peer != "pub" {
					continue
				}
				switch sig.Kind {
				case "answer":
					for _, line := range strings.Split(sig.SDP, "\r\n") {
						if strings.HasPrefix(line, "a=candidate") {
							fmt.Println("server candidate:", line)
						}
					}
					if err := pc.SetRemoteDescription(webrtc.SessionDescription{Type: webrtc.SDPTypeAnswer, SDP: sig.SDP}); err != nil {
						fmt.Println("set remote err:", err)
					}
				case "ice":
					fmt.Println("server ice:", sig.Candidate)
					init := webrtc.ICECandidateInit{Candidate: sig.Candidate, SDPMid: &sig.SDPMid, SDPMLineIndex: sig.SDPMLineIndex}
					if err := pc.AddICECandidate(init); err != nil {
						fmt.Println("add ice err:", err)
					}
				}
			case "room.snapshot":
				fmt.Println("snapshot ok")
			case "error":
				fmt.Println("server error:", string(msg.D))
			}
		}
	}()

	offer, err := pc.CreateOffer(nil)
	if err != nil {
		fmt.Println("offer err:", err)
		os.Exit(1)
	}
	if err := pc.SetLocalDescription(offer); err != nil {
		fmt.Println("sld err:", err)
		os.Exit(1)
	}
	if err := send("rtc.signal", map[string]any{"peer": "pub", "kind": "offer", "sdp": offer.SDP, "type": "offer"}); err != nil {
		fmt.Println("send offer err:", err)
		os.Exit(1)
	}

	deadline := time.After(30 * time.Second)
	for {
		select {
		case st := <-states:
			if st == "connected" {
				fmt.Println("PUB ICE CONNECTED ✅")
				fmt.Println("ICE PATH OK; media push skipped")

				return
			}
			if st == "failed" {
				fmt.Println("PUB ICE FAILED ❌")
				return
			}
		case <-deadline:
			fmt.Println("TIMEOUT waiting ICE")
			return
		}
	}
}
