package engine

import (
	"context"
	"crypto/rand"
	"errors"
	"net"
	"strconv"
	"testing"
	"time"

	"twopchat/core/pkg/preview"
)

func testConfig(dir string) Config {
	return Config{
		StateDir:    dir,
		Keepalive:   func(Route) (time.Duration, time.Duration) { return 200 * time.Millisecond, time.Second },
		Backoff:     func(int) time.Duration { return 50 * time.Millisecond },
		TypingTTL:   300 * time.Millisecond,
		AvatarDelay: 10 * time.Millisecond,
		Tick:        20 * time.Millisecond,
	}
}

func newSeed(t *testing.T) []byte {
	t.Helper()
	seed := make([]byte, 32)
	if _, err := rand.Read(seed); err != nil {
		t.Fatal(err)
	}
	return seed
}

type node struct {
	*Engine
	seed   []byte
	dir    string
	port   int
	cursor uint64
}

func startNode(t *testing.T, seed []byte, dir string, tune ...func(*Config)) *node {
	t.Helper()
	cfg := testConfig(dir)
	for _, f := range tune {
		f(&cfg)
	}
	e, err := Open(seed, cfg)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(e.Close)
	port, err := e.StartRoute(Direct, "")
	if err != nil {
		t.Fatal(err)
	}
	return &node{Engine: e, seed: seed, dir: dir, port: port}
}

func (n *node) endpoint() string { return net.JoinHostPort("127.0.0.1", strconv.Itoa(n.port)) }

func befriend(t *testing.T, a, b *node) {
	t.Helper()
	if err := a.SetContacts([]Contact{{Fingerprint: b.Fingerprint, Route: Direct, Endpoints: []string{b.endpoint()}}}); err != nil {
		t.Fatal(err)
	}
	if err := b.SetContacts([]Contact{{Fingerprint: a.Fingerprint, Route: Direct, Endpoints: []string{a.endpoint()}}}); err != nil {
		t.Fatal(err)
	}
}

// expect waits for an event about peer that satisfies match.
func (n *node) expect(t *testing.T, what string, match func(Event) bool) Event {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		for _, event := range n.Wait(context.Background(), n.cursor, 200*time.Millisecond, 0) {
			n.cursor = event.Seq
			if match(event) {
				return event
			}
		}
	}
	t.Fatalf("%s: no matching event", what)
	return Event{}
}

func presence(peer, state string) func(Event) bool {
	return func(e Event) bool { return e.Kind == KindPresence && e.Peer == peer && e.State == state }
}

// waitBothOnline waits until each side has adopted the session and both
// keep it after the simultaneous-dial tie-break.
func waitBothOnline(t *testing.T, a, b *node) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	stable := 0
	for stable < 5 {
		if time.Now().After(deadline) {
			t.Fatal("peers did not both come online")
		}
		if a.state(b.Fingerprint) == StateOnline && b.state(a.Fingerprint) == StateOnline {
			stable++
		} else {
			stable = 0
		}
		time.Sleep(20 * time.Millisecond)
	}
}

func (n *node) state(peer string) string {
	statuses, _ := n.Snapshot()
	for _, s := range statuses {
		if s.Fingerprint == peer {
			return s.State
		}
	}
	return ""
}

func TestContactsConnectExchangeAndReceipt(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir())
	befriend(t, a, b)
	waitBothOnline(t, a, b)

	id := "0123456789abcdef0123456789abcdef"
	if err := a.Send(b.Fingerprint, preview.DeliveryEvent{ID: id, Text: "hello"}); err != nil {
		t.Fatal(err)
	}
	got := b.expect(t, "message", func(e Event) bool { return e.Kind == KindMessage })
	if got.Peer != a.Fingerprint || got.ID != id || got.Text != "hello" {
		t.Fatalf("message event %+v", got)
	}
	if err := b.Send(a.Fingerprint, preview.DeliveryEvent{ID: id, Receipt: true}); err != nil {
		t.Fatal(err)
	}
	a.expect(t, "receipt", func(e Event) bool { return e.Kind == KindReceipt && e.ID == id && e.Peer == b.Fingerprint })
}

