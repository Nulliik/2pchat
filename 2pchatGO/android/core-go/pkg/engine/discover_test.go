package engine

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"slices"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"twopchat/core/pkg/discovery"
	"twopchat/core/pkg/preview"
)

// noTracker refuses connections, so announcing does nothing in tests.
var noTracker = []string{"http://127.0.0.1:1/announce"}

func TestSearchCode(t *testing.T) {
	fingerprint := "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8="
	sum := sha256.Sum256([]byte(fingerprint))
	full := hex.EncodeToString(sum[:])[:20]
	if searchCode(fingerprint) != full {
		t.Fatalf("code %s, want %s", searchCode(fingerprint), full)
	}
	for _, c := range []struct {
		in, out string
		ok      bool
	}{
		{full[:8] + "-" + full[8:12] + "-" + full[12:16] + "-" + full[16:], full, true},
		{strings.ToUpper(full), full, true},
		{" " + full[:10] + " " + full[10:] + " ", full, true},
		// Only the whole code: a shorter one could be matched by a key made to match.
		{full[:8], "", false},
		{full[:19], "", false},
		{full + "0", "", false},
		{"a1b2c3dg", "", false},
		{"", "", false},
	} {
		got, ok := NormalizeSearchCode(c.in)
		if ok != c.ok || ok && got != c.out {
			t.Errorf("NormalizeSearchCode(%q) = %q, %v", c.in, got, ok)
		}
	}
	if !codeMatches(fingerprint, full) || codeMatches(fingerprint, full[:8]) ||
		codeMatches(fingerprint, flipLast(full)) {
		t.Fatal("codeMatches")
	}
}

// flipLast changes the last digit of a code.
func flipLast(code string) string {
	last := byte('0')
	if code[len(code)-1] == '0' {
		last = '1'
	}
	return code[:len(code)-1] + string(last)
}

func reachCode(n *node, target *node, code string) (string, error) {
	return n.reach(context.Background(), Direct, []string{target.endpoint()}, code)
}

func quiet(t *testing.T, n *node, what string, match func(Event) bool) {
	t.Helper()
	deadline := time.Now().Add(400 * time.Millisecond)
	for time.Now().Before(deadline) {
		for _, event := range n.Wait(context.Background(), n.cursor, 100*time.Millisecond, 0) {
			n.cursor = event.Seq
			if match(event) {
				t.Fatalf("%s: unexpected event %+v", what, event)
			}
		}
	}
}

func request(peer, state string) func(Event) bool {
	return func(e Event) bool { return e.Kind == KindRequest && e.Peer == peer && e.State == state }
}

func TestStrangerNeedsDiscoverable(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	stranger := startNode(t, newSeed(t), t.TempDir())
	code := searchCode(a.Fingerprint)
	if _, err := reachCode(stranger, a, code); !errors.Is(err, ErrNotFound) {
		t.Fatalf("reached a device that may not be found: %v", err)
	}
	quiet(t, a, "not discoverable", func(e Event) bool { return e.Peer == stranger.Fingerprint })
}

func TestRequestPassesNothingUntilAccepted(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	stranger := startNode(t, newSeed(t), t.TempDir())
	if err := a.SetDiscoverable(Direct, "alice", noTracker, "", ""); err != nil {
		t.Fatal(err)
	}
	found, err := reachCode(stranger, a, searchCode(a.Fingerprint))
	if err != nil || found != a.Fingerprint {
		t.Fatalf("reach: %q, %v", found, err)
	}
	a.expect(t, "request", request(stranger.Fingerprint, "open"))
	if got := a.Requests(); len(got) != 1 || got[0] != stranger.Fingerprint {
		t.Fatalf("requests %v", got)
	}
	if a.state(stranger.Fingerprint) != "" {
		t.Fatal("a request is in the snapshot")
	}
	id := "0123456789abcdef0123456789abcdef"
	if err := stranger.Send(a.Fingerprint, preview.DeliveryEvent{ID: id, Text: "hello"}); err != nil {
		t.Fatal(err)
	}
	quiet(t, a, "request", func(e Event) bool { return e.Peer == stranger.Fingerprint && e.Kind != KindRequest })

	if err := a.AllowPairing(stranger.Fingerprint); err != nil {
		t.Fatal(err)
	}
	a.expect(t, "accepted", presence(stranger.Fingerprint, StateOnline))
	if len(a.Requests()) != 0 {
		t.Fatal("an accepted request is still open")
	}
	if err := stranger.Send(a.Fingerprint, preview.DeliveryEvent{ID: id, Text: "hello"}); err != nil {
		t.Fatal(err)
	}
	a.expect(t, "message", func(e Event) bool { return e.Kind == KindMessage && e.Peer == stranger.Fingerprint })
}

