package engine

import (
	"bytes"
	"crypto/rand"

	"io"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"twopchat/core/pkg/crypto"
	"twopchat/core/pkg/session"
	"twopchat/core/pkg/transport"
)

// link forwards to target, at most rate bytes a second if not zero.
type link struct {
	address string
	conns   atomic.Int32
	up      atomic.Int64 // from the side that dials
	mu      sync.Mutex
	first   []byte // what the first connection sent
}

func newLink(t *testing.T, target string, rate int) *link {
	t.Helper()
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = l.Close() })
	k := &link{address: l.Addr().String()}
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			r, err := net.Dial("tcp", target)
			if err != nil {
				_ = c.Close()
				continue
			}
			number := k.conns.Add(1)
			pump := func(dst, src net.Conn, up bool) {
				defer func() { _, _ = dst.Close(), src.Close() }()
				buf := make([]byte, 4096)
				for {
					n, err := src.Read(buf)
					if up {
						k.up.Add(int64(n))
						k.mu.Lock()
						if number == 1 {
							k.first = append(k.first, buf[:n]...)
						}
						k.mu.Unlock()
					}
					if rate > 0 {
						time.Sleep(time.Duration(n) * time.Second / time.Duration(rate))
					}
					if _, werr := dst.Write(buf[:n]); err != nil || werr != nil {
						return
					}
				}
			}
			go pump(r, c, true)
			go pump(c, r, false)
		}
	}()
	return k
}

func pictured(size int) Profile {
	picture := make([]byte, size)
	_, _ = rand.Read(picture)
	copy(picture, []byte{0xff, 0xd8, 0xff})
	return Profile{Name: "A", Avatar: picture}
}

func pairOver(t *testing.T, a, b *node, address string) {
	t.Helper()
	if err := b.SetContacts([]Contact{{Fingerprint: a.Fingerprint, Route: Direct}}); err != nil {
		t.Fatal(err)
	}
	if err := a.SetContacts([]Contact{{Fingerprint: b.Fingerprint, Route: Direct, Endpoints: []string{address}}}); err != nil {
		t.Fatal(err)
	}
	waitBothOnline(t, a, b)
}

func until(t *testing.T, limit time.Duration, what string, done func() bool) time.Duration {
	t.Helper()
	start := time.Now()
	for !done() {
		if time.Since(start) > limit {
			t.Fatalf("%s: not within %v", what, limit)
		}
		time.Sleep(10 * time.Millisecond)
	}
	return time.Since(start)
}

func (n *node) sessionWith(peer string) *session.Session {
	n.mu.Lock()
	defer n.mu.Unlock()
	if p := n.peers[peer]; p != nil {
		return p.session
	}
	return nil
}

func TestProfileIsSentOnce(t *testing.T) {
	seed, dir := newSeed(t), t.TempDir()
	a := startNode(t, seed, dir)
	b := startNode(t, newSeed(t), t.TempDir())
	if err := a.SetProfile(pictured(100 << 10)); err != nil {
		t.Fatal(err)
	}
	k := newLink(t, b.endpoint(), 0)
	pairOver(t, a, b, k.address)
	b.expect(t, "profile", kind(KindProfile))
	settled := func() bool {
		a.mu.Lock()
		defer a.mu.Unlock()
		return a.shared[a.profileMark(b.Fingerprint)] == a.profileDigest()
	}
	until(t, 5*time.Second, "acknowledged", settled)
	cost := func(again func()) int64 {
		before := k.up.Load()
		again()
		time.Sleep(500 * time.Millisecond)
		return k.up.Load() - before
	}
	if bytes := cost(func() {
		old := a.sessionWith(b.Fingerprint)
		_ = old.Close()
		until(t, 5*time.Second, "reconnect", func() bool { s := a.sessionWith(b.Fingerprint); return s != nil && s != old && s.IsOnline() })
	}); bytes > 20<<10 {
		t.Fatalf("a reconnect cost %d bytes", bytes)
	}
	// Nor after a restart, unless the peer says that it lost it.
	profile := a.profile
	a.Close()
	a = startNode(t, seed, dir)
	if bytes := cost(func() {
		if err := a.SetContacts([]Contact{{Fingerprint: b.Fingerprint, Route: Direct, Endpoints: []string{k.address}}}); err != nil {
			t.Fatal(err)
		}
		waitBothOnline(t, a, b)
		if err := a.SetProfile(profile); err != nil {
			t.Fatal(err)
		}
	}); bytes > 20<<10 {
		t.Fatalf("a restart cost %d bytes", bytes)
	}
	if bytes := cost(func() {
		if err := b.RequestProfile(a.Fingerprint); err != nil {
			t.Fatal(err)
		}
	}); bytes < 100<<10 {
		t.Fatalf("the request was answered with %d bytes", bytes)
	}
	// The file tells nobody who the contacts are.
	for _, name := range []string{b.Fingerprint, profile.Name + `"`} {
		if data := readState(t, dir, profilesFile); bytes.Contains(data, []byte(name)) {
			t.Fatalf("%q is in the clear", name)
		}
	}
}

