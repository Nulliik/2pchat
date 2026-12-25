package main

import (
	"crypto/rand"
	"encoding/binary"
	"io"
	"net"
	"net/netip"
	"net/url"
	"sync"
	"testing"
	"time"

	"github.com/yggdrasil-network/yggdrasil-go/src/config"
	"github.com/yggdrasil-network/yggdrasil-go/src/core"
	"github.com/yggdrasil-network/yggdrasil-go/src/ipv6rwc"
	"golang.zx2c4.com/wireguard/tun/netstack"
)

type meshEnd struct {
	stack   *netstack.Net
	address netip.Addr
	link    string
}

// newMeshEnd is a node as run makes it.
func newMeshEnd(t *testing.T, peer string, port uint16) *meshEnd {
	t.Helper()
	node, err := core.New(config.GenerateConfig().Certificate, nil)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(node.Stop)
	l, err := node.Listen(&url.URL{Scheme: "tcp", Host: "127.0.0.1:0"}, "")
	if err != nil {
		t.Fatal(err)
	}
	if peer != "" {
		u, _ := parsePeer("tcp://" + peer)
		if err := node.AddPeer(u, ""); err != nil {
			t.Fatal(err)
		}
	}
	address, _ := netip.AddrFromSlice(node.Address())
	packets := ipv6rwc.NewReadWriteCloser(node)
	packets.SetMTU(packetMTU)
	device, stack, err := netstack.CreateNetTUN([]netip.Addr{address}, nil, packetMTU)
	if err != nil {
		t.Fatal(err)
	}
	go func() { _ = readPackets(packets, device, port) }()
	go func() { _ = writePackets(packets, device) }()
	return &meshEnd{stack, address, l.Addr().String()}
}

func dialMesh(t *testing.T, from, to *meshEnd, port uint16) net.Conn {
	t.Helper()
	for deadline := time.Now().Add(20 * time.Second); ; time.Sleep(50 * time.Millisecond) {
		c, err := from.stack.DialTCPAddrPort(netip.AddrPortFrom(to.address, port))
		if err == nil {
			return c
		}
		if time.Now().After(deadline) {
			t.Fatal(err)
		}
	}
}

// Every contact has a connection and some send at once in both directions, while
// strangers knock where the stack answers on the spot. The node once stopped for
// good here: its reader waited for its writer, and the writer for the reader.
func TestManyConnectionsUnderLoad(t *testing.T) {
	const port = 41000
	a := newMeshEnd(t, "", port)
	b := newMeshEnd(t, a.link, port)
	listener, err := b.stack.ListenTCPAddrPort(netip.AddrPortFrom(b.address, port))
	if err != nil {
		t.Fatal(err)
	}
	accepted := make(chan struct{}, maxConnections)
	go func() {
		for range maxConnections {
			c, err := listener.Accept()
			if err != nil {
				return
			}
			accepted <- struct{}{}
			go func() { _, _ = io.Copy(c, c); _ = c.Close() }()
		}
		// Nobody listens any more: further ones are refused by the stack.
		_ = listener.Close()
		close(accepted)
	}()
	conns := make([]net.Conn, maxConnections)
	for i := range conns {
		conns[i] = dialMesh(t, a, b, port)
	}
	for range accepted {
	}
	stop := make(chan struct{})
	defer close(stop)
	for range 2 {
		go func() {
			for {
				select {
				case <-stop:
					return
				default:
					if c, err := a.stack.DialTCPAddrPort(netip.AddrPortFrom(b.address, port)); err == nil {
						_ = c.Close()
					}
				}
			}
		}()
	}
	const size, active = 256 << 10, 16
	var wg sync.WaitGroup
	start := time.Now()
	for i, c := range conns[:active] {
		data := make([]byte, size)
		_, _ = rand.Read(data)
		binary.BigEndian.PutUint32(data, uint32(i))
		wg.Go(func() { _, _ = c.Write(data) })
		wg.Go(func() {
			got := make([]byte, size)
			_ = c.SetReadDeadline(start.Add(60 * time.Second))
			if n, err := io.ReadFull(c, got); err != nil || string(got) != string(data) {
				t.Errorf("connection %d: %d bytes, %v", i, n, err)
			}
		})
	}
	wg.Wait()
	t.Logf("%d connections, %d MiB in %v", len(conns), active*size>>20, time.Since(start))
}

func TestOnlyTheListenerIsReached(t *testing.T) {
	packet := func(protocol byte, port uint16, flags byte) []byte {
		p := make([]byte, 60)
		p[0], p[6], p[53] = 0x60, protocol, flags
		binary.BigEndian.PutUint16(p[42:], port)
		return p
	}
	for _, c := range []struct {
		packet []byte
		want   bool
	}{
		{packet(6, 41000, 2), true},
		{packet(6, 22, 2), false},
		{packet(6, 22, 2|8), false},
		{packet(6, 22, 2|16), true}, // an answer
		{packet(6, 22, 16), true},
		{packet(17, 22, 0), true},
		{packet(58, 0, 0), true},
		{packet(6, 41000, 2)[:59], false},
		{packet(17, 22, 0)[:39], false},
		{nil, false},
		{append([]byte{0x45}, make([]byte, 59)...), false},
	} {
		if got := wanted(c.packet, 41000); got != c.want {
			t.Errorf("%v: %v", c.packet, got)
		}
	}
}
