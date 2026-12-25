package discovery

import (
	"context"
	"encoding/binary"
	"errors"
	"io"
	"math"
	"net"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"
	"time"
)

func TestCompactPeerValueRejectsLengthBeyondPayload(t *testing.T) {
	for _, length := range []int{8, math.MaxInt} {
		if _, ok := compactPeerValue([]byte("d5:peers"+strconv.Itoa(length)+":short"), "peers"); ok {
			t.Fatalf("accepted compact peers length %d without its payload", length)
		}
	}
}

func TestParseCompactIPv4Peers(t *testing.T) {
	// 2 peers: 192.168.1.50:50001 (0xC0A80132, 0xC351), 10.0.0.1:8080 (0x0A000001, 0x1F90)
	raw := []byte{
		192, 168, 1, 50, 0xC3, 0x51,
		10, 0, 0, 1, 0x1F, 0x90,
	}

	peers := ParseCompactIPv4Peers(raw)
	if len(peers) != 2 {
		t.Fatalf("Expected 2 peers, got %d", len(peers))
	}

	if peers[0].IP.String() != "192.168.1.50" || peers[0].Port != 50001 {
		t.Fatalf("Peer 0 mismatch: %v", peers[0])
	}
	if peers[1].IP.String() != "10.0.0.1" || peers[1].Port != 8080 {
		t.Fatalf("Peer 1 mismatch: %v", peers[1])
	}
}

func TestParseCompactIPv6Peers(t *testing.T) {
	ip := net.ParseIP("203:fe89:96f6:fcfb:27d6:f6ac:4204:88e8").To16()
	raw := append(append([]byte(nil), ip...), 0xC3, 0x51)
	peers := ParseCompactIPv6Peers(raw)
	if len(peers) != 1 || peers[0].Raw != "[203:fe89:96f6:fcfb:27d6:f6ac:4204:88e8]:50001" {
		t.Fatalf("unexpected compact IPv6 result: %+v", peers)
	}
}

func TestParseUDPAnnounceResponse(t *testing.T) {
	// Construct simulated BEP 15 UDP Announce Response
	buf := make([]byte, 20+6)
	binary.BigEndian.PutUint32(buf[0:4], uint32(ActionAnnounce))
	binary.BigEndian.PutUint32(buf[4:8], 12345)      // txID
	binary.BigEndian.PutUint32(buf[8:12], 1800)      // interval
	binary.BigEndian.PutUint32(buf[12:16], 1)        // leechers
	binary.BigEndian.PutUint32(buf[16:20], 5)        // seeders
	copy(buf[20:], []byte{127, 0, 0, 1, 0x1F, 0x90}) // 127.0.0.1:8080

	res, err := ParseUDPAnnounceResponse(buf, 12345)
	if err != nil {
		t.Fatalf("ParseUDPAnnounceResponse failed: %v", err)
	}

	if res.Interval != 1800 || res.Seeders != 5 || len(res.Peers) != 1 {
		t.Fatalf("Result fields mismatch: %+v", res)
	}
	if res.Peers[0].Raw != "127.0.0.1:8080" {
		t.Fatalf("Peer address mismatch: %s", res.Peers[0].Raw)
	}
}

func TestParseYggdrasilUDPAnnounceResponseUsesIPv6Peers(t *testing.T) {
	ip := net.ParseIP("203:fe89:96f6:fcfb:27d6:f6ac:4204:88e8").To16()
	buf := make([]byte, 20+18)
	binary.BigEndian.PutUint32(buf[0:4], uint32(ActionAnnounce))
	binary.BigEndian.PutUint32(buf[4:8], 12345)
	binary.BigEndian.PutUint32(buf[8:12], 1800)
	copy(buf[20:36], ip)
	binary.BigEndian.PutUint16(buf[36:38], 50001)

	res, err := parseUDPAnnounceResponse(buf, 12345, true)
	if err != nil {
		t.Fatalf("parse failed: %v", err)
	}
	if len(res.Peers) != 1 || res.Peers[0].Raw != "[203:fe89:96f6:fcfb:27d6:f6ac:4204:88e8]:50001" {
		t.Fatalf("Yggdrasil UDP peer was not decoded as IPv6: %+v", res.Peers)
	}
}

func TestUDPTrackerTorDisabled(t *testing.T) {
	client := NewUDPTrackerClient(true, 2*time.Second) // Tor enabled
	var infoHash, peerID [20]byte
	_, err := client.Announce(context.Background(), "udp://tracker.opentrackr.org:1337/announce", infoHash, peerID, 50001)
	if err != ErrUDPDisabledUnderTor {
		t.Fatalf("Expected ErrUDPDisabledUnderTor, got: %v", err)
	}
}