// With the settings of the application, over a link where the picture takes
// longer than an acknowledgement used to be awaited.
func TestSlowLinkCarriesEachFrameOnce(t *testing.T) {
	real := func(c *Config) { c.Keepalive = nil }
	a := startNode(t, newSeed(t), t.TempDir(), real)
	b := startNode(t, newSeed(t), t.TempDir(), real)
	if err := a.SetProfile(pictured(80 << 10)); err != nil {
		t.Fatal(err)
	}
	k := newLink(t, b.endpoint(), 12<<10)
	pairOver(t, a, b, k.address)
	until(t, 5*time.Second, "picture on its way", func() bool { return k.up.Load() > 16<<10 })
	if err := a.SendMessage(b.Fingerprint, Message{ID: fileMsg, Text: "hi"}); err != nil {
		t.Fatal(err)
	}
	b.mu.Lock()
	got := len(b.peers[a.Fingerprint].profile.Avatar)
	b.mu.Unlock()
	if sessions, up := k.conns.Load(), k.up.Load(); sessions != 1 || up > 130<<10 || got != 80<<10 {
		t.Fatalf("%d sessions, %d bytes, picture of %d", sessions, up, got)
	}
}

func TestRecordedConnectionIsNotTaken(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir(), func(c *Config) { c.ReplaceAfter = 100 * time.Millisecond })
	k := newLink(t, b.endpoint(), 0)
	pairOver(t, a, b, k.address)
	if err := a.SendMessage(b.Fingerprint, Message{ID: fileMsg, Text: "hi"}); err != nil {
		t.Fatal(err)
	}
	time.Sleep(300 * time.Millisecond)
	k.mu.Lock()
	recorded := bytes.Clone(k.first)
	k.mu.Unlock()
	play := func(target *node, data []byte) (answered bool) {
		c, err := net.Dial("tcp", target.endpoint())
		if err != nil {
			t.Fatal(err)
		}
		defer func() { _ = c.Close() }()
		_, _ = c.Write(data)
		_ = c.SetDeadline(time.Now().Add(700 * time.Millisecond))
		_, err = transport.ReadFrame(c, transport.MaxHandshakeSize)
		time.Sleep(200 * time.Millisecond)
		return err == nil
	}
	live := b.sessionWith(a.Fingerprint)
	size := 4 + int(recorded[2])<<8 + int(recorded[3])
	for _, data := range [][]byte{recorded[:size], recorded} {
		if play(b, data) {
			t.Fatal("a recording was answered")
		}
		if s := b.sessionWith(a.Fingerprint); s != live || !s.IsOnline() {
			t.Fatal("a recording replaced the session")
		}
	}
	// After a restart the handshake is unknown, but nothing of it decrypts.
	seed, dir := b.seed, b.dir
	b.Close()
	a.Close()
	b = startNode(t, seed, dir)
	if err := b.SetContacts([]Contact{{Fingerprint: a.Fingerprint, Route: Direct}}); err != nil {
		t.Fatal(err)
	}
	play(b, recorded)
	if s := b.sessionWith(a.Fingerprint); s != nil {
		t.Fatal("a recording counts as the contact")
	}
}

// Whoever answers with a recorded reply is not the contact either.
func TestRecordedReplyIsNotTaken(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir())
	var mu sync.Mutex
	var reply []byte
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = l.Close() })
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			go func() {
				mu.Lock()
				known := reply
				mu.Unlock()
				if known != nil {
					_, _ = c.Write(known)
					_, _ = io.Copy(io.Discard, c)
					return
				}
				r, err := net.Dial("tcp", b.endpoint())
				if err != nil {
					return
				}
				go func() { _, _ = io.Copy(r, c) }()
				frame, err := transport.ReadFrame(r, transport.MaxHandshakeSize)
				if err != nil {
					return
				}
				var out bytes.Buffer
				_ = transport.WriteFrame(&out, frame)
				mu.Lock()
				reply = out.Bytes()
				mu.Unlock()
				_, _ = c.Write(out.Bytes())
				_, _ = io.Copy(c, r)
			}()
		}
	}()
	pairOver(t, a, b, l.Addr().String())
	b.Close()
	until(t, 5*time.Second, "offline", func() bool { return !a.online(b.Fingerprint) })
	time.Sleep(time.Second)
	if a.online(b.Fingerprint) {
		t.Fatal("a recorded reply counts as the contact")
	}
}

