package engine

import (
	"errors"
	"net"
	"strconv"
	"sync/atomic"
	"testing"
	"time"

	"twopchat/core/pkg/crypto"
	"twopchat/core/pkg/session"
)

func (n *node) routeTo(peer string) Route {
	n.mu.Lock()
	defer n.mu.Unlock()
	if p := n.peers[peer]; p != nil && p.online() {
		return p.route
	}
	return ""
}

// meshPair lets a reach b through Mesh, and directly through the link.
func meshPair(t *testing.T) (a, b *node, direct *link) {
	t.Helper()
	a = startNode(t, newSeed(t), t.TempDir())
	b = startNode(t, newSeed(t), t.TempDir())
	mesh, err := b.StartRoute(Mesh, "127.0.0.1:9")
	if err != nil {
		t.Fatal(err)
	}
	proxy := socksTo(t, func() string { return net.JoinHostPort("127.0.0.1", strconv.Itoa(mesh)) })
	if _, err := a.StartRoute(Mesh, proxy); err != nil {
		t.Fatal(err)
	}
	return a, b, newLink(t, b.endpoint(), 1<<20)
}

func (n *node) know(t *testing.T, peer string, only Route, endpoints ...string) {
	t.Helper()
	if err := n.SetContacts([]Contact{{Fingerprint: peer, Route: Direct, Endpoints: endpoints, Only: only}}); err != nil {
		t.Fatal(err)
	}
}

func TestContactOfOneRouteNeverUsesAnother(t *testing.T) {
	a, b, direct := meshPair(t)
	// The other side has no such choice and keeps dialing directly.
	b.know(t, a.Fingerprint, "", a.endpoint())
	a.know(t, b.Fingerprint, Mesh, direct.address, testMesh)
	waitBothOnline(t, a, b)
	for range 20 {
		if a.routeTo(b.Fingerprint) != Mesh || b.routeTo(a.Fingerprint) != Mesh || direct.conns.Load() != 0 {
			t.Fatalf("%q, %d direct dials", a.routeTo(b.Fingerprint), direct.conns.Load())
		}
		time.Sleep(20 * time.Millisecond)
	}
}

func TestNothingReplacesAMissingRoute(t *testing.T) {
	a, b, direct := meshPair(t)
	a.StopRoute(Mesh)
	b.know(t, a.Fingerprint, "", a.endpoint())
	a.know(t, b.Fingerprint, Mesh, direct.address, testMesh)
	if err := a.Connect(t.Context(), b.Fingerprint, Direct, direct.address); !errors.Is(err, ErrRoute) {
		t.Fatal(err)
	}
	if err := a.AllowPairing(b.Fingerprint); err != nil {
		t.Fatal(err)
	}
	for range 40 {
		if a.online(b.Fingerprint) || direct.conns.Load() != 0 {
			t.Fatal("reached directly")
		}
		time.Sleep(20 * time.Millisecond)
	}
	// Allowed again, it is reached at once.
	a.know(t, b.Fingerprint, "", direct.address)
	until(t, 5*time.Second, "direct", func() bool { return a.routeTo(b.Fingerprint) == Direct })
}

func TestSessionOfAnotherRouteEnds(t *testing.T) {
	a, b, direct := meshPair(t)
	b.know(t, a.Fingerprint, "")
	a.know(t, b.Fingerprint, "", direct.address, testMesh)
	waitBothOnline(t, a, b)
	if a.routeTo(b.Fingerprint) != Direct {
		t.Fatal("not direct")
	}
	dials := direct.conns.Load()
	a.know(t, b.Fingerprint, Mesh, direct.address, testMesh)
	until(t, 8*time.Second, "mesh", func() bool { return a.routeTo(b.Fingerprint) == Mesh })
	if direct.conns.Load() != dials {
		t.Fatal("dialed directly")
	}
	if err := a.Connect(t.Context(), b.Fingerprint, Direct, direct.address); !errors.Is(err, ErrRoute) {
		t.Fatal(err)
	}
	// An upgrade is a direct dial too.
	a.SetUpgrades(true)
	a.mu.Lock()
	p := a.peers[b.Fingerprint]
	p.engine, p.upgradeAt = true, time.Time{}
	a.mu.Unlock()
	time.Sleep(300 * time.Millisecond)
	if direct.conns.Load() != dials {
		t.Fatal("upgraded")
	}
}

