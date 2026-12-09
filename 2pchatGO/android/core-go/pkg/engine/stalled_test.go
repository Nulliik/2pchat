package engine

import (
	"net"
	"sync/atomic"
	"testing"
	"time"
)

// holdingLink forwards to target and, while held, stops carrying bytes in both
// directions without closing anything: a peer that went to sleep or behind a
// gap of the overlay.
type holdingLink struct {
	address string
	held    atomic.Bool
}

func newHoldingLink(t *testing.T, target string) *holdingLink {
	t.Helper()
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = l.Close() })
	k := &holdingLink{address: l.Addr().String()}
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
			pump := func(dst, src net.Conn) {
				defer func() { _, _ = dst.Close(), src.Close() }()
				buf := make([]byte, 4096)
				for {
					for k.held.Load() {
						time.Sleep(5 * time.Millisecond)
					}
					n, err := src.Read(buf)
					for k.held.Load() {
						time.Sleep(5 * time.Millisecond)
					}
					if _, werr := dst.Write(buf[:n]); err != nil || werr != nil {
						return
					}
				}
			}
			go pump(r, c)
			go pump(c, r)
		}
	}()
	return k
}

func TestSilentPeerIsReportedStalledUntilItAnswers(t *testing.T) {
	quiet := func(c *Config) {
		c.Keepalive = func(Route) (time.Duration, time.Duration) { return 0, 0 }
	}
	a := startNode(t, newSeed(t), t.TempDir(), quiet)
	b := startNode(t, newSeed(t), t.TempDir(), quiet)
	k := newHoldingLink(t, b.endpoint())
	pairOver(t, a, b, k.address)
	s := a.sessionWith(b.Fingerprint)
	if s == nil {
		t.Fatal("no session")
	}
	// Three attempts of 1, 1.5 and 2.25 s: time to see the stall and the
	// recovery before the session gives up.
	s.SetAckTimeout(time.Second)
	time.Sleep(200 * time.Millisecond) // the profiles of the new session
	if s.Stalled() {
		t.Fatal("stalled before anything was held")
	}

	k.held.Store(true)
	sent := make(chan error, 1)
	go func() { sent <- a.SendMessage(b.Fingerprint, Message{ID: fileMsg, Text: "hi"}) }()
	stalled := a.expect(t, "stalled presence", func(e Event) bool {
		return e.Kind == KindPresence && e.Peer == b.Fingerprint && e.Stalled
	})
	if stalled.State != StateOnline {
		t.Fatalf("state %q while stalled", stalled.State)
	}
	statuses, _ := a.Snapshot()
	if len(statuses) != 1 || !statuses[0].Stalled {
		t.Fatalf("snapshot %+v", statuses)
	}

	k.held.Store(false)
	a.expect(t, "recovered presence", func(e Event) bool {
		return e.Kind == KindPresence && e.Peer == b.Fingerprint && !e.Stalled && e.State == StateOnline
	})
	if err := <-sent; err != nil {
		t.Fatalf("send after recovery: %v", err)
	}
	if a.sessionWith(b.Fingerprint) != s {
		t.Fatal("the session was replaced")
	}
}