func TestHTTPTrackerResponseSizeLimit(t *testing.T) {
	t.Run("exact limit accepted", func(t *testing.T) {
		prefix := "d8:intervali900e"
		body := prefix + strings.Repeat("x", maxHTTPTrackerResponseSize-len(prefix))
		server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Content-Length", strconv.Itoa(len(body)))
			_, _ = io.WriteString(w, body)
		}))
		defer server.Close()

		client := NewHTTPTrackerClient(nil, false, time.Second)
		if _, err := client.Announce(context.Background(), server.URL, [20]byte{}, [20]byte{}, 50001); err != nil {
			t.Fatalf("response at size limit rejected: %v", err)
		}
	})

	t.Run("over limit rejected", func(t *testing.T) {
		prefix := "d8:intervali900e"
		body := prefix + strings.Repeat("x", maxHTTPTrackerResponseSize+1-len(prefix))
		server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Content-Length", strconv.Itoa(len(body)))
			_, _ = io.WriteString(w, body)
		}))
		defer server.Close()

		client := NewHTTPTrackerClient(nil, false, time.Second)
		if _, err := client.Announce(context.Background(), server.URL, [20]byte{}, [20]byte{}, 50001); err == nil || !strings.Contains(err.Error(), "exceeds maximum size") {
			t.Fatalf("oversized response error = %v, want size-limit error", err)
		}
	})
}

func TestParseHTTPAnnounceResponse(t *testing.T) {
	// Simulated Bencoded response: d8:intervali900e5:peers6:\x7f\x00\x00\x01\x1f\x90e
	bencoded := []byte("d8:intervali900e5:peers6:\x7f\x00\x00\x01\x1f\x90e")
	res, err := ParseHTTPAnnounceResponse(bencoded)
	if err != nil {
		t.Fatalf("ParseHTTPAnnounceResponse failed: %v", err)
	}

	if res.Interval != 900 {
		t.Fatalf("Expected interval 900, got %d", res.Interval)
	}
	if len(res.Peers) != 1 || res.Peers[0].Raw != "127.0.0.1:8080" {
		t.Fatalf("Expected peer 127.0.0.1:8080, got: %+v", res.Peers)
	}
}

func TestYggdrasilTrackerLegacyPeersKeyUsesIPv6Entries(t *testing.T) {
	ip := net.ParseIP("200:fccd:3456:d054:92a0:ad85:de55:c871").To16()
	payload := append([]byte("d8:intervali900e5:peers18:"), ip...)
	payload = append(payload, 0xC3, 0x51, 'e')

	res, err := parseHTTPAnnounceResponse(payload, true)
	if err != nil {
		t.Fatalf("parse failed: %v", err)
	}
	if len(res.Peers) != 1 || res.Peers[0].Raw != "[200:fccd:3456:d054:92a0:ad85:de55:c871]:50001" {
		t.Fatalf("Yggdrasil peer was not decoded as IPv6: %+v", res.Peers)
	}
}

func TestYggdrasilTrackerHostClassification(t *testing.T) {
	if !isYggdrasilTrackerHost("200:1e2f:e608:eb3a:2bf:1e62:87ba:e2f7") {
		t.Fatal("expected 200::/7 address to be classified as Yggdrasil")
	}
	if isYggdrasilTrackerHost("tracker.example.com") || isYggdrasilTrackerHost("2001:db8::1") {
		t.Fatal("clearnet host was classified as Yggdrasil")
	}
}

func TestPeerEndpointString(t *testing.T) {
	p := PeerEndpoint{
		IP:   net.ParseIP("192.168.0.10"),
		Port: 50001,
	}
	if p.String() != "192.168.0.10:50001" {
		t.Fatalf("String mismatch: %s", p.String())
	}
}

func TestParseUDPAnnounceResponseErrorAction(t *testing.T) {
	// Action = 3 (Error), txID = 9999, message = "Connection limit exceeded"
	errMsg := "Connection limit exceeded"
	buf := make([]byte, 8+len(errMsg))
	binary.BigEndian.PutUint32(buf[0:4], uint32(ActionError))
	binary.BigEndian.PutUint32(buf[4:8], 9999)
	copy(buf[8:], []byte(errMsg))

	_, err := ParseUDPAnnounceResponse(buf, 9999)
	if err == nil {
		t.Fatalf("Expected error when Action == ActionError")
	}
	if !strings.Contains(err.Error(), errMsg) {
		t.Fatalf("Unexpected error message: %v", err)
	}
}

