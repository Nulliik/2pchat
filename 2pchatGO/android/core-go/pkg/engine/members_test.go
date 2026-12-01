package engine

import (
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"slices"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"twopchat/core/pkg/crypto"
	"twopchat/core/pkg/protocol"
	"twopchat/core/pkg/session"
	"twopchat/core/pkg/transport"
)

// overlays gives n all routes; its overlay dials reach target's listeners.
func (n *node) overlays(t *testing.T, target *node) {
	t.Helper()
	for _, route := range []Route{Mesh, Onion} {
		proxy := socksTo(t, func() string {
			target.mu.Lock()
			defer target.mu.Unlock()
			if r := target.routes[route]; r != nil {
				return net.JoinHostPort("127.0.0.1", strconv.Itoa(r.port))
			}
			return "127.0.0.1:1"
		})
		if _, err := n.StartRoute(route, proxy); err != nil {
			t.Fatal(err)
		}
	}
}

func groupsOn(c *Config) { c.Groups = true }

// memberPair returns two nodes with all routes that know each other from a group.
func memberPair(t *testing.T) (a, b *node, onion string) {
	t.Helper()
	a = startNode(t, newSeed(t), t.TempDir(), groupsOn)
	b = startNode(t, newSeed(t), t.TempDir(), groupsOn)
	a.overlays(t, b)
	b.overlays(t, a)
	a.haveMembers(t, b)
	b.haveMembers(t, a)
	return a, b, testOnion(t, "41002")
}

func (n *node) haveMembers(t *testing.T, others ...*node) {
	t.Helper()
	var list []string
	for _, o := range others {
		list = append(list, o.Fingerprint)
	}
	if err := n.SetMembers(list); err != nil {
		t.Fatal(err)
	}
}

// attempt makes a handshake with n over one of its listeners, as anyone with the
// address can, and returns how many bytes n answered.
func (n *node) attempt(t *testing.T, id *crypto.IdentityKeyPair, route Route) (int64, bool) {
	t.Helper()
	n.mu.Lock()
	r := n.routes[route]
	n.mu.Unlock()
	if r == nil {
		return 0, false
	}
	conn, err := net.Dial("tcp", net.JoinHostPort("127.0.0.1", strconv.Itoa(r.port)))
	if err != nil {
		t.Fatal(err)
	}
	var read atomic.Int64
	priv, pub, err := crypto.GenerateX25519Keypair()
	if err != nil {
		t.Fatal(err)
	}
	s, err := session.NewSession(countingConn{conn, &read}, true, id, priv, pub, n.Fingerprint, 2*time.Second)
	if err == nil {
		_ = s.Close()
	}
	return read.Load(), err == nil
}

// Every combination of who the peer is and of the user's choices.
func TestWhoIsAnsweredOnWhichRoute(t *testing.T) {
	all := []Route{Direct, Mesh, Onion}
	for _, member := range []bool{false, true} {
		for _, who := range []string{"stranger", "contact", "pairing"} {
			for _, only := range []Route{"", Direct, Mesh, Onion} {
				if only != "" && who != "contact" {
					continue
				}
				for _, allowed := range [][]Route{all, {Onion}, {Direct, Mesh}, {Mesh, Onion}} {
					name := fmt.Sprintf("member %v %s only %q allowed %v", member, who, only, allowed)
					t.Run(name, func(t *testing.T) {
						t.Parallel()
						a := startNode(t, newSeed(t), t.TempDir(), groupsOn)
						for _, route := range []Route{Mesh, Onion} {
							if _, err := a.StartRoute(route, ""); err != nil {
								t.Fatal(err)
							}
						}
						id, err := crypto.IdentityKeyPairFromSeed(newSeed(t))
						if err != nil {
							t.Fatal(err)
						}
						peer := id.Fingerprint()
						if member {
							if err := a.SetMembers([]string{peer}); err != nil {
								t.Fatal(err)
							}
						}
						switch who {
						case "contact":
							a.know(t, peer, only)
						case "pairing":
							if err := a.AllowPairing(peer); err != nil {
								t.Fatal(err)
							}
						}
						if err := a.SetRoutes(allowed); err != nil {
							t.Fatal(err)
						}
						for _, route := range all {
							want := slices.Contains(allowed, route)
							switch {
							case who == "contact":
								want = want && (only == "" || only == route)
							case who == "stranger" && member:
								want = want && route == Onion
							case who == "stranger":
								want = false
							}
							read, ok := a.attempt(t, id, route)
							if ok != want || (read > 0) != want {
								t.Errorf("%s: answered %v, %d bytes, want %v", route, ok, read, want)
							}
						}
					})
				}
			}
		}
	}
}