func TestPrekeyChangesBeforeItsMemoryIsFull(t *testing.T) {
	e := startNode(t, newSeed(t), t.TempDir()).Engine
	first := e.prekey
	for i := range maxSeenHandshakes {
		key := make([]byte, crypto.KeySize)
		copy(key, strconv.Itoa(i))
		if err := e.takeHandshake(key, 0); err != nil {
			t.Fatal(i, err)
		}
		if i < 10 && e.takeHandshake(key, 0) == nil {
			t.Fatal("taken twice")
		}
	}
	if e.prekey == first || e.prekeyGeneration != 1 || len(e.handshakes) != 0 {
		t.Fatal("the prekey stays")
	}
	if e.takeHandshake(make([]byte, crypto.KeySize), 0) == nil {
		t.Fatal("a handshake with the old prekey is taken")
	}
}

func TestRemovedContactStaysAway(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir())
	gate, reached := make(chan struct{}), make(chan struct{})
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = l.Close() })
	go func() {
		c, err := l.Accept()
		if err != nil {
			return
		}
		close(reached)
		<-gate
		r, err := net.Dial("tcp", b.endpoint())
		if err != nil {
			return
		}
		go func() { _, _ = io.Copy(r, c) }()
		_, _ = io.Copy(c, r)
	}()
	if err := b.SetContacts([]Contact{{Fingerprint: a.Fingerprint, Route: Direct}}); err != nil {
		t.Fatal(err)
	}
	if err := a.SetContacts([]Contact{{Fingerprint: b.Fingerprint, Route: Direct, Endpoints: []string{l.Addr().String()}}}); err != nil {
		t.Fatal(err)
	}
	<-reached
	if err := a.SetContacts(nil); err != nil {
		t.Fatal(err)
	}
	close(gate)
	time.Sleep(time.Second)
	if a.online(b.Fingerprint) {
		t.Fatal("a removed contact is connected")
	}
}

func TestStrangersDoNotKeepContactsOut(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir())
	for range 3 * maxPendingInbound {
		c, err := net.Dial("tcp", b.endpoint())
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = c.Close() })
	}
	pairOver(t, a, b, b.endpoint())
	until(t, 2*time.Second, "bounded", func() bool {
		b.mu.Lock()
		defer b.mu.Unlock()
		return len(b.waiting) <= maxPendingInbound
	})
}

func TestOneHostHoldsFewPlaces(t *testing.T) {
	e := startNode(t, newSeed(t), t.TempDir()).Engine
	for i := range 40 {
		host := "10.0.0.1"
		if i%4 == 3 {
			host = "10.0.1." + strconv.Itoa(i)
		}
		if e.admit(fakeConn{Conn: &net.TCPConn{}, local: "10.0.0.9", remote: host}) == nil {
			t.Fatal(i)
		}
		defer e.wg.Done()
	}
	count := 0
	for _, in := range e.waiting {
		if in.host == "10.0.0.1" {
			count++
		}
	}
	if count != maxPendingPerHost || len(e.waiting) != maxPendingPerHost+10 {
		t.Fatalf("%d places of %d", count, len(e.waiting))
	}
	e.mu.Lock()
	e.waiting = nil
	e.mu.Unlock()
}

