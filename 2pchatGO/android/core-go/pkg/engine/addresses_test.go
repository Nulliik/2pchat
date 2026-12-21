package engine

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"io"
	"net"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"
)

const (
	testMesh  = "[200:1111:2222:3333:4444:5555:6666:7777]:41000"
	testLAN   = "10.9.8.7:41001"
	otherLAN  = "10.9.8.9:41001"
	otherMesh = "[201:1111:2222:3333:4444:5555:6666:7777]:41000"
)

func testOnion(t *testing.T, port string) string {
	t.Helper()
	key, err := RouteKey(Onion, nil)
	if err != nil {
		t.Fatal(err)
	}
	return key.Host + ":" + port
}

func (n *node) known(peer string) []string {
	statuses, _ := n.Snapshot()
	for _, s := range statuses {
		if s.Fingerprint == peer {
			return s.Endpoints
		}
	}
	return nil
}

// socksTo is a SOCKS5 proxy that sends every connection to target, standing in
// for an overlay network.
func socksTo(t *testing.T, target func() string) string {
	t.Helper()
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
				head := make([]byte, 2)
				if _, err := io.ReadFull(conn, head); err != nil {
					return
				}
				if _, err := io.CopyN(io.Discard, conn, int64(head[1])); err != nil {
					return
				}
				// No auth, or username/password if that is all the client offers.
				_, _ = conn.Write([]byte{5, 0})
				req := make([]byte, 4)
				if _, err := io.ReadFull(conn, req); err != nil {
					return
				}
				size := int64(4)
				switch req[3] {
				case 4:
					size = 16
				case 3:
					length := make([]byte, 1)
					if _, err := io.ReadFull(conn, length); err != nil {
						return
					}
					size = int64(length[0])
				}
				if _, err := io.CopyN(io.Discard, conn, size+2); err != nil {
					return
				}
				remote, err := net.Dial("tcp", target())
				if err != nil {
					return
				}
				defer func() { _ = remote.Close() }()
				_, _ = conn.Write([]byte{5, 0, 0, 1, 0, 0, 0, 0, 0, 0})
				go func() { _, _ = io.Copy(remote, conn); _ = remote.Close() }()
				_, _ = io.Copy(conn, remote)
			}()
		}
	}()
	return l.Addr().String()
}

func TestSessionExchangesAddressesOfBothSides(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir())
	onion := testOnion(t, "41002")
	if err := a.SetLocalEndpoints([]string{testLAN, testMesh, onion, "127.0.0.1:5", "169.254.1.1:5", "example.org:5", "0.0.0.0:5"}); err != nil {
		t.Fatal(err)
	}
	// Only a knows an address; b learns one from a's update.
	if err := b.SetContacts([]Contact{{Fingerprint: a.Fingerprint, Route: Direct}}); err != nil {
		t.Fatal(err)
	}
	if err := a.SetContacts([]Contact{{Fingerprint: b.Fingerprint, Route: Direct, Endpoints: []string{b.endpoint()}}}); err != nil {
		t.Fatal(err)
	}
	got := b.expect(t, "addresses", func(e Event) bool { return e.Kind == KindEndpoint && e.Peer == a.Fingerprint })
	if want := []string{testLAN, testMesh, onion}; !slices.Equal(got.Endpoints, want) {
		t.Fatalf("learned %v, want %v", got.Endpoints, want)
	}

	// A change reaches the connected peer, and a new onion replaces the old one.
	renewed := testOnion(t, "41002")
	if err := a.SetLocalEndpoints([]string{testLAN, testMesh, renewed}); err != nil {
		t.Fatal(err)
	}
	got = b.expect(t, "new address", func(e Event) bool { return e.Kind == KindEndpoint && slices.Contains(e.Endpoints, renewed) })
	if slices.Contains(got.Endpoints, onion) {
		t.Fatalf("stale onion kept: %v", got.Endpoints)
	}
}