func TestWrongCodeLeavesNoRequest(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	other := startNode(t, newSeed(t), t.TempDir())
	stranger := startNode(t, newSeed(t), t.TempDir())
	if err := a.SetDiscoverable(Direct, "alice", noTracker, "", ""); err != nil {
		t.Fatal(err)
	}
	// Someone else announced under the same name and short code.
	if _, err := reachCode(stranger, a, searchCode(other.Fingerprint)); !errors.Is(err, ErrNotFound) {
		t.Fatalf("reached a device with another code: %v", err)
	}
	// The short code matches, the rest does not.
	if _, err := reachCode(stranger, a, flipLast(searchCode(a.Fingerprint))); !errors.Is(err, ErrNotFound) {
		t.Fatalf("reached a device whose full code differs: %v", err)
	}
	quiet(t, a, "wrong code", request(stranger.Fingerprint, "open"))
	if stranger.state(a.Fingerprint) == StateOnline {
		t.Fatal("a session stayed after a wrong code")
	}
}

func TestDeclinedStrangerIsRefused(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	stranger := startNode(t, newSeed(t), t.TempDir())
	if err := a.SetDiscoverable(Direct, "alice", noTracker, "", ""); err != nil {
		t.Fatal(err)
	}
	code := searchCode(a.Fingerprint)
	if _, err := reachCode(stranger, a, code); err != nil {
		t.Fatal(err)
	}
	a.expect(t, "request", request(stranger.Fingerprint, "open"))
	if err := a.DeclineRequest(stranger.Fingerprint); err != nil {
		t.Fatal(err)
	}
	a.expect(t, "declined", request(stranger.Fingerprint, "closed"))
	if _, err := reachCode(stranger, a, code); !errors.Is(err, ErrNotFound) {
		t.Fatalf("a declined stranger came back: %v", err)
	}
}

func TestBlockedPeerIsRefused(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir())
	if err := a.SetDiscoverable(Direct, "alice", noTracker, "", ""); err != nil {
		t.Fatal(err)
	}
	a.contacts(t, b)
	b.contacts(t, a)
	eventually(t, "connected", func() bool { return a.state(b.Fingerprint) == StateOnline })
	// As the application blocks: first refused, then no contact any more.
	if err := a.SetBlocked([]string{b.Fingerprint}); err != nil {
		t.Fatal(err)
	}
	a.contacts(t)
	eventually(t, "disconnected", func() bool { return b.state(a.Fingerprint) != StateOnline })
	code := searchCode(a.Fingerprint)
	if _, err := reachCode(b, a, code); !errors.Is(err, ErrNotFound) {
		t.Fatalf("a blocked peer came back: %v", err)
	}
	if len(a.Requests()) != 0 {
		t.Fatal("a blocked peer sent a request")
	}
	if err := a.SetBlocked(nil); err != nil {
		t.Fatal(err)
	}
	a.contacts(t, b)
	eventually(t, "connected again", func() bool { return a.state(b.Fingerprint) == StateOnline })
	if a.SetBlocked([]string{"x"}) == nil {
		t.Fatal("took a malformed fingerprint")
	}
}

func TestHidingEndsRequests(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	stranger := startNode(t, newSeed(t), t.TempDir())
	if err := a.SetDiscoverable(Direct, "alice", noTracker, "", ""); err != nil {
		t.Fatal(err)
	}
	code := searchCode(a.Fingerprint)
	if _, err := reachCode(stranger, a, code); err != nil {
		t.Fatal(err)
	}
	a.expect(t, "request", request(stranger.Fingerprint, "open"))
	if err := a.SetDiscoverable(Direct, "", nil, "", ""); err != nil {
		t.Fatal(err)
	}
	a.expect(t, "hidden", request(stranger.Fingerprint, "closed"))
	if _, err := reachCode(stranger, a, code); !errors.Is(err, ErrNotFound) {
		t.Fatalf("reached a device that hid: %v", err)
	}
}