// Addresses that answer nothing delay neither others nor the user.
func TestSilentAddressesDelayNobody(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir())
	silent := func() string {
		l, err := net.Listen("tcp", "127.0.0.1:0")
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = l.Close() })
		return l.Addr().String()
	}
	if err := b.SetContacts([]Contact{{Fingerprint: a.Fingerprint, Route: Direct}}); err != nil {
		t.Fatal(err)
	}
	if err := a.SetContacts([]Contact{{Fingerprint: b.Fingerprint, Route: Direct,
		Endpoints: []string{silent(), b.endpoint()}}}); err != nil {
		t.Fatal(err)
	}
	// One that connects and then says nothing costs one handshake.
	until(t, outboundDirect+4*time.Second, "online", func() bool { return a.online(b.Fingerprint) })

	// While Tor is being dialed the user may connect directly at once.
	c := startNode(t, newSeed(t), t.TempDir())
	if err := c.SetContacts([]Contact{{Fingerprint: a.Fingerprint, Route: Direct}}); err != nil {
		t.Fatal(err)
	}
	if _, err := a.StartRoute(Onion, silent()); err != nil {
		t.Fatal(err)
	}
	if err := a.SetContacts([]Contact{{Fingerprint: c.Fingerprint, Route: Onion, Endpoints: []string{testOnion(t, "41000")}}}); err != nil {
		t.Fatal(err)
	}
	until(t, 5*time.Second, "dialing", func() bool {
		a.mu.Lock()
		defer a.mu.Unlock()
		return a.peers[c.Fingerprint].dialing()
	})
	start := time.Now()
	if err := a.Connect(t.Context(), c.Fingerprint, Direct, c.endpoint()); err != nil || time.Since(start) > 3*time.Second {
		t.Fatal(err, time.Since(start))
	}
}

func TestSessionMovesFromYggdrasilToDirect(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir(), func(c *Config) { c.ReplaceAfter = 200 * time.Millisecond })
	b := startNode(t, newSeed(t), t.TempDir(), func(c *Config) { c.ReplaceAfter = 200 * time.Millisecond })
	mesh, err := b.StartRoute(Mesh, "127.0.0.1:9")
	if err != nil {
		t.Fatal(err)
	}
	proxy := socksTo(t, func() string { return net.JoinHostPort("127.0.0.1", strconv.Itoa(mesh)) })
	if _, err := a.StartRoute(Mesh, proxy); err != nil {
		t.Fatal(err)
	}
	_ = b.SetContacts([]Contact{{Fingerprint: a.Fingerprint, Route: Mesh}})
	_ = a.SetContacts([]Contact{{Fingerprint: b.Fingerprint, Route: Mesh, Endpoints: []string{testMesh}}})
	waitBothOnline(t, a, b)
	on := func(n *node, peer string) Route {
		n.mu.Lock()
		defer n.mu.Unlock()
		if p := n.peers[peer]; p != nil && p.online() {
			return p.route
		}
		return ""
	}
	// The smaller fingerprint tries first.
	first, other := a, b
	if a.Fingerprint > b.Fingerprint {
		first, other = b, a
	}
	first.mu.Lock()
	first.peers[other.Fingerprint].rememberEndpoint(other.endpoint(), false)
	first.peers[other.Fingerprint].upgradeAt = time.Time{}
	first.mu.Unlock()
	time.Sleep(400 * time.Millisecond)
	if on(a, b.Fingerprint) != Mesh {
		t.Fatal("moved without permission")
	}
	first.SetUpgrades(true)
	until(t, 5*time.Second, "direct", func() bool { return on(a, b.Fingerprint) == Direct && on(b, a.Fingerprint) == Direct })
	if err := a.SendMessage(b.Fingerprint, Message{ID: fileMsg, Text: "hi"}); err != nil {
		t.Fatal(err)
	}
}