// countingConn counts what the other side sent.
type countingConn struct {
	net.Conn
	read *atomic.Int64
}

func (c countingConn) Read(p []byte) (int, error) {
	n, err := c.Conn.Read(p)
	c.read.Add(int64(n))
	return n, err
}

// Whoever dials an address must not learn that this contact is there.
func TestRefusedRouteSaysNothing(t *testing.T) {
	a, b, _ := meshPair(t)
	a.know(t, b.Fingerprint, Onion)
	conn, err := net.Dial("tcp", a.endpoint())
	if err != nil {
		t.Fatal(err)
	}
	var read atomic.Int64
	priv, pub, err := crypto.GenerateX25519Keypair()
	if err != nil {
		t.Fatal(err)
	}
	s, err := session.NewSession(countingConn{conn, &read}, true, b.identity, priv, pub, a.Fingerprint, 3*time.Second)
	if err == nil {
		_ = s.Close()
		t.Fatal("accepted")
	}
	if read.Load() != 0 {
		t.Fatalf("answered %d bytes", read.Load())
	}
}

// A connection that was made before the choice must not become a handshake.
func TestChoiceComesBeforeTheHandshake(t *testing.T) {
	a, b, _ := meshPair(t)
	a.know(t, b.Fingerprint, Onion)
	mine, theirs := net.Pipe()
	defer func() { _ = theirs.Close() }()
	if err := a.handshake(t.Context(), mine, b.Fingerprint, Direct, b.endpoint(), "", dialExplicit); !errors.Is(err, ErrRoute) {
		t.Fatal(err)
	}
	_ = theirs.SetReadDeadline(time.Now().Add(time.Second))
	if n, err := theirs.Read(make([]byte, 1)); n != 0 || err == nil {
		t.Fatal("written")
	}
}

func TestOnlyAllowedRoutesRun(t *testing.T) {
	a, b, direct := meshPair(t)
	b.know(t, a.Fingerprint, "", a.endpoint())
	a.know(t, b.Fingerprint, "", direct.address)
	waitBothOnline(t, a, b)
	for _, bad := range [][]Route{nil, {"other"}} {
		if err := a.SetRoutes(bad); !errors.Is(err, ErrRoute) {
			t.Fatal(err)
		}
	}
	a.SetPortMapping(true)
	if err := a.SetRoutes([]Route{Onion}); err != nil {
		t.Fatal(err)
	}
	until(t, 5*time.Second, "offline", func() bool { return !a.online(b.Fingerprint) })
	dials := direct.conns.Load()
	if state, _ := a.PortMapping(); state != MappingOff {
		t.Fatal(state)
	}
	a.SetPortMapping(true)
	if state, _ := a.PortMapping(); state != MappingOff {
		t.Fatal(state)
	}
	for _, route := range []Route{Direct, Mesh} {
		if _, err := a.StartRoute(route, ""); !errors.Is(err, ErrRoute) {
			t.Fatalf("%s: %v", route, err)
		}
		if err := a.Connect(t.Context(), b.Fingerprint, route, direct.address); !errors.Is(err, ErrRoute) {
			t.Fatalf("%s: %v", route, err)
		}
	}
	if _, err := a.FindDHT("", "name", "code", "", 1); !errors.Is(err, ErrRoute) {
		t.Fatal(err)
	}
	if c, err := net.DialTimeout("tcp", a.endpoint(), time.Second); err == nil {
		_ = c.Close()
		t.Fatal("still listens")
	}
	if _, err := a.StartRoute(Onion, ""); err != nil {
		t.Fatal(err)
	}
	time.Sleep(300 * time.Millisecond)
	if direct.conns.Load() != dials || a.online(b.Fingerprint) {
		t.Fatal("reached directly")
	}
	if err := a.SetRoutes([]Route{}); err != nil {
		t.Fatal(err)
	}
	for _, route := range []Route{Direct, Mesh, Onion} {
		if _, err := a.StartRoute(route, ""); !errors.Is(err, ErrRoute) {
			t.Fatalf("%s started offline: %v", route, err)
		}
	}
	if err := a.SetRoutes([]Route{Direct, Mesh, Onion}); err != nil {
		t.Fatal(err)
	}
	if port, err := a.StartRoute(Direct, ""); err != nil || port != a.port {
		t.Fatal(port, err)
	}
	until(t, 5*time.Second, "online", func() bool { return a.online(b.Fingerprint) })
}

