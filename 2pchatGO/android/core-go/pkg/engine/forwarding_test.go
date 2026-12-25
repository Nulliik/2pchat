package engine

import (
	"context"
	"testing"
	"time"
)

func forwarding(state string) func(Event) bool {
	return func(e Event) bool { return e.Kind == KindForwarding && e.State == state }
}

func TestForwardingWishReachesContact(t *testing.T) {
	a, b := pair(t)
	if err := a.SetForwarding(b.Fingerprint, true); err != nil {
		t.Fatal(err)
	}
	b.expect(t, "restricted", forwarding("restricted"))
	if err := a.SetForwarding(b.Fingerprint, false); err != nil {
		t.Fatal(err)
	}
	b.expect(t, "allowed", forwarding("allowed"))
	if err := a.SetForwarding(a.Fingerprint, true); err == nil {
		t.Fatal("a wish for a stranger was kept")
	}
	// A flood is cut off.
	raw := b.sessionOf(a.Fingerprint)
	for i := range maxForwardFrames + 20 {
		raw.raw(t, map[string]any{"type": "forwarding_state", "enabled": i%2 == 0})
	}
	raw.raw(t, map[string]any{"type": "forwarding_state", "enabled": "yes"})
	if err := b.SendMessage(a.Fingerprint, Message{ID: fileMsg, Text: "after"}); err != nil {
		t.Fatal(err)
	}
	seen := 0
	a.expect(t, "after", func(e Event) bool {
		if e.Kind == KindForwarding {
			seen++
		}
		return e.Kind == KindMessage && e.Text == "after"
	})
	if seen != maxForwardFrames {
		t.Fatalf("%d changes, expected %d", seen, maxForwardFrames)
	}
}

func TestForwardingWishIsRepeatedAndNeedsContact(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir())
	// Set before the session: sent when it opens.
	if err := a.SetContacts([]Contact{{Fingerprint: b.Fingerprint, Route: Direct}}); err != nil {
		t.Fatal(err)
	}
	if err := a.SetForwarding(b.Fingerprint, true); err != nil {
		t.Fatal(err)
	}
	if err := b.SetContacts([]Contact{{Fingerprint: a.Fingerprint, Route: Direct}}); err != nil {
		t.Fatal(err)
	}
	if err := b.Connect(context.Background(), a.Fingerprint, Direct, a.endpoint()); err != nil {
		t.Fatal(err)
	}
	b.expect(t, "restricted", forwarding("restricted"))

	c := startNode(t, newSeed(t), t.TempDir())
	if err := a.AllowPairing(c.Fingerprint); err != nil {
		t.Fatal(err)
	}
	if err := c.Connect(context.Background(), a.Fingerprint, Direct, a.endpoint()); err != nil {
		t.Fatal(err)
	}
	a.expect(t, "online", presence(c.Fingerprint, StateOnline))
	c.sessionOf(a.Fingerprint).raw(t, map[string]any{"type": "forwarding_state", "enabled": true})
	time.Sleep(300 * time.Millisecond)
	a.mu.Lock()
	frames := a.peers[c.Fingerprint].forwardFrames
	a.mu.Unlock()
	if frames != 0 {
		t.Fatal("accepted from a peer that is not a contact")
	}
}
