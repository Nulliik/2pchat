package preview

import (
	"errors"
	"fmt"
	"io"
	"net"
	"strings"
	"testing"
	"time"
)

func TestPairedPreviewExchangesText(t *testing.T) {
	first, second := pairedPreview(t, Direct)
	if err := first.Dial(fmt.Sprintf("127.0.0.1:%d", second.Port), ""); err != nil {
		t.Fatal(err)
	}
	assertExchange(t, first, second)
}

func pairedPreview(t *testing.T, route Route) (*Node, *Node) {
	t.Helper()
	first, err := Open(route)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(first.Close)
	second, err := Open(route)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(second.Close)
	if err := first.Pin(second.Fingerprint); err != nil {
		t.Fatal(err)
	}
	if err := second.Pin(first.Fingerprint); err != nil {
		t.Fatal(err)
	}
	return first, second
}

func assertExchange(t *testing.T, first, second *Node) {
	t.Helper()
	// Dial returns when the initiator finished the handshake; the responder
	// registers its session a moment later.
	waitOnline(t, first)
	waitOnline(t, second)
	if err := first.Send("from first"); err != nil {
		t.Fatal(err)
	}
	if err := second.Send("from second"); err != nil {
		t.Fatal(err)
	}
	assertMessage(t, second, "from first")
	assertMessage(t, first, "from second")
}

func waitOnline(t *testing.T, n *Node) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for {
		n.mu.Lock()
		online := n.active != nil && n.active.IsOnline()
		n.mu.Unlock()
		if online {
			return
		}
		if time.Now().After(deadline) {
			t.Fatal("session did not come online")
		}
		time.Sleep(10 * time.Millisecond)
	}
}

// This tests the onion-to-SOCKS boundary independently of public Tor bootstrap.
// The fixture forwards only to the second test node's private local socket.
func TestPreviewOnionDialsThroughSOCKS(t *testing.T) {
	first, second := pairedPreview(t, Onion)
	proxy, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = proxy.Close() })
	host := strings.Repeat("a", 56) + ".onion"
	seen := make(chan string, 1)
	go func() {
		conn, err := proxy.Accept()
		if err != nil {
			return
		}
		defer conn.Close()
		_ = conn.SetDeadline(time.Now().Add(10 * time.Second))
		var greeting [3]byte
		if _, err := io.ReadFull(conn, greeting[:]); err != nil || greeting != [3]byte{5, 1, 0} {
			return
		}
		if _, err := conn.Write([]byte{5, 0}); err != nil {
			return
		}
		var header [5]byte
		if _, err := io.ReadFull(conn, header[:]); err != nil || header[3] != 3 {
			return
		}
		endpoint := make([]byte, int(header[4])+2)
		if _, err := io.ReadFull(conn, endpoint); err != nil {
			return
		}
		seen <- string(endpoint[:len(endpoint)-2])
		destination, err := net.DialTimeout("tcp", fmt.Sprintf("127.0.0.1:%d", second.Port), time.Second)
		if err != nil {
			return
		}
		defer destination.Close()
		if _, err := conn.Write([]byte{5, 0, 0, 1, 127, 0, 0, 1, 0, 0}); err != nil {
			return
		}
		go io.Copy(destination, conn)
		_, _ = io.Copy(conn, destination)
	}()
	if err := first.Dial(host+":50001", proxy.Addr().String()); err != nil {
		t.Fatal(err)
	}
	if actual := <-seen; actual != host {
		t.Fatalf("SOCKS target %q, want %q", actual, host)
	}
	assertExchange(t, first, second)
}

func assertMessage(t *testing.T, receiver *Node, want string) {
	t.Helper()
	deadline := time.After(3 * time.Second)
	ticker := time.NewTicker(10 * time.Millisecond)
	defer ticker.Stop()
	for {
		select {
		case <-deadline:
			t.Fatalf("missing %q", want)
		case <-ticker.C:
			messages := receiver.Poll().Messages
			if len(messages) == 0 {
				continue
			}
			if len(messages) != 1 || messages[0] != want {
				t.Fatalf("unexpected messages: %q", messages)
			}
			return
		}
	}
}

func TestPreviewRouteDoesNotFallBack(t *testing.T) {
	for _, input := range []struct {
		route           Route
		endpoint, proxy string
	}{
		{Onion, "10.0.2.2:2222", "127.0.0.1:9050"},
		{Mesh, "10.0.2.2:2222", "127.0.0.1:9050"},
		{Mesh, "[200::123]:2222", ""},
		{Direct, "example.org:2222", ""},
		{Direct, "[200::123]:2222", ""},
	} {
		if _, _, err := routeDialer(input.route, input.endpoint, input.proxy); !errors.Is(err, ErrRoute) {
			t.Errorf("%s accepted %s with proxy %s: %v", input.route, input.endpoint, input.proxy, err)
		}
	}
}