// A session over Tor moves to Yggdrasil without further permission, but never to a
// direct path, and not where a group wants Tor.
func TestSessionMovesFromTorToYggdrasil(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir(), func(c *Config) { c.ReplaceAfter = 200 * time.Millisecond })
	b := startNode(t, newSeed(t), t.TempDir(), func(c *Config) { c.ReplaceAfter = 200 * time.Millisecond })
	// The smaller fingerprint tries first.
	if a.Fingerprint > b.Fingerprint {
		a, b = b, a
	}
	for _, route := range []Route{Onion, Mesh} {
		port, err := b.StartRoute(route, "127.0.0.1:9")
		if err != nil {
			t.Fatal(err)
		}
		proxy := socksTo(t, func() string { return net.JoinHostPort("127.0.0.1", strconv.Itoa(port)) })
		if _, err := a.StartRoute(route, proxy); err != nil {
			t.Fatal(err)
		}
	}
	on := func(n *node, peer string) Route {
		n.mu.Lock()
		defer n.mu.Unlock()
		if p := n.peers[peer]; p != nil && p.online() {
			return p.route
		}
		return ""
	}
	direct := newLink(t, b.endpoint(), 0)
	_ = b.SetContacts([]Contact{{Fingerprint: a.Fingerprint, Route: Onion}})
	_ = a.SetContacts([]Contact{{Fingerprint: b.Fingerprint, Route: Onion, Endpoints: []string{testOnion(t, "41000")}}})
	waitBothOnline(t, a, b)
	if on(a, b.Fingerprint) != Onion {
		t.Fatal(on(a, b.Fingerprint))
	}
	due := func(known ...string) {
		a.mu.Lock()
		defer a.mu.Unlock()
		p := a.peers[b.Fingerprint]
		for _, address := range known {
			p.rememberEndpoint(address, false)
		}
		p.upgradeAt = time.Time{}
	}
	a.SetUpgrades(true)
	until(t, 5*time.Second, "hello", func() bool { engine, _, _, _ := a.flags(b.Fingerprint); return engine })
	due(direct.address)
	time.Sleep(400 * time.Millisecond)
	if on(a, b.Fingerprint) != Onion || direct.conns.Load() != 0 {
		t.Fatal("moved from Tor to a direct path")
	}
	a.mu.Lock()
	a.torGroups = map[string]bool{b.Fingerprint: true}
	a.mu.Unlock()
	due(testMesh)
	time.Sleep(400 * time.Millisecond)
	if on(a, b.Fingerprint) != Onion {
		t.Fatal("moved although a group wants Tor")
	}
	a.mu.Lock()
	a.torGroups = nil
	a.mu.Unlock()
	a.SetUpgrades(false)
	due()
	until(t, 5*time.Second, "Yggdrasil", func() bool { return on(a, b.Fingerprint) == Mesh && on(b, a.Fingerprint) == Mesh })
	if err := b.SendMessage(a.Fingerprint, Message{ID: fileMsg, Text: "hi"}); err != nil {
		t.Fatal(err)
	}
}

func TestStoppedRouteIsDialedAgainAtOnce(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir())
	befriend(t, a, b)
	waitBothOnline(t, a, b)
	a.StopRoute(Direct)
	until(t, 5*time.Second, "offline", func() bool { return !a.online(b.Fingerprint) })
	if _, err := a.StartRoute(Direct, ""); err != nil {
		t.Fatal(err)
	}
	until(t, 5*time.Second, "online", func() bool { return a.online(b.Fingerprint) })
}

func readState(t *testing.T, dir, name string) []byte {
	t.Helper()
	data, err := os.ReadFile(filepath.Join(dir, name))
	if err != nil {
		t.Fatal(err)
	}
	return data
}

// Both dial at the same moment, over several addresses of each other. One
// session remains, the same on both sides, and nobody loses it.
func TestSimultaneousDialsEndInOneSession(t *testing.T) {
	for round := range 4 {
		a := startNode(t, newSeed(t), t.TempDir())
		b := startNode(t, newSeed(t), t.TempDir())
		paths := func(n *node) (out []string) {
			for range 3 { // slow ones, so that the handshakes overlap
				out = append(out, newLink(t, n.endpoint(), 8<<10).address)
			}
			return out
		}
		toA, toB := paths(a), paths(b)
		_ = a.SetContacts([]Contact{{Fingerprint: b.Fingerprint, Route: Direct}})
		_ = b.SetContacts([]Contact{{Fingerprint: a.Fingerprint, Route: Direct}})
		_ = a.SetContacts([]Contact{{Fingerprint: b.Fingerprint, Route: Direct, Endpoints: toB}})
		_ = b.SetContacts([]Contact{{Fingerprint: a.Fingerprint, Route: Direct, Endpoints: toA}})
		waitBothOnline(t, a, b)
		time.Sleep(500 * time.Millisecond)
		sa, sb := a.sessionWith(b.Fingerprint), b.sessionWith(a.Fingerprint)
		time.Sleep(700 * time.Millisecond)
		if a.sessionWith(b.Fingerprint) != sa || b.sessionWith(a.Fingerprint) != sb || !sa.IsOnline() || !sb.IsOnline() {
			t.Fatalf("round %d: the session does not settle", round)
		}
		for _, n := range [][2]*node{{a, b}, {b, a}} {
			if err := n[0].SendMessage(n[1].Fingerprint, Message{ID: fileMsg, Text: "hi"}); err != nil {
				t.Fatalf("round %d: %v", round, err)
			}
		}
		a.Close()
		b.Close()
	}
}

