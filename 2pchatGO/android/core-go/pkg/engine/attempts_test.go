package engine

import (
	"context"
	"net"
	"strconv"
	"testing"
	"time"
)

func (n *node) outcome(peer, endpoint string) string {
	for _, a := range n.Attempts(peer) {
		if a.Endpoint == endpoint {
			return a.State
		}
	}
	return ""
}

func closedEndpoint(t *testing.T) string {
	t.Helper()
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = l.Close() }()
	return l.Addr().String()
}

func TestAttemptsNameEachOutcome(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir())
	if err := b.AllowPairing(a.Fingerprint); err != nil {
		t.Fatal(err)
	}
	start := time.Now().UnixMilli()

	closed := closedEndpoint(t)
	if a.Connect(t.Context(), b.Fingerprint, Direct, closed) == nil {
		t.Fatal("connected to a closed port")
	}
	if got := a.outcome(b.Fingerprint, closed); got != AttemptRefused {
		t.Fatal("closed port:", got)
	}

	other := startNode(t, newSeed(t), t.TempDir())
	if a.Connect(t.Context(), b.Fingerprint, Direct, other.endpoint()) == nil {
		t.Fatal("connected to another identity")
	}
	if got := a.outcome(b.Fingerprint, other.endpoint()); got != AttemptRejected {
		t.Fatal("another identity:", got)
	}

	if err := a.Connect(t.Context(), b.Fingerprint, Direct, b.endpoint()); err != nil {
		t.Fatal(err)
	}
	attempts := a.Attempts(b.Fingerprint)
	if len(attempts) != 3 || attempts[0].Endpoint != b.endpoint() || attempts[0].State != AttemptConnected {
		t.Fatal("newest first:", attempts)
	}
	for _, attempt := range attempts {
		if attempt.Route != Direct || attempt.At < start || attempt.At > time.Now().UnixMilli() {
			t.Fatal(attempt)
		}
	}
	if got := b.Attempts(a.Fingerprint); len(got) != 0 {
		t.Fatal("an inbound session is no attempt:", got)
	}
}

func TestAttemptThroughAProxyIsNotRefusedByThePeer(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir())
	if _, err := a.StartRoute(Onion, closedEndpoint(t)); err != nil {
		t.Fatal(err)
	}
	onion := testOnion(t, "41000")
	if a.Connect(t.Context(), b.Fingerprint, Onion, onion) == nil {
		t.Fatal("connected without a proxy")
	}
	if got := a.outcome(b.Fingerprint, onion); got != AttemptUnreachable {
		t.Fatal(got)
	}
}

func TestDialOutcomeTellsSilenceFromAStop(t *testing.T) {
	stopped, cancel := context.WithCancel(t.Context())
	cancel()
	if got := dialOutcome(stopped, context.Canceled, false); got != AttemptStopped {
		t.Fatal(got)
	}
	if got := dialOutcome(t.Context(), &net.OpError{Op: "dial", Err: context.DeadlineExceeded}, true); got != AttemptSilent {
		t.Fatal(got)
	}
	if got := dialOutcome(t.Context(), wsaRefused, false); got != AttemptRefused {
		t.Fatal(got)
	}
}

func TestAttemptsAreBoundedAndForgotten(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	peer := startNode(t, newSeed(t), t.TempDir()).Fingerprint
	if err := a.SetContacts([]Contact{{Fingerprint: peer, Route: Direct}}); err != nil {
		t.Fatal(err)
	}
	for port := range maxAttempts + 5 {
		a.attemptBegins(peer, Direct, "192.0.2.1:"+strconv.Itoa(port+1))
	}
	a.attemptBegins(peer, Direct, "192.0.2.1:20")
	attempts := a.Attempts(peer)
	if len(attempts) != maxAttempts || attempts[0].Endpoint != "192.0.2.1:20" {
		t.Fatal(len(attempts), attempts[0])
	}
	if err := a.SetContacts(nil); err != nil {
		t.Fatal(err)
	}
	if got := a.Attempts(peer); len(got) != 0 {
		t.Fatal("kept for a removed contact:", got)
	}
}