func TestMembersDialOnlyOverTor(t *testing.T) {
	a, b, onion := memberPair(t)
	direct := newLink(t, b.endpoint(), 0)
	for route, endpoint := range map[Route]string{Direct: direct.address, Mesh: testMesh} {
		if err := a.Connect(t.Context(), b.Fingerprint, route, endpoint); !errors.Is(err, ErrRoute) {
			t.Fatalf("%s: %v", route, err)
		}
	}
	if err := a.Connect(t.Context(), b.Fingerprint, Onion, onion); err != nil {
		t.Fatal(err)
	}
	until(t, 5*time.Second, "both", func() bool { return a.routeTo(b.Fingerprint) == Onion && b.routeTo(a.Fingerprint) == Onion })
	// Nothing moves the session to another route.
	a.SetUpgrades(true)
	b.SetUpgrades(true)
	for _, n := range []*node{a, b} {
		n.mu.Lock()
		for _, p := range n.peers {
			p.engine, p.upgradeAt = true, time.Time{}
			p.endpoints = append(p.endpoints, direct.address)
		}
		n.mu.Unlock()
		n.Nudge()
	}
	time.Sleep(300 * time.Millisecond)
	if direct.conns.Load() != 0 || a.routeTo(b.Fingerprint) != Onion {
		t.Fatal("dialed directly")
	}
	// Without Tor there is nothing instead.
	if err := a.SetRoutes([]Route{Direct, Mesh}); err != nil {
		t.Fatal(err)
	}
	until(t, 5*time.Second, "offline", func() bool { return !a.online(b.Fingerprint) })
	time.Sleep(300 * time.Millisecond)
	if direct.conns.Load() != 0 || a.online(b.Fingerprint) {
		t.Fatal("replaced Tor")
	}
}

// drainEvents returns the events of n since the last ones.
func (n *node) drainEvents() []Event {
	events := n.Wait(n.ctx, n.cursor, 300*time.Millisecond, 0)
	if len(events) > 0 {
		n.cursor = events[len(events)-1].Seq
	}
	return events
}

// rawSession is a peer with keys of its own and no engine: it sends anything and
// shows everything it gets.
func rawSession(t *testing.T, n *node, seed []byte, route Route) (*session.Session, chan map[string]any) {
	t.Helper()
	id, err := crypto.IdentityKeyPairFromSeed(seed)
	if err != nil {
		t.Fatal(err)
	}
	n.mu.Lock()
	port := n.routes[route].port
	n.mu.Unlock()
	conn, err := net.Dial("tcp", net.JoinHostPort("127.0.0.1", strconv.Itoa(port)))
	if err != nil {
		t.Fatal(err)
	}
	priv, pub, err := crypto.GenerateX25519Keypair()
	if err != nil {
		t.Fatal(err)
	}
	s, err := session.NewSession(conn, true, id, priv, pub, n.Fingerprint, 3*time.Second, session.WithCapabilities(protocol.AndroidCapabilities()))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = s.Close() })
	got := make(chan map[string]any, 256)
	go func() {
		for msg := range s.Messages() {
			got <- msg
		}
	}()
	if _, err := s.SendReliable(helloFrame()); err != nil {
		t.Fatal(err)
	}
	until(t, 5*time.Second, "online", func() bool { return n.online(id.Fingerprint()) })
	return s, got
}