func TestRequestsAreLimited(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	if err := a.SetDiscoverable(Direct, "alice", noTracker, "", ""); err != nil {
		t.Fatal(err)
	}
	code := searchCode(a.Fingerprint)
	for i := range maxRequests + 1 {
		stranger := startNode(t, newSeed(t), t.TempDir())
		_, err := reachCode(stranger, a, code)
		if i < maxRequests && err != nil {
			t.Fatalf("request %d: %v", i, err)
		}
		// The stranger's handshake ends once a acknowledges it, which can be
		// before a adopts the session and counts it as an open request.
		for deadline := time.Now().Add(5 * time.Second); i < maxRequests && len(a.Requests()) <= i; {
			if time.Now().After(deadline) {
				t.Fatalf("request %d is not open: %v", i, a.Requests())
			}
			time.Sleep(5 * time.Millisecond)
		}
		if i == maxRequests && !errors.Is(err, ErrNotFound) {
			t.Fatalf("request over the limit: %v", err)
		}
	}
}

func TestOwnAddressIsNotSearched(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	if _, err := a.FindAddress(Direct, noTracker, "alice", a.SearchCode(), "", "", 1); !errors.Is(err, ErrPeer) {
		t.Fatalf("own address: %v", err)
	}
	if _, err := a.FindAddress(Direct, noTracker, "alice", "xyz", "", "", 2); !errors.Is(err, ErrCode) {
		t.Fatalf("bad code: %v", err)
	}
}

// fakeTracker keeps the ports announced under each info hash on loopback.
func fakeTracker(t *testing.T) (string, func(hash [20]byte) []int) {
	t.Helper()
	var mu sync.Mutex
	ports := map[string][]int{}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		q := r.URL.Query()
		port, err := strconv.Atoi(q.Get("port"))
		if err != nil {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		hash := q.Get("info_hash")
		mu.Lock()
		if !slices.Contains(ports[hash], port) {
			ports[hash] = append(ports[hash], port)
		}
		var peers []byte
		for _, p := range ports[hash] {
			peers = binary.BigEndian.AppendUint16(append(peers, 127, 0, 0, 1), uint16(p))
		}
		mu.Unlock()
		_, _ = fmt.Fprintf(w, "d8:intervali60e5:peers%d:%se", len(peers), peers)
	}))
	t.Cleanup(server.Close)
	return server.URL + "/announce", func(hash [20]byte) []int {
		mu.Lock()
		defer mu.Unlock()
		return slices.Clone(ports[string(hash[:])])
	}
}

func TestFindAddressThroughTracker(t *testing.T) {
	tracker, announced := fakeTracker(t)
	a := startNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir())
	if err := a.SetDiscoverable(Direct, "Anna  Smith", []string{tracker}, "", ""); err != nil {
		t.Fatal(err)
	}
	// Under the key of the whole code, never under that of the short one.
	key, err := discovery.DeriveAddressKey("anna smith", searchCode(a.Fingerprint))
	if err != nil {
		t.Fatal(err)
	}
	short, err := discovery.DeriveRendezvousKey("anna smith", searchCode(a.Fingerprint)[:8])
	if err != nil {
		t.Fatal(err)
	}
	deadline := time.Now().Add(5 * time.Second)
	for !slices.Contains(announced(key), a.port) {
		if time.Now().After(deadline) {
			t.Fatal("the device was not announced")
		}
		time.Sleep(20 * time.Millisecond)
	}
	if got := announced(short); len(got) != 0 {
		t.Fatalf("announced under the short code: %v", got)
	}
	if _, err := b.FindAddress(Direct, []string{tracker}, "anna smith", searchCode(a.Fingerprint)[:8], "", "", 2); !errors.Is(err, ErrCode) {
		t.Fatalf("a short code was searched: %v", err)
	}
	found, err := b.FindAddress(Direct, []string{tracker}, " anna SMITH ", strings.ToUpper(a.SearchCode()), "", "", 1)
	if err != nil || found != a.Fingerprint {
		t.Fatalf("FindAddress: %q, %v", found, err)
	}
	a.expect(t, "request", request(b.Fingerprint, "open"))
	if b.state(a.Fingerprint) != StateOnline {
		t.Fatal("the searcher has no session")
	}
}