// Before the contact is saved a session over Yggdrasil tells no direct address.
func TestOverlaySessionKeepsOtherNetworksPrivate(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir())
	bMesh, err := b.StartRoute(Mesh, "127.0.0.1:9")
	if err != nil {
		t.Fatal(err)
	}
	proxy := socksTo(t, func() string { return net.JoinHostPort("127.0.0.1", strconv.Itoa(bMesh)) })
	if _, err := a.StartRoute(Mesh, proxy); err != nil {
		t.Fatal(err)
	}
	onion := testOnion(t, "41002")
	if err := a.SetLocalEndpoints([]string{testLAN, onion, testMesh}); err != nil {
		t.Fatal(err)
	}
	if err := b.AllowPairing(a.Fingerprint); err != nil {
		t.Fatal(err)
	}
	if err := a.Connect(context.Background(), b.Fingerprint, Mesh, otherMesh); err != nil {
		t.Fatal(err)
	}
	got := b.expect(t, "mesh address", func(e Event) bool { return e.Kind == KindEndpoint && e.Peer == a.Fingerprint })
	if !slices.Equal(got.Endpoints, []string{onion, testMesh}) {
		t.Fatalf("overlay session carried %v", got.Endpoints)
	}

	// Nor does a device that hides its own address take those of others.
	b.mu.Lock()
	p := b.peers[a.Fingerprint]
	s := p.session
	b.mu.Unlock()
	b.applyUpdate(p, s, Mesh, map[string]any{"routes": []any{otherLAN}})
	if known := b.known(a.Fingerprint); !slices.Equal(known, []string{onion, testMesh}) {
		t.Fatalf("overlay session injected %v", known)
	}
	// Over Tor only onion addresses count.
	b.applyUpdate(p, s, Onion, map[string]any{"routes": []any{otherLAN, otherMesh}})
	if known := b.known(a.Fingerprint); !slices.Equal(known, []string{onion, testMesh}) {
		t.Fatalf("a session over Tor injected %v", known)
	}
	for _, c := range []struct {
		route, other Route
		want         bool
	}{{Onion, Direct, false}, {Onion, Mesh, false}, {Onion, Onion, true}, {Mesh, Direct, true}, {Mesh, Mesh, true}, {Mesh, Onion, true}, {Direct, Onion, true}} {
		if carries(c.route, c.other) != c.want {
			t.Error(c)
		}
	}
}

// A route that the user leaves out for a contact is not told to it either.
func TestLeftOutRouteIsNotTold(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir())
	if err := a.SetLocalEndpoints([]string{testLAN, testMesh, testOnion(t, "41002")}); err != nil {
		t.Fatal(err)
	}
	_ = b.SetContacts([]Contact{{Fingerprint: a.Fingerprint, Route: Direct}})
	if err := a.SetContacts([]Contact{{Fingerprint: b.Fingerprint, Route: Direct, Endpoints: []string{b.endpoint()}, Only: Direct}}); err != nil {
		t.Fatal(err)
	}
	got := b.expect(t, "addresses", func(e Event) bool { return e.Kind == KindEndpoint && e.Peer == a.Fingerprint })
	if !slices.Equal(got.Endpoints, []string{testLAN}) {
		t.Fatal(got.Endpoints)
	}
}

func TestUpdateIsBoundedAndBoundToItsSession(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir())
	befriend(t, a, b)
	waitBothOnline(t, a, b)
	a.mu.Lock()
	p := a.peers[b.Fingerprint]
	s := p.session
	a.mu.Unlock()
	first := a.known(b.Fingerprint)[0]

	var many []any
	for i := range 100 {
		many = append(many, "100.64.1."+strconv.Itoa(i+1)+":5000")
	}
	a.applyUpdate(p, s, Direct, map[string]any{"routes": many})
	known := a.known(b.Fingerprint)
	if known[0] != first || len(known) != 1+maxAdvertised {
		t.Fatalf("verified %s first expected, got %v", first, known)
	}
	for range 5 {
		a.applyUpdate(p, s, Direct, map[string]any{"routes": many[50:]})
		a.applyUpdate(p, s, Direct, map[string]any{"routes": many[70:]})
	}
	if known = a.known(b.Fingerprint); len(known) != maxEndpoints || known[0] != first {
		t.Fatalf("unbounded or displaced: %v", known)
	}

	for _, bad := range []any{nil, "x", map[string]any{}, []any{1, true, nil, "", "a:b", strings.Repeat("1", 400) + ":1",
		map[string]any{"host": "10.0.0.1", "port": 1.5}, map[string]any{"host": "127.0.0.1", "port": 5.0},
		"[fe80::1%eth0]:5", "[::1]:5", "[::ffff:127.0.0.1]:5", "224.0.0.1:5", "255.255.255.255:5"}} {
		a.applyUpdate(p, s, Direct, map[string]any{"routes": bad})
	}
	if after := a.known(b.Fingerprint); !slices.Equal(after, known) {
		t.Fatalf("invalid update changed %v to %v", known, after)
	}
	a.applyUpdate(p, s, Direct, map[string]any{"routes": []any{map[string]any{"host": "10.7.7.7", "port": 5000.0}}})
	if after := a.known(b.Fingerprint); !slices.Contains(after, "10.7.7.7:5000") {
		t.Fatalf("object form ignored: %v", after)
	}

	// A frame of an ended session changes nothing.
	dropSession(a, b.Fingerprint)
	waitBothOnline(t, a, b)
	a.applyUpdate(p, s, Direct, map[string]any{"routes": []any{otherLAN}})
	if slices.Contains(a.known(b.Fingerprint), otherLAN) {
		t.Fatal("an ended session changed addresses")
	}
}