// personalFrames are all that a contact may send.
func personalFrames() []map[string]any {
	return []map[string]any{
		{"type": "text", "message_id": "m1", "text": "hi"},
		{"type": "reply", "message_id": "m2", "text": "hi", "reply_to_id": "x", "reply_to_text": "y"},
		{"type": "chat", "text": "hi"},
		{"type": "delivery_receipt", "message_id": "m1"},
		{"type": "read_receipt", "message_id": "m1"},
		{"type": "edit_message", "message_id": "m1", "text": "x", "control_id": "c"},
		{"type": "delete_message", "message_id": "m1", "control_id": "c"},
		{"type": "reaction", "message_id": "m1", "emoji": "x"},
		{"type": "pin_message", "message_id": "m1", "version": 1},
		{"type": "typing_state", "is_typing": true},
		{"type": "endpoint_update", "routes": []any{"10.9.9.9:50001", testMesh}},
		{"type": "profile_avatar_share", "nickname": "Eve", "fingerprint": "x"},
		{"type": "profile_request", "fingerprint": "x"},
		{"type": "forwarding_state", "enabled": false},
		{"type": "direct_wallpaper_update", "wallpaper_data": "", "dimming": 1, "is_blur": false},
		{"type": "sticker_pack_request", "pack_id": "cats"},
		{"type": "verification_request", "request_id": "v"},
		{"type": "file", "message_id": "m3", "file_name": "a", "file_size": 1, "consent": true},
		{"type": "file_accept", "message_id": "m3"},
		{"type": "preview_attachment_v1", "action": "offer", "id": "x", "name": "n", "size": 1},
	}
}

func TestMemberIsNoContact(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir(), groupsOn)
	if _, err := a.StartRoute(Onion, ""); err != nil {
		t.Fatal(err)
	}
	seed := newSeed(t)
	id, _ := crypto.IdentityKeyPairFromSeed(seed)
	peer := id.Fingerprint()
	if err := a.SetMembers([]string{peer}); err != nil {
		t.Fatal(err)
	}
	onion := testOnion(t, "41003")
	if err := a.SetLocalEndpoints([]string{testLAN, testMesh, onion}); err != nil {
		t.Fatal(err)
	}
	if err := a.SetProfile(Profile{Name: "Alice"}); err != nil {
		t.Fatal(err)
	}
	s, got := rawSession(t, a, seed, Onion)
	for _, frame := range personalFrames() {
		if _, err := s.SendReliable(frame); err != nil {
			t.Fatal(frame["type"], err)
		}
	}
	// Nothing of it is shown, and the member is nobody the user knows.
	for _, ev := range a.drainEvents() {
		if ev.Peer == peer {
			t.Errorf("event %+v", ev)
		}
	}
	if statuses, _ := a.Snapshot(); len(statuses) != 0 || len(a.known(peer)) != 0 || len(a.storeFiles(t)) != 0 {
		t.Errorf("%+v", statuses)
	}
	// Nothing personal goes out.
	if err := a.SetLocalEndpoints([]string{testLAN, onion}); err != nil {
		t.Fatal(err)
	}
	for what, err := range map[string]error{
		"text":    a.SendMessage(peer, Message{ID: "m", Text: "x"}),
		"typing":  a.SetTyping(peer, true),
		"receipt": a.SendReceipt(peer, "m"),
		"control": a.SendControl(peer, Control{Kind: "read", ID: "m"}),
		"profile": a.RequestProfile(peer),
	} {
		if err == nil {
			t.Error("sent", what)
		}
	}
	src, _ := writeFile(t, 1000)
	raw, err := a.PrepareFile(src, "x.bin", fileMsg)
	if err != nil {
		t.Fatal(err)
	}
	if err := a.SendFile(peer, raw); err == nil {
		t.Error("sent a file")
	}
	// A group frame passes both ways.
	if err := a.sendFrame(peer, map[string]any{"type": "group_typing_v1", "version": 1}); err == nil {
		t.Error("a group frame before negotiation")
	}
	if _, err := s.SendReliable(map[string]any{"type": "identity_info"}); err != nil {
		t.Fatal(err)
	}
	until(t, 5*time.Second, "group frame", func() bool {
		return a.sendFrame(peer, map[string]any{"type": "group_typing_v1", "version": 1}) == nil
	})
	time.Sleep(300 * time.Millisecond)
	seen := map[string]bool{}
	for len(got) > 0 {
		msg := <-got
		text, _ := json.Marshal(msg)
		for _, secret := range []string{"10.", testMesh, onion, "Alice", "endpoint_update"} {
			if strings.Contains(string(text), secret) {
				t.Errorf("sent %s", text)
			}
		}
		seen[fmt.Sprint(msg["type"])] = true
	}
	for kind := range seen {
		if kind != "status" && kind != "identity_info" && kind != "group_typing_v1" && kind != "ping" && kind != "pong" {
			t.Errorf("sent %s", kind)
		}
	}
	if !seen["group_typing_v1"] {
		t.Error("no group frame")
	}

	// Saved by the user, it is a contact at once.
	a.know(t, peer, "")
	a.expect(t, "presence", presence(peer, StateOnline))
	if _, err := s.SendReliable(map[string]any{"type": "text", "message_id": "m9", "text": "hello"}); err != nil {
		t.Fatal(err)
	}
	if ev := a.expect(t, "text", kind(KindMessage)); ev.ID != "m9" {
		t.Fatal(ev)
	}
	if err := a.SendMessage(peer, Message{ID: "m", Text: "x"}); err != nil {
		t.Fatal(err)
	}
	// The addresses that a session over Tor may carry, now.
	until(t, 5*time.Second, "addresses", func() bool {
		for len(got) > 0 {
			if msg := <-got; msg["type"] == "endpoint_update" {
				routes, _ := msg["routes"].([]any)
				if len(routes) != 1 || routes[0] != onion {
					t.Fatalf("addresses %v", routes)
				}
				return true
			}
		}
		return false
	})
	// And no contact any more when removed: the session ends.
	if err := a.SetContacts(nil); err != nil {
		t.Fatal(err)
	}
	until(t, 5*time.Second, "offline", func() bool { return !a.online(peer) })
}

