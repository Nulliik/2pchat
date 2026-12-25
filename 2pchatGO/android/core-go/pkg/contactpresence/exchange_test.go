package contactpresence

import (
	"context"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"twopchat/core/pkg/crypto"
)

func testIdentity(t *testing.T) *crypto.IdentityKeyPair {
	t.Helper()
	identity, err := crypto.GenerateIdentityKeyPair()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(identity.Zeroize)
	return identity
}

func testExchange(t *testing.T, ctx context.Context, sender, recipient *crypto.IdentityKeyPair, scope, board, local string) *Exchange {
	t.Helper()
	e, err := NewExchange(ctx, sender, recipient.Public, scope, board, local, (&net.Dialer{}).DialContext)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(e.Close)
	return e
}

func TestLookupRequiresCurrentChallengeAfterRestart(t *testing.T) {
	server := httptest.NewServer(NewBoard(4))
	t.Cleanup(server.Close)
	board := strings.TrimPrefix(server.URL, "http://")
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	alice, bob := testIdentity(t), testIdentity(t)
	a := testExchange(t, ctx, alice, bob, "yggdrasil", board, "[200::a]:41001")
	b := testExchange(t, ctx, bob, alice, "yggdrasil", board, "[200::b]:41002")
	lookup := func(e *Exchange, want string) {
		t.Helper()
		if got, err := e.Lookup(ctx); got != want || err != nil {
			t.Fatalf("lookup returned %q, %v, want %q", got, err, want)
		}
	}
	lookup(a, "")
	lookup(b, "")
	lookup(a, b.address)
	restarted := testExchange(t, ctx, alice, bob, "yggdrasil", board, "[200::c]:41003")
	lookup(restarted, "") // The board still has the prior, unexpired response.
	lookup(b, restarted.address)
	lookup(restarted, b.address)
	lookup(b, restarted.address)
}

func TestRecordScopeAndFreshness(t *testing.T) {
	alice, bob, stranger := testIdentity(t), testIdentity(t), testIdentity(t)
	ctx := context.Background()
	const board = "127.0.0.1:60000"
	a := testExchange(t, ctx, alice, bob, "yggdrasil", board, "[200::a]:41001")
	b := testExchange(t, ctx, bob, alice, "yggdrasil", board, "[200::b]:41002")
	otherRoute := testExchange(t, ctx, bob, alice, "tor", board, b.address)
	otherBoard := testExchange(t, ctx, bob, alice, "yggdrasil", "127.0.0.1:60001", b.address)
	otherPair := testExchange(t, ctx, stranger, alice, "yggdrasil", board, b.address)
	now := time.Now().Truncate(time.Second)
	value := record{address: a.address, ask: a.ask, answer: b.ask}
	wire, err := a.outgoing.seal(value, now)
	if err != nil {
		t.Fatal(err)
	}
	if got, err := b.incoming.open(wire, now); got != value || err != nil {
		t.Fatalf("open returned %+v, %v", got, err)
	}
	for _, incoming := range []*slot{&a.incoming, &otherRoute.incoming, &otherBoard.incoming, &otherPair.incoming} {
		if _, err := incoming.open(wire, now); err == nil {
			t.Fatal("accepted ciphertext for a different mailbox")
		}
	}
	for _, outside := range []time.Time{now.Add(maxAge), now.Add(-maxClockLead - time.Second)} {
		if _, err := b.incoming.open(wire, outside); err == nil {
			t.Fatal("accepted ciphertext outside the time window")
		}
	}
	wire[len(wire)-1] ^= 1
	if _, err := b.incoming.open(wire, now); err == nil {
		t.Fatal("accepted modified ciphertext")
	}
	if _, err := NewExchange(ctx, alice, new(crypto.X25519PublicKey), "yggdrasil", board, a.address, nil); err == nil {
		t.Fatal("accepted an all-zero peer key")
	}
}

func TestLookupRejectsRedirectAndCancelsBlockedDial(t *testing.T) {
	alice, bob := testIdentity(t), testIdentity(t)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/redirected" {
			t.Error("the client followed the redirect")
		}
		http.Redirect(w, r, "/redirected", http.StatusTemporaryRedirect)
	}))
	t.Cleanup(server.Close)
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	board := strings.TrimPrefix(server.URL, "http://")
	e := testExchange(t, ctx, alice, bob, "yggdrasil", board, "[200::a]:41001")
	if _, err := e.Lookup(ctx); err == nil {
		t.Fatal("accepted redirect")
	}
	blocked, cancelled := make(chan struct{}), make(chan struct{})
	e, err := NewExchange(ctx, alice, bob.Public, "yggdrasil", board, e.address, func(dialCtx context.Context, _, _ string) (net.Conn, error) {
		close(blocked)
		<-dialCtx.Done()
		close(cancelled)
		return nil, dialCtx.Err()
	})
	if err != nil {
		t.Fatal(err)
	}
	defer e.Close()
	done := make(chan struct{})
	go func() {
		defer close(done)
		_, _ = e.Lookup(ctx)
	}()
	select {
	case <-blocked:
	case <-time.After(time.Second):
		t.Fatal("lookup did not dial")
	}
	cancel()
	for _, waiting := range []<-chan struct{}{done, cancelled} {
		select {
		case <-waiting:
		case <-time.After(time.Second):
			t.Fatal("stopping lookup did not cancel its dial")
		}
	}
}