// Adding a connected contact over another route used to store the new route
// without its address and lose the working one.
func TestSecondRouteKeepsBothAddresses(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir())
	befriend(t, a, b)
	waitBothOnline(t, a, b)
	if err := a.Connect(context.Background(), b.Fingerprint, Mesh, testMesh); !errors.Is(err, ErrRoute) {
		t.Fatalf("stopped route accepted: %v", err)
	}
	if _, err := a.StartRoute(Mesh, "127.0.0.1:9"); err != nil {
		t.Fatal(err)
	}
	if err := a.Connect(context.Background(), b.Fingerprint, Mesh, testLAN); !errors.Is(err, ErrRoute) {
		t.Fatalf("address of another class accepted: %v", err)
	}
	if err := a.Connect(context.Background(), b.Fingerprint, Mesh, testMesh); err != nil {
		t.Fatal(err)
	}
	known := a.known(b.Fingerprint)
	if !slices.Contains(known, b.endpoint()) || !slices.Contains(known, testMesh) {
		t.Fatalf("addresses %v", known)
	}
	if a.state(b.Fingerprint) != StateOnline {
		t.Fatal("the working session was lost")
	}
}

// With Direct gone, the engine reaches the contact over its other route.
func TestRedialsOverAnotherRoute(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir())
	bMesh, err := b.StartRoute(Mesh, "127.0.0.1:9")
	if err != nil {
		t.Fatal(err)
	}
	proxy := socksTo(t, func() string { return net.JoinHostPort("127.0.0.1", strconv.Itoa(bMesh)) })
	if _, err := a.StartRoute(Mesh, proxy); err != nil {
		t.Fatal(err)
	}
	if err := b.SetContacts([]Contact{{Fingerprint: a.Fingerprint, Route: Direct}}); err != nil {
		t.Fatal(err)
	}
	if err := a.SetContacts([]Contact{{Fingerprint: b.Fingerprint, Route: Direct, Endpoints: []string{b.endpoint(), testMesh}}}); err != nil {
		t.Fatal(err)
	}
	waitBothOnline(t, a, b)
	b.StopRoute(Direct)
	deadline := time.Now().Add(5 * time.Second)
	for {
		a.mu.Lock()
		p := a.peers[b.Fingerprint]
		done := p.online() && p.route == Mesh
		a.mu.Unlock()
		if done {
			return
		}
		if time.Now().After(deadline) {
			t.Fatal("no session over the second route")
		}
		time.Sleep(20 * time.Millisecond)
	}
}

func TestRouteKeyIsStableAndIndependent(t *testing.T) {
	for _, route := range []Route{Mesh, Onion} {
		fresh, err := RouteKey(route, nil)
		if err != nil {
			t.Fatal(err)
		}
		again, err := RouteKey(route, fresh.Seed)
		if err != nil || again.Key != fresh.Key || again.Host != fresh.Host || !bytes.Equal(again.Seed, fresh.Seed) {
			t.Fatalf("%s key is not stable: %v", route, err)
		}
		other, err := RouteKey(route, nil)
		if err != nil || other.Key == fresh.Key {
			t.Fatalf("%s key is not random: %v", route, err)
		}
		if _, err := RouteKey(route, []byte{1}); !errors.Is(err, ErrRoute) {
			t.Fatalf("short seed accepted: %v", err)
		}
	}
	mesh, _ := RouteKey(Mesh, nil)
	if raw, err := hex.DecodeString(mesh.Key); err != nil || len(raw) != 64 {
		t.Fatalf("mesh key %d bytes, %v", len(raw), err)
	}
	onion, _ := RouteKey(Onion, nil)
	if raw, err := base64.StdEncoding.DecodeString(onion.Key); err != nil || len(raw) != 64 || len(onion.Host) != 62 {
		t.Fatalf("onion key %d bytes, host %q, %v", len(raw), onion.Host, err)
	}
	if _, err := RouteKey(Direct, nil); !errors.Is(err, ErrRoute) {
		t.Fatalf("Direct key: %v", err)
	}
}