func TestYggdrasilOnlyMakesNoDirectConnections(t *testing.T) {
	a, b, direct := meshPair(t)
	b.know(t, a.Fingerprint, "", a.endpoint())
	a.know(t, b.Fingerprint, "", direct.address, testMesh)
	waitBothOnline(t, a, b)
	if a.routeTo(b.Fingerprint) != Direct {
		t.Fatal("not direct")
	}
	a.SetUpgrades(true)
	if err := a.SetRoutes([]Route{Mesh}); err != nil {
		t.Fatal(err)
	}
	dials := direct.conns.Load()
	until(t, 8*time.Second, "mesh", func() bool { return a.routeTo(b.Fingerprint) == Mesh })
	a.mu.Lock()
	p := a.peers[b.Fingerprint]
	p.engine, p.upgradeAt = true, time.Time{}
	a.mu.Unlock()
	time.Sleep(300 * time.Millisecond)
	if a.routeTo(b.Fingerprint) != Mesh || direct.conns.Load() != dials {
		t.Fatalf("%q, %d direct dials", a.routeTo(b.Fingerprint), direct.conns.Load()-dials)
	}
	if c, err := net.DialTimeout("tcp", a.endpoint(), time.Second); err == nil {
		_ = c.Close()
		t.Fatal("still listens")
	}
	if _, err := a.StartRoute(Direct, ""); !errors.Is(err, ErrRoute) {
		t.Fatal(err)
	}
	// A contact that may only be reached directly stays offline.
	a.know(t, b.Fingerprint, Direct, direct.address, testMesh)
	until(t, 5*time.Second, "offline", func() bool { return !a.online(b.Fingerprint) })
	time.Sleep(300 * time.Millisecond)
	if a.online(b.Fingerprint) || direct.conns.Load() != dials {
		t.Fatal("reached")
	}
}

// Connections that wait for their handshake when the choice is made.
func TestChoiceDuringDials(t *testing.T) {
	for range 5 {
		a, b, direct := meshPair(t)
		b.know(t, a.Fingerprint, "", a.endpoint())
		a.know(t, b.Fingerprint, "", direct.address, testMesh)
		time.Sleep(30 * time.Millisecond)
		a.know(t, b.Fingerprint, Onion, direct.address, testMesh)
		until(t, 5*time.Second, "offline", func() bool { return !a.online(b.Fingerprint) })
		for range 30 {
			if a.online(b.Fingerprint) {
				t.Fatal("online")
			}
			time.Sleep(10 * time.Millisecond)
		}
		a.Close()
		b.Close()
	}
}

func TestRemovedContactForgetsItsRoute(t *testing.T) {
	a, b, _ := meshPair(t)
	a.know(t, b.Fingerprint, Onion)
	if err := a.SetContacts(nil); err != nil {
		t.Fatal(err)
	}
	if err := a.Connect(t.Context(), b.Fingerprint, Direct, "127.0.0.1:1"); errors.Is(err, ErrRoute) {
		t.Fatal(err)
	}
	if err := a.SetContacts([]Contact{{Fingerprint: b.Fingerprint, Route: Direct, Only: "other"}}); !errors.Is(err, ErrPeer) {
		t.Fatal(err)
	}
}
