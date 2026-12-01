package main

import (
	"io"
	"net"
	"net/url"
	"testing"
	"time"

	"github.com/yggdrasil-network/yggdrasil-go/src/config"
	"github.com/yggdrasil-network/yggdrasil-go/src/core"
)

func TestPeersAreReachedThroughTheProxy(t *testing.T) {
	for raw, want := range map[string]string{
		"tcp://1.2.3.4:5":                   "socks://proxy:1080/1.2.3.4:5?",
		"tls://[2001:db8::1]:5":             "sockstls://proxy:1080/[2001:db8::1]:5?",
		"tls://node.example:5":              "sockstls://proxy:1080/node.example:5?sni=node.example",
		"tls://node.example:5?key=" + key64: "sockstls://proxy:1080/node.example:5?key=" + key64 + "&sni=node.example",
	} {
		peer, err := parsePeer(raw)
		if err != nil {
			t.Fatal(raw, err)
		}
		if got, err := throughProxy(peer, "proxy:1080"); err != nil || got.Scheme+"://"+got.Host+got.Path+"?"+got.RawQuery != want {
			t.Errorf("%s: %v %v", raw, got, err)
		}
		for _, bad := range []string{"proxy", ":1", "proxy:0", "proxy:99999"} {
			if _, err := throughProxy(peer, bad); err == nil {
				t.Errorf("%q was accepted", bad)
			}
		}
	}
}

const key64 = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

// The name of the peer does not exist: only the proxy knows where it leads.
func TestNodeConnectsThroughTheProxy(t *testing.T) {
	for _, scheme := range []string{"tcp", "tls"} {
		t.Run(scheme, func(t *testing.T) {
			node := func() *core.Core {
				n, err := core.New(config.GenerateConfig().Certificate, nil)
				if err != nil {
					t.Fatal(err)
				}
				t.Cleanup(n.Stop)
				return n
			}
			a, b := node(), node()
			l, err := b.Listen(&url.URL{Scheme: scheme, Host: "127.0.0.1:0"}, "")
			if err != nil {
				t.Fatal(err)
			}
			asked := make(chan string, 8)
			peer, _ := parsePeer(scheme + "://node.invalid:5")
			through, err := throughProxy(peer, socksProxy(t, l.Addr().String(), asked))
			if err != nil {
				t.Fatal(err)
			}
			if err := a.AddPeer(through, ""); err != nil {
				t.Fatal(err)
			}
			for deadline := time.Now().Add(10 * time.Second); ; time.Sleep(20 * time.Millisecond) {
				if peers := a.GetPeers(); len(peers) == 1 && peers[0].Up {
					break
				}
				if time.Now().After(deadline) {
					t.Fatal("not connected")
				}
			}
			if name := <-asked; name != "node.invalid" {
				t.Fatal(name)
			}
		})
	}
}

func socksProxy(t *testing.T, target string, asked chan<- string) string {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = l.Close() })
	go func() {
		for {
			conn, err := l.Accept()
			if err != nil {
				return
			}
			go func() {
				defer func() { _ = conn.Close() }()
				head := make([]byte, 3)
				request := make([]byte, 5)
				if _, err := io.ReadFull(conn, head); err != nil {
					return
				}
				_, _ = conn.Write([]byte{5, 0})
				if _, err := io.ReadFull(conn, request); err != nil || request[3] != 3 {
					return
				}
				name := make([]byte, int(request[4])+2)
				if _, err := io.ReadFull(conn, name); err != nil {
					return
				}
				asked <- string(name[:len(name)-2])
				remote, err := net.Dial("tcp", target)
				if err != nil {
					return
				}
				defer func() { _ = remote.Close() }()
				_, _ = conn.Write([]byte{5, 0, 0, 1, 0, 0, 0, 0, 0, 0})
				go func() { _, _ = io.Copy(remote, conn) }()
				_, _ = io.Copy(conn, remote)
			}()
		}
	}()
	return l.Addr().String()
}