// A restart on an overlay sends no FIN, so one side keeps a half-open session.
// The peer's new connection must replace it even against the dial tie-break.
func TestNewInboundReplacesHalfOpenSession(t *testing.T) {
	slow := func(c *Config) {
		c.Keepalive = func(Route) (time.Duration, time.Duration) { return time.Minute, time.Hour }
		c.ReplaceAfter = 300 * time.Millisecond
	}
	for _, keeperDials := range []bool{true, false} {
		keeper := startNode(t, newSeed(t), t.TempDir(), slow)
		seed, dir := newSeed(t), t.TempDir()
		gone := startNode(t, seed, dir, slow)
		// The relay holds the keeper's side open after the peer restarted.
		relay := holdingRelay(t, func() string { return gone.endpoint() })
		toKeeper := holdingRelay(t, func() string { return keeper.endpoint() })
		keeperAddr, goneAddr := []string{}, []string{toKeeper}
		if keeperDials {
			keeperAddr, goneAddr = []string{relay}, nil
		}
		if err := keeper.SetContacts([]Contact{{Fingerprint: gone.Fingerprint, Route: Direct, Endpoints: keeperAddr}}); err != nil {
			t.Fatal(err)
		}
		if err := gone.SetContacts([]Contact{{Fingerprint: keeper.Fingerprint, Route: Direct, Endpoints: goneAddr}}); err != nil {
			t.Fatal(err)
		}
		waitBothOnline(t, keeper, gone)
		time.Sleep(400 * time.Millisecond)
		keeper.mu.Lock()
		old := keeper.peers[gone.Fingerprint].session
		keeper.mu.Unlock()
		gone.Close()
		if !old.IsOnline() {
			t.Fatal("the relay did not keep the session half-open")
		}
		back := startNode(t, seed, dir, slow)
		if err := back.SetContacts([]Contact{{Fingerprint: keeper.Fingerprint, Route: Direct, Endpoints: []string{keeper.endpoint()}}}); err != nil {
			t.Fatal(err)
		}
		deadline := time.Now().Add(5 * time.Second)
		for {
			keeper.mu.Lock()
			p := keeper.peers[back.Fingerprint]
			replaced := p.session != old && p.online()
			keeper.mu.Unlock()
			if replaced && back.state(keeper.Fingerprint) == StateOnline {
				break
			}
			if time.Now().After(deadline) {
				t.Fatalf("half-open session kept (keeper dialed: %v)", keeperDials)
			}
			time.Sleep(20 * time.Millisecond)
		}
	}
}

// holdingRelay forwards to target but never reports that the target closed.
func holdingRelay(t *testing.T, target func() string) string {
	t.Helper()
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(func() { cancel(); _ = l.Close() })
	go func() {
		for {
			conn, err := l.Accept()
			if err != nil {
				return
			}
			remote, err := net.Dial("tcp", target())
			if err != nil {
				_ = conn.Close()
				continue
			}
			context.AfterFunc(ctx, func() { _ = conn.Close(); _ = remote.Close() })
			// Neither copy closes the other side.
			go func() { _, _ = io.Copy(remote, conn) }()
			go func() { _, _ = io.Copy(conn, remote) }()
		}
	}()
	return l.Addr().String()
}

// savedMeshPair returns two saved contacts with a session over Yggdrasil, the smaller
// fingerprint first.
func savedMeshPair(t *testing.T, before func(a, b *node)) (*node, *node) {
	t.Helper()
	quick := func(c *Config) { c.ReplaceAfter = 200 * time.Millisecond }
	a := startNode(t, newSeed(t), t.TempDir(), quick)
	b := startNode(t, newSeed(t), t.TempDir(), quick)
	if a.Fingerprint > b.Fingerprint {
		a, b = b, a
	}
	port, err := b.StartRoute(Mesh, "127.0.0.1:9")
	if err != nil {
		t.Fatal(err)
	}
	proxy := socksTo(t, func() string { return net.JoinHostPort("127.0.0.1", strconv.Itoa(port)) })
	if _, err := a.StartRoute(Mesh, proxy); err != nil {
		t.Fatal(err)
	}
	before(a, b)
	_ = b.SetContacts([]Contact{{Fingerprint: a.Fingerprint, Route: Mesh}})
	_ = a.SetContacts([]Contact{{Fingerprint: b.Fingerprint, Route: Mesh, Endpoints: []string{testMesh}}})
	waitBothOnline(t, a, b)
	return a, b
}