// The searcher tells its addresses while it is only a request, when they are
// not taken; the accepted contact must still learn them, or it can never dial
// the searcher after a restart.
func TestAcceptedSearcherIsReachable(t *testing.T) {
	tracker, announced := fakeTracker(t)
	a := startNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir())
	if err := b.SetLocalEndpoints([]string{testLAN}); err != nil {
		t.Fatal(err)
	}
	// As in the application, where each side has an address of its own.
	if err := a.SetLocalEndpoints([]string{otherLAN}); err != nil {
		t.Fatal(err)
	}
	if err := a.SetDiscoverable(Direct, "anna", []string{tracker}, "", ""); err != nil {
		t.Fatal(err)
	}
	key, err := discovery.DeriveAddressKey("anna", searchCode(a.Fingerprint))
	if err != nil {
		t.Fatal(err)
	}
	deadline := time.Now().Add(5 * time.Second)
	for !slices.Contains(announced(key), a.port) {
		if time.Now().After(deadline) {
			t.Fatal("the device was not announced")
		}
		time.Sleep(20 * time.Millisecond)
	}
	if _, err := b.FindAddress(Direct, []string{tracker}, "anna", a.SearchCode(), "", "", 1); err != nil {
		t.Fatal(err)
	}
	a.expect(t, "request", request(b.Fingerprint, "open"))
	// The searcher's addresses come now, while it is a request, which takes none.
	time.Sleep(300 * time.Millisecond)
	if got := a.known(b.Fingerprint); slices.Contains(got, testLAN) {
		t.Fatalf("a request's addresses were kept: %v", got)
	}
	// Accepting it.
	if err := a.AllowPairing(b.Fingerprint); err != nil {
		t.Fatal(err)
	}
	deadline = time.Now().Add(5 * time.Second)
	for !slices.Contains(a.known(b.Fingerprint), testLAN) {
		if time.Now().After(deadline) {
			t.Fatalf("the searcher's addresses are unknown: %v", a.known(b.Fingerprint))
		}
		time.Sleep(20 * time.Millisecond)
	}
	if got := b.known(a.Fingerprint); len(got) == 0 {
		t.Fatal("the searcher forgot where it found the contact")
	}
}

// A request may say who it is, but that stays a statement: shown to the user
// as such, never taken as the profile of a contact, and dropped with the
// session.
func TestRequestStatesNameAndPicture(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	stranger := startNode(t, newSeed(t), t.TempDir())
	if err := stranger.SetProfile(Profile{Name: " Mom\u202e ", About: "hello", Avatar: testAvatar}); err != nil {
		t.Fatal(err)
	}
	if err := a.SetDiscoverable(Direct, "alice", noTracker, "", ""); err != nil {
		t.Fatal(err)
	}
	if _, err := reachCode(stranger, a, searchCode(a.Fingerprint)); err != nil {
		t.Fatal(err)
	}
	a.expect(t, "request", request(stranger.Fingerprint, "open"))
	if got := a.StatedProfile(stranger.Fingerprint); !got.empty() {
		t.Fatalf("stated before saying anything: %+v", got)
	}
	// The searcher saves what it found, which shares its profile.
	if err := stranger.SetContacts([]Contact{{Fingerprint: a.Fingerprint, Route: Direct}}); err != nil {
		t.Fatal(err)
	}
	a.expect(t, "stated", request(stranger.Fingerprint, "open"))
	got := a.StatedProfile(stranger.Fingerprint)
	if got.Name != "Mom" || got.About != "" || !bytes.Equal(got.Avatar, testAvatar) {
		t.Fatalf("stated %q %q %d", got.Name, got.About, len(got.Avatar))
	}
	if !a.PeerProfile(stranger.Fingerprint).empty() {
		t.Fatal("a statement became a profile")
	}
	// More statements than a request may make are ignored.
	toA := stranger.sessionOf(a.Fingerprint)
	for _, name := range []string{"Dad", "Bank", "Police"} {
		toA.raw(t, map[string]any{"type": "profile_avatar_share", "nickname": name})
	}
	time.Sleep(300 * time.Millisecond)
	if got := a.StatedProfile(stranger.Fingerprint).Name; got != "Dad" {
		t.Fatalf("stated name %q", got)
	}
	// Accepted, the stranger is a contact whose profile comes the usual way.
	if err := a.SetContacts([]Contact{{Fingerprint: stranger.Fingerprint, Route: Direct}}); err != nil {
		t.Fatal(err)
	}
	a.expect(t, "profile", kind(KindProfile))
	if got := a.PeerProfile(stranger.Fingerprint); got.Name != "Mom" || got.About != "hello" {
		t.Fatalf("profile %+v", got)
	}
	if got := a.StatedProfile(stranger.Fingerprint); !got.empty() {
		t.Fatalf("a contact still states: %+v", got)
	}
}