// The Kotlin core applies its own rules to the same collision.
func TestSimultaneousDialsWithKotlinSettle(t *testing.T) {
	for round := range 4 {
		k := startKotlin(t)
		e := startNode(t, newSeed(t), t.TempDir())
		forth := newLink(t, net.JoinHostPort("127.0.0.1", strconv.Itoa(k.port)), 8<<10)
		back := newLink(t, e.endpoint(), 8<<10)
		if err := e.SetProfile(Profile{Name: "E"}); err != nil {
			t.Fatal(err)
		}
		if err := e.SetContacts([]Contact{{Fingerprint: k.fingerprint, Route: Direct,
			Endpoints: []string{forth.address}}}); err != nil {
			t.Fatal(err)
		}
		go func() { _, _ = k.ConnectPeer(back.address, e.Fingerprint) }()
		until(t, 10*time.Second, "online", func() bool { return e.online(k.fingerprint) && k.IsPeerOnline(e.Fingerprint) })
		time.Sleep(700 * time.Millisecond)
		s, ks := e.sessionWith(k.fingerprint), k.GetSession(e.Fingerprint)
		time.Sleep(700 * time.Millisecond)
		if s == nil || ks == nil || e.sessionWith(k.fingerprint) != s || k.GetSession(e.Fingerprint) != ks || !s.IsOnline() || !ks.IsOnline() {
			t.Fatalf("round %d: the session does not settle", round)
		}
		if err := e.SendMessage(k.fingerprint, Message{ID: fileMsg, Text: "hi"}); err != nil {
			t.Fatalf("round %d: %v", round, err)
		}
		if forth.conns.Load() == 0 || back.conns.Load() == 0 {
			t.Fatalf("round %d: only one side dialed", round)
		}
		e.Close()
		_ = k.Close()
	}
}

// A Kotlin core that has nothing to say still confirms the session, and never
// gets a frame that counts as a message before its tie-break.
func TestSilentKotlinCoreIsConfirmed(t *testing.T) {
	for _, engineDials := range []bool{true, false} {
		k := startKotlin(t)
		k.SetNickname("")
		e := startNode(t, newSeed(t), t.TempDir())
		_ = e.SetContacts([]Contact{{Fingerprint: k.fingerprint, Route: Direct}})
		if engineDials {
			if err := e.Connect(t.Context(), k.fingerprint, Direct, net.JoinHostPort("127.0.0.1", strconv.Itoa(k.port))); err != nil {
				t.Fatal(err)
			}
		} else if _, err := k.ConnectPeer(e.endpoint(), e.Fingerprint); err != nil {
			t.Fatal(err)
		}
		until(t, 3*time.Second, "online", func() bool { return e.online(k.fingerprint) })
		if k.GetSession(e.Fingerprint).HasExchangedMessages() {
			t.Fatal("the confirmation counts as a message")
		}
		select {
		case frame := <-k.received:
			t.Fatalf("shown: %v", frame)
		default:
		}
	}
}

// Two routes become ready at once and both lead to the same contact. The better
// one is used, and neither side ends up with a session the other closed.
func TestRoutesOfAContactDoNotCompete(t *testing.T) {
	for round := range 4 {
		a := startNode(t, newSeed(t), t.TempDir())
		b := startNode(t, newSeed(t), t.TempDir())
		mesh, err := b.StartRoute(Mesh, "127.0.0.1:9")
		if err != nil {
			t.Fatal(err)
		}
		over := newLink(t, net.JoinHostPort("127.0.0.1", strconv.Itoa(mesh)), 6<<10)
		if _, err := a.StartRoute(Mesh, socksTo(t, func() string { return over.address })); err != nil {
			t.Fatal(err)
		}
		direct := newLink(t, b.endpoint(), 8<<10)
		_ = b.SetContacts([]Contact{{Fingerprint: a.Fingerprint, Route: Direct}})
		_ = a.SetContacts([]Contact{{Fingerprint: b.Fingerprint, Route: Direct, Endpoints: []string{testMesh, direct.address}}})
		waitBothOnline(t, a, b)
		sa, sb := a.sessionWith(b.Fingerprint), b.sessionWith(a.Fingerprint)
		time.Sleep(1500 * time.Millisecond)
		if a.sessionWith(b.Fingerprint) != sa || b.sessionWith(a.Fingerprint) != sb || !sa.IsOnline() || !sb.IsOnline() {
			t.Fatalf("round %d: the session does not settle", round)
		}
		// A direct path that answers is enough.
		a.mu.Lock()
		route := a.peers[b.Fingerprint].route
		a.mu.Unlock()
		if route != Direct || direct.conns.Load() != 1 {
			t.Fatalf("round %d: %s, %d direct dials", round, route, direct.conns.Load())
		}
		a.Close()
		b.Close()
	}
}