func TestParseUDPAnnounceResponseTruncated(t *testing.T) {
	// Truncated buffer (< 20 bytes)
	buf := make([]byte, 12)
	binary.BigEndian.PutUint32(buf[0:4], uint32(ActionAnnounce))
	binary.BigEndian.PutUint32(buf[4:8], 12345)

	_, err := ParseUDPAnnounceResponse(buf, 12345)
	if err == nil {
		t.Fatalf("Expected error for truncated response")
	}
}

func TestParseUDPAnnounceTxIDMismatch(t *testing.T) {
	buf := make([]byte, 20)
	binary.BigEndian.PutUint32(buf[0:4], uint32(ActionAnnounce))
	binary.BigEndian.PutUint32(buf[4:8], 11111) // mismatch

	_, err := ParseUDPAnnounceResponse(buf, 22222)
	if err != ErrTransactionMismatch {
		t.Fatalf("Expected ErrTransactionMismatch, got: %v", err)
	}
}

func TestParseHTTPAnnounceResponseFailureReason(t *testing.T) {
	failurePayload := []byte("d14:failure reason25:Torrent disabled on servere")
	_, err := ParseHTTPAnnounceResponse(failurePayload)
	if err == nil {
		t.Fatalf("Expected error on failure reason HTTP response")
	}
}

func TestParseHTTPAnnounceResponseEmpty(t *testing.T) {
	_, err := ParseHTTPAnnounceResponse([]byte{})
	if err == nil {
		t.Fatalf("Expected error on empty HTTP response")
	}
}

func TestUDPTrackerClientAllowsYggdrasilUnderTor(t *testing.T) {
	client := NewUDPTrackerClient(true, 50*time.Millisecond)
	ctx := context.Background()

	// Clearnet UDP tracker must be denied under Tor
	_, err := client.Announce(ctx, "udp://tracker.example.com:6969/announce", [20]byte{}, [20]byte{}, 50001)
	if !errors.Is(err, ErrUDPDisabledUnderTor) {
		t.Fatalf("Expected ErrUDPDisabledUnderTor for clearnet tracker, got: %v", err)
	}

	// Yggdrasil UDP tracker must not return ErrUDPDisabledUnderTor
	_, err = client.Announce(ctx, "udp://[202:68d0:f0d5:b88d:1d1a:555e:2f6b:3148]:6969/announce", [20]byte{}, [20]byte{}, 50001)
	if errors.Is(err, ErrUDPDisabledUnderTor) {
		t.Fatalf("Yggdrasil UDP tracker was blocked with ErrUDPDisabledUnderTor under Tor")
	}
}

func TestDefaultUDPTrackerTimeoutAcceptsSlowConnect(t *testing.T) {
	server, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	defer server.Close()

	serverErr := make(chan error, 1)
	go func() {
		buf := make([]byte, 2048)
		_ = server.SetReadDeadline(time.Now().Add(10 * time.Second))
		n, clientAddr, readErr := server.ReadFromUDP(buf)
		if readErr != nil {
			serverErr <- readErr
			return
		}
		if n != 16 || binary.BigEndian.Uint32(buf[8:12]) != uint32(ActionConnect) {
			serverErr <- errors.New("invalid connect request")
			return
		}
		time.Sleep(3500 * time.Millisecond)
		connectResponse := make([]byte, 16)
		binary.BigEndian.PutUint32(connectResponse[0:4], uint32(ActionConnect))
		copy(connectResponse[4:8], buf[12:16])
		binary.BigEndian.PutUint64(connectResponse[8:16], 1)
		if _, writeErr := server.WriteToUDP(connectResponse, clientAddr); writeErr != nil {
			serverErr <- writeErr
			return
		}

		n, clientAddr, readErr = server.ReadFromUDP(buf)
		if readErr != nil {
			serverErr <- readErr
			return
		}
		if n != 98 || binary.BigEndian.Uint32(buf[8:12]) != uint32(ActionAnnounce) {
			serverErr <- errors.New("invalid announce request")
			return
		}
		announceResponse := make([]byte, 20)
		binary.BigEndian.PutUint32(announceResponse[0:4], uint32(ActionAnnounce))
		copy(announceResponse[4:8], buf[12:16])
		if _, writeErr := server.WriteToUDP(announceResponse, clientAddr); writeErr != nil {
			serverErr <- writeErr
			return
		}
		serverErr <- nil
	}()

	client := NewUDPTrackerClient(false, 0)
	_, err = client.Announce(context.Background(), "udp://"+server.LocalAddr().String()+"/announce", [20]byte{}, [20]byte{}, 50001)
	if err != nil {
		t.Fatalf("default timeout rejected a 3.5-second tracker response: %v", err)
	}
	if err := <-serverErr; err != nil {
		t.Fatal(err)
	}
}