func TestContactsExchangeEveryAddressOverYggdrasil(t *testing.T) {
	const public = "198.51.101.7:41000"
	onion := testOnion(t, "41002")
	a, b := savedMeshPair(t, func(a, b *node) {
		if err := a.SetLocalEndpoints([]string{public, testLAN, testMesh, onion}); err != nil {
			t.Fatal(err)
		}
	})
	has := func(want ...string) func() bool {
		return func() bool {
			known := b.known(a.Fingerprint)
			return !slices.ContainsFunc(want, func(w string) bool { return !slices.Contains(known, w) })
		}
	}
	until(t, 5*time.Second, "overlay addresses", has(testMesh, onion))
	if known := b.known(a.Fingerprint); slices.Contains(known, public) || slices.Contains(known, testLAN) {
		t.Fatalf("a hidden device took %v", known)
	}
	// What came before the permission is not lost.
	b.SetUpgrades(true)
	until(t, 5*time.Second, "direct addresses", has(public, testLAN, testMesh, onion))
	// The provider gave another address, and the device changed network.
	if err := a.SetLocalEndpoints([]string{"198.51.101.8:41000", otherLAN, testMesh, onion}); err != nil {
		t.Fatal(err)
	}
	until(t, 5*time.Second, "new addresses", has("198.51.101.8:41000", otherLAN))
	if known := b.known(a.Fingerprint); slices.Contains(known, public) || slices.Contains(known, testLAN) {
		t.Fatalf("old addresses stay: %v", known)
	}
}

// A contact paired over Yggdrasil and saved during the session is told then.
func TestSavingAContactTellsDirectAddresses(t *testing.T) {
	a, b := savedMeshPair(t, func(a, b *node) { b.SetUpgrades(true) })
	a.mu.Lock()
	a.peers[b.Fingerprint].contact = false
	a.peers[b.Fingerprint].personal = true
	a.mu.Unlock()
	if err := a.SetLocalEndpoints([]string{testLAN, testMesh}); err != nil {
		t.Fatal(err)
	}
	until(t, 5*time.Second, "mesh", func() bool { return slices.Contains(b.known(a.Fingerprint), testMesh) })
	if slices.Contains(b.known(a.Fingerprint), testLAN) {
		t.Fatal("told before it was saved")
	}
	if err := a.SetContacts([]Contact{{Fingerprint: b.Fingerprint, Route: Mesh}}); err != nil {
		t.Fatal(err)
	}
	until(t, 5*time.Second, "told", func() bool { return slices.Contains(b.known(a.Fingerprint), testLAN) })
}

// Often only one side can be reached: the other one has to dial, whichever
// fingerprint is smaller.
func TestEitherSideMovesToDirect(t *testing.T) {
	a, b := savedMeshPair(t, func(a, b *node) { a.SetUpgrades(true); b.SetUpgrades(true) })
	until(t, 5*time.Second, "hello", func() bool { engine, _, _, _ := b.flags(a.Fingerprint); return engine })
	time.Sleep(300 * time.Millisecond) // older than ReplaceAfter
	b.mu.Lock()
	p := b.peers[a.Fingerprint]
	if wait := time.Until(p.upgradeAt); wait < upgradeFirst {
		t.Errorf("the larger fingerprint waits %v only", wait)
	}
	p.rememberEndpoint(a.endpoint(), false)
	b.upgradeSoonLocked(p)
	if wait := time.Until(p.upgradeAt); wait > upgradeStagger+upgradeSettle+time.Second || wait < upgradeStagger-time.Second {
		t.Errorf("a new address is tried in %v", wait)
	}
	p.upgradeAt = time.Time{}
	b.mu.Unlock()
	until(t, 5*time.Second, "direct", func() bool { return a.routeTo(b.Fingerprint) == Direct && b.routeTo(a.Fingerprint) == Direct })
	time.Sleep(300 * time.Millisecond)
	if err := a.SendMessage(b.Fingerprint, Message{ID: fileMsg, Text: "hi"}); err != nil {
		t.Fatal(err)
	}
}