func TestReconnectsAfterSessionLoss(t *testing.T) {
	noGrace := func(c *Config) { c.OfflineGrace = -1 }
	a := startNode(t, newSeed(t), t.TempDir(), noGrace)
	b := startNode(t, newSeed(t), t.TempDir(), noGrace)
	befriend(t, a, b)
	waitBothOnline(t, a, b)
	a.cursor = 0
	a.expect(t, "online", presence(b.Fingerprint, StateOnline))

	_, a.cursor = a.Snapshot()
	before := a.sessionWith(b.Fingerprint)
	dropSession(a, b.Fingerprint)
	// The scheduler may see the loss first: then it dials at once, and the peer is
	// connecting instead of offline.
	a.expect(t, "loss", func(ev Event) bool {
		return ev.Kind == KindPresence && ev.Peer == b.Fingerprint && ev.State != StateOnline
	})
	a.expect(t, "online again without user action", presence(b.Fingerprint, StateOnline))
	if now := a.sessionWith(b.Fingerprint); now == before {
		t.Fatal("the lost session counts")
	}
}

// A quick reconnect must not show the peer offline to the user.
func TestQuickReconnectDoesNotFlickerOffline(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir())
	befriend(t, a, b)
	waitBothOnline(t, a, b)
	_, a.cursor = a.Snapshot()

	dropSession(a, b.Fingerprint)
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		for _, event := range a.Wait(context.Background(), a.cursor, 100*time.Millisecond, 0) {
			a.cursor = event.Seq
			if event.Kind == KindPresence && event.Peer == b.Fingerprint && event.State == StateOffline {
				t.Fatal("peer reported offline during a quick reconnect")
			}
		}
	}
	if a.state(b.Fingerprint) != StateOnline {
		t.Fatal("peer did not reconnect")
	}
}

// Nor must a dial that fails before the time is over.
func TestFailedDialDoesNotFlickerOffline(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir())
	befriend(t, a, b)
	waitBothOnline(t, a, b)
	_, a.cursor = a.Snapshot()
	started := time.Now()
	b.StopRoute(Direct)
	a.expect(t, "a dial", presence(b.Fingerprint, StateConnecting))
	a.expect(t, "offline", presence(b.Fingerprint, StateOffline))
	if passed := time.Since(started); passed < a.cfg.OfflineGrace {
		t.Fatalf("offline after %v", passed)
	}
}

func dropSession(n *node, peer string) {
	n.mu.Lock()
	s := n.peers[peer].session
	n.mu.Unlock()
	_ = s.Close()
}

func TestRestartKeepsPortAndReconnects(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	bSeed, bDir := newSeed(t), t.TempDir()
	b := startNode(t, bSeed, bDir)
	befriend(t, a, b)
	a.expect(t, "online", presence(b.Fingerprint, StateOnline))

	oldPort := b.port
	b.Close()
	a.expect(t, "offline after restart", presence(b.Fingerprint, StateOffline))
	b2 := startNode(t, bSeed, bDir)
	if b2.port != oldPort {
		t.Fatalf("port changed across restart: %d -> %d", oldPort, b2.port)
	}
	if err := b2.SetContacts([]Contact{{Fingerprint: a.Fingerprint, Route: Direct}}); err != nil {
		t.Fatal(err)
	}
	a.expect(t, "reconnected to restarted peer", presence(b.Fingerprint, StateOnline))
}

func TestUnknownPeerIsRejected(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	stranger := startNode(t, newSeed(t), t.TempDir())
	err := stranger.Connect(context.Background(), a.Fingerprint, Direct, a.endpoint())
	if err == nil {
		t.Fatal("unknown peer completed a handshake")
	}
	if state := a.state(stranger.Fingerprint); state == StateOnline {
		t.Fatal("unknown peer has a session")
	}

	if err := a.AllowPairing(stranger.Fingerprint); err != nil {
		t.Fatal(err)
	}
	if err := stranger.Connect(context.Background(), a.Fingerprint, Direct, a.endpoint()); err != nil {
		t.Fatalf("verified pairing failed: %v", err)
	}
	a.expect(t, "paired peer online", presence(stranger.Fingerprint, StateOnline))
}

func TestWrongFingerprintFailsOutbound(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir())
	impostor := startNode(t, newSeed(t), t.TempDir())
	if err := impostor.AllowPairing(a.Fingerprint); err != nil {
		t.Fatal(err)
	}
	if err := a.SetContacts([]Contact{{Fingerprint: b.Fingerprint, Route: Direct}}); err != nil {
		t.Fatal(err)
	}
	// a believes b lives at the impostor's address.
	if err := a.Connect(context.Background(), b.Fingerprint, Direct, impostor.endpoint()); err == nil {
		t.Fatal("handshake succeeded with a different identity")
	}
	if a.state(b.Fingerprint) == StateOnline {
		t.Fatal("pinned peer marked online after a mismatched handshake")
	}
	a.expect(t, "key warning", func(ev Event) bool {
		return ev.Kind == KindPresence && ev.Peer == b.Fingerprint && ev.KeyMismatch
	})
	peers, _ := a.Snapshot()
	for _, p := range peers {
		if p.Fingerprint == b.Fingerprint && p.KeyMismatch {
			return
		}
	}
	t.Fatal("warning missing after resync")
}