// A binary file frame has a type of its own.
func TestMemberSendsNoFileChunks(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir(), groupsOn)
	if _, err := a.StartRoute(Onion, ""); err != nil {
		t.Fatal(err)
	}
	seed := newSeed(t)
	id, _ := crypto.IdentityKeyPairFromSeed(seed)
	if err := a.SetMembers([]string{id.Fingerprint()}); err != nil {
		t.Fatal(err)
	}
	s, _ := rawSession(t, a, seed, Onion)
	a.mu.Lock()
	p := a.peers[id.Fingerprint()]
	a.mu.Unlock()
	if a.acceptable(p, map[string]any{"type": string(session.TypeFileChunk)}) {
		t.Fatal("a chunk would be handled")
	}
	if _, err := s.SendReliableFileChunk(make([]byte, transport.FileIDSize), 0, []byte("data")); err != nil {
		t.Fatal(err)
	}
	if files := a.storeFiles(t); len(files) != 0 {
		t.Fatal(files)
	}
}

func TestLeavingMembersLoseTheSession(t *testing.T) {
	a, b, onion := memberPair(t)
	if err := a.Connect(t.Context(), b.Fingerprint, Onion, onion); err != nil {
		t.Fatal(err)
	}
	until(t, 5*time.Second, "online", func() bool { return b.online(a.Fingerprint) })
	a.haveMembers(t)
	until(t, 5*time.Second, "offline", func() bool { return !a.online(b.Fingerprint) && !b.online(a.Fingerprint) })
	// b still thinks otherwise and is not answered.
	if read, ok := a.attempt(t, b.identity, Onion); ok || read != 0 {
		t.Fatalf("answered %d bytes", read)
	}
	if bad := []string{a.Fingerprint}; a.SetMembers(bad) == nil || a.SetMembers([]string{"x"}) == nil ||
		a.SetMembers(make([]string, maxMembers+1)) == nil {
		t.Fatal("accepted")
	}
}