func TestTypingExpiresAndClearsOnDisconnect(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir())
	befriend(t, a, b)
	waitBothOnline(t, a, b)

	if err := a.SetTyping(b.Fingerprint, true); err != nil {
		t.Fatal(err)
	}
	b.expect(t, "typing", func(e Event) bool { return e.Kind == KindTyping && e.Peer == a.Fingerprint && e.Typing })
	start := time.Now()
	b.expect(t, "typing expired", func(e Event) bool { return e.Kind == KindTyping && !e.Typing })
	if time.Since(start) > 2*time.Second {
		t.Fatal("typing state outlived its TTL")
	}

	a.mu.Lock()
	a.peers[b.Fingerprint].typingOut = false
	a.mu.Unlock()
	if err := a.SetTyping(b.Fingerprint, true); err != nil {
		t.Fatal(err)
	}
	b.expect(t, "typing again", func(e Event) bool { return e.Kind == KindTyping && e.Typing })
	a.Close()
	b.expect(t, "typing cleared with session", func(e Event) bool { return e.Kind == KindTyping && !e.Typing })
}

func TestSimultaneousDialsKeepOneSession(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir())
	befriend(t, a, b)
	go func() { _ = a.Connect(context.Background(), b.Fingerprint, Direct, b.endpoint()) }()
	go func() { _ = b.Connect(context.Background(), a.Fingerprint, Direct, a.endpoint()) }()
	a.expect(t, "online", presence(b.Fingerprint, StateOnline))
	b.expect(t, "online", presence(a.Fingerprint, StateOnline))
	time.Sleep(300 * time.Millisecond)
	id := "fedcba9876543210fedcba9876543210"
	if err := a.Send(b.Fingerprint, preview.DeliveryEvent{ID: id, Text: "after race"}); err != nil {
		t.Fatal(err)
	}
	b.expect(t, "message after race", func(e Event) bool { return e.Kind == KindMessage && e.ID == id })
	if a.state(b.Fingerprint) != StateOnline || b.state(a.Fingerprint) != StateOnline {
		t.Fatal("a side ended offline after simultaneous dials")
	}
}

func TestOfflineSendFailsFast(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	peer := startNode(t, newSeed(t), t.TempDir())
	err := a.Send(peer.Fingerprint, preview.DeliveryEvent{ID: "0123456789abcdef0123456789abcdef", Text: "x"})
	if !errors.Is(err, ErrOffline) {
		t.Fatalf("offline send error = %v", err)
	}
}

func TestBusResyncAfterOverflow(t *testing.T) {
	b := newBus()
	for range maxBacklog + 10 {
		b.publish(Event{Kind: KindPresence})
	}
	events, _ := b.since(1, 10)
	if len(events) != 1 || events[0].Kind != KindResync {
		t.Fatalf("expected resync, got %+v", events)
	}
	events, _ = b.since(events[0].Seq, 10)
	if len(events) != 0 {
		t.Fatalf("resync cursor is not at the newest event: %d more", len(events))
	}
}

func TestOverlayRouteListensBeforeItsProxyIsReady(t *testing.T) {
	e, err := Open(newSeed(t), testConfig(t.TempDir()))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(e.Close)
	port, err := e.StartRoute(Mesh, "")
	if err != nil || port == 0 {
		t.Fatalf("overlay listener without proxy: port %d, %v", port, err)
	}
	peer := startNode(t, newSeed(t), t.TempDir())
	err = e.Connect(context.Background(), peer.Fingerprint, Mesh, "[200::1]:1234")
	if !errors.Is(err, ErrRoute) {
		t.Fatalf("dial before proxy = %v, want ErrRoute", err)
	}
	again, err := e.StartRoute(Mesh, "127.0.0.1:9")
	if err != nil || again != port {
		t.Fatalf("setting the proxy changed the listener: %d -> %d, %v", port, again, err)
	}
	if _, err := e.StartRoute(Mesh, "10.0.0.1:9"); !errors.Is(err, ErrRoute) {
		t.Fatalf("non-loopback proxy accepted: %v", err)
	}
	if err := e.SuperviseRoute(Mesh, 0); !errors.Is(err, ErrRoute) {
		t.Fatalf("supervising pid 0 = %v", err)
	}
}