// Someone with whom the user has a session becomes a member, and pairing ends.
func TestPairingOfAMemberEnds(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir(), groupsOn)
	b := startNode(t, newSeed(t), t.TempDir(), groupsOn)
	a.haveMembers(t, b)
	for _, pair := range [][2]*node{{a, b}, {b, a}} {
		if err := pair[0].AllowPairing(pair[1].Fingerprint); err != nil {
			t.Fatal(err)
		}
	}
	// The user pairs: any route will do, and the application hears of it.
	if err := b.Connect(t.Context(), a.Fingerprint, Direct, a.endpoint()); err != nil {
		t.Fatal(err)
	}
	a.expect(t, "presence", presence(b.Fingerprint, StateOnline))
	if err := a.SendMessage(b.Fingerprint, Message{ID: "m", Text: "x"}); err != nil {
		t.Fatal(err)
	}
	a.mu.Lock()
	a.pairing[b.Fingerprint] = time.Now().Add(-time.Second)
	a.mu.Unlock()
	until(t, 5*time.Second, "offline", func() bool { return !a.online(b.Fingerprint) })
	if read, ok := a.attempt(t, b.identity, Direct); ok || read != 0 {
		t.Fatalf("answered %d bytes", read)
	}
}

// Pairing with a member that is online over Tor makes its session personal.
func TestPairingWithAnOnlineMember(t *testing.T) {
	a, b, onion := memberPair(t)
	if err := a.Connect(t.Context(), b.Fingerprint, Onion, onion); err != nil {
		t.Fatal(err)
	}
	until(t, 5*time.Second, "online", func() bool { return b.online(a.Fingerprint) })
	if err := a.SendMessage(b.Fingerprint, Message{ID: "m", Text: "x"}); !errors.Is(err, ErrOffline) {
		t.Fatal(err)
	}
	for _, pair := range [][2]*node{{a, b}, {b, a}} {
		if err := pair[0].AllowPairing(pair[1].Fingerprint); err != nil {
			t.Fatal(err)
		}
		pair[0].expect(t, "presence", presence(pair[1].Fingerprint, StateOnline))
	}
	if err := a.SendMessage(b.Fingerprint, Message{ID: "m", Text: "x"}); err != nil {
		t.Fatal(err)
	}
	b.expect(t, "text", kind(KindMessage))
}

// Members, contacts and routes change while sessions begin. Nobody may be left
// with a session that the rules do not allow.
func TestMembersChangeDuringHandshakes(t *testing.T) {
	a, b, onion := memberPair(t)
	stop := time.Now().Add(1500 * time.Millisecond)
	done := make(chan struct{})
	go func() {
		defer close(done)
		for i := 0; time.Now().Before(stop); i++ {
			switch i % 4 {
			case 0:
				_ = a.SetMembers([]string{b.Fingerprint})
			case 1:
				_ = a.SetContacts([]Contact{{Fingerprint: b.Fingerprint, Route: Direct, Endpoints: []string{b.endpoint()}}})
			case 2:
				_ = a.SetContacts(nil)
			case 3:
				_ = a.SetMembers(nil)
			}
			time.Sleep(time.Duration(i%7) * time.Millisecond)
		}
	}()
	for time.Now().Before(stop) {
		_ = a.Connect(t.Context(), b.Fingerprint, Onion, onion)
		_, _ = a.attempt(t, b.identity, Direct)
		a.drainOne()
	}
	<-done
	if err := a.SetContacts(nil); err != nil {
		t.Fatal(err)
	}
	a.haveMembers(t, b)
	until(t, 5*time.Second, "only Tor", func() bool { route := a.routeTo(b.Fingerprint); return route == "" || route == Onion })
	time.Sleep(200 * time.Millisecond)
	if route := a.routeTo(b.Fingerprint); route == Direct || route == Mesh {
		t.Fatal(route)
	}
}

func (n *node) drainOne() { _ = n.Wait(n.ctx, n.cursor, time.Millisecond, 0) }
