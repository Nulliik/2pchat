package session

import (
	"errors"
	"fmt"
	"net"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"twopchat/core/pkg/crypto"
	"twopchat/core/pkg/transport"
)

// sessionPair connects two sessions through a local proxy that can stop
// forwarding without closing either socket, like a half-open NAT mapping.
type sessionPair struct {
	alice, bob *Session
	frozen     atomic.Bool
}

func newSessionPair(t *testing.T, aliceOpts, bobOpts []SessionOption) *sessionPair {
	t.Helper()
	aliceID, _ := crypto.GenerateIdentityKeyPair()
	bobID, _ := crypto.GenerateIdentityKeyPair()
	alicePriv, alicePub, _ := crypto.GenerateX25519Keypair()
	bobPriv, bobPub, _ := crypto.GenerateX25519Keypair()

	bobListener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	proxy, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = bobListener.Close(); _ = proxy.Close() })
	pair := &sessionPair{}

	go func() {
		in, err := proxy.Accept()
		if err != nil {
			return
		}
		out, err := net.Dial("tcp", bobListener.Addr().String())
		if err != nil {
			_ = in.Close()
			return
		}
		pipe := func(dst, src net.Conn) {
			buf := make([]byte, 32*1024)
			for {
				n, err := src.Read(buf)
				if err != nil {
					_ = dst.Close()
					return
				}
				if pair.frozen.Load() {
					continue // drop bytes, keep both sockets open
				}
				if _, err := dst.Write(buf[:n]); err != nil {
					return
				}
			}
		}
		go pipe(out, in)
		go pipe(in, out)
	}()

	var wg sync.WaitGroup
	var bobErr error
	wg.Add(1)
	go func() {
		defer wg.Done()
		conn, err := bobListener.Accept()
		if err != nil {
			bobErr = err
			return
		}
		pair.bob, bobErr = NewSession(conn, false, bobID, bobPriv, bobPub, "", 5*time.Second, bobOpts...)
	}()
	conn, err := net.Dial("tcp", proxy.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	pair.alice, err = NewSession(conn, true, aliceID, alicePriv, alicePub,
		crypto.Fingerprint(bobID.Public.Bytes()), 5*time.Second, aliceOpts...)
	if err != nil {
		t.Fatal(err)
	}
	wg.Wait()
	if bobErr != nil {
		t.Fatal(bobErr)
	}
	t.Cleanup(func() { _ = pair.alice.Close(); _ = pair.bob.Close() })
	return pair
}

func chatBodies(t *testing.T, ch <-chan map[string]any, want int) []string {
	t.Helper()
	var got []string
	deadline := time.After(10 * time.Second)
	for len(got) < want {
		select {
		case msg, ok := <-ch:
			if !ok {
				return got
			}
			if msg["type"] == string(TypeChat) {
				got = append(got, msg["body"].(string))
			}
		case <-deadline:
			return got
		}
	}
	return got
}

// Regression for R6 in plan 012: a consumer slower than the channel capacity
// used to lose acknowledged messages.
func TestSlowConsumerLosesNoAcknowledgedMessages(t *testing.T) {
	pair := newSessionPair(t, nil, nil)
	const total = 3 * MessageQueueCapacity
	for i := range total {
		if _, err := pair.alice.SendChat(fmt.Sprintf("m%d", i), "alice"); err != nil {
			t.Fatalf("send %d: %v", i, err)
		}
	}
	got := chatBodies(t, pair.bob.Messages(), total)
	if len(got) != total {
		t.Fatalf("received %d of %d acknowledged messages", len(got), total)
	}
	for i, body := range got {
		if body != fmt.Sprintf("m%d", i) {
			t.Fatalf("message %d = %q, order broken", i, body)
		}
	}
}

func TestInboxOverflowClosesWithoutAcknowledging(t *testing.T) {
	pair := newSessionPair(t, nil, nil)
	pair.bob.inbox.mu.Lock()
	pair.bob.inbox.limit = 4
	pair.bob.inbox.mu.Unlock()

	acked := 0
	for i := range MessageQueueCapacity + 64 {
		if _, err := pair.alice.SendChat(fmt.Sprintf("m%d", i), "alice"); err != nil {
			break
		}
		acked++
	}
	if acked >= MessageQueueCapacity+64 {
		t.Fatal("overflow did not stop the sender")
	}
	var bodies int
	var reason string
	for msg := range pair.bob.Messages() {
		switch msg["type"] {
		case string(TypeChat):
			bodies++
		case string(TypeStatus):
			reason, _ = msg["reason"].(string)
		}
	}
	if bodies != acked {
		t.Fatalf("receiver holds %d messages, sender saw %d ACKs", bodies, acked)
	}
	if reason != errInboxOverflow {
		t.Fatalf("offline reason = %q, want %q", reason, errInboxOverflow)
	}
}

func TestKeepaliveClosesHalfOpenSession(t *testing.T) {
	keep := []SessionOption{WithKeepalive(100*time.Millisecond, 500*time.Millisecond)}
	pair := newSessionPair(t, keep, nil)
	pair.frozen.Store(true)
	start := time.Now()
	var reason string
	for msg := range pair.alice.Messages() {
		if msg["type"] == string(TypeStatus) {
			reason, _ = msg["reason"].(string)
		}
	}
	if elapsed := time.Since(start); elapsed > 3*time.Second {
		t.Fatalf("half-open session stayed online for %v", elapsed)
	}
	if pair.alice.IsOnline() {
		t.Fatal("session still online")
	}
	if reason == "" {
		t.Fatal("missing offline reason")
	}
}

func TestKeepaliveHoldsIdleSessionOpen(t *testing.T) {
	keep := []SessionOption{WithKeepalive(100*time.Millisecond, 500*time.Millisecond)}
	pair := newSessionPair(t, keep, keep)
	go func() {
		for range pair.bob.Messages() {
		}
	}()
	go func() {
		for range pair.alice.Messages() {
		}
	}()
	time.Sleep(1500 * time.Millisecond)
	if !pair.alice.IsOnline() || !pair.bob.IsOnline() {
		t.Fatal("idle session with live peer was closed")
	}
}

func TestClosedConsumerReleasesBacklogAfterGrace(t *testing.T) {
	s := &Session{
		messageQueue: make(chan map[string]any),
		closeChan:    make(chan struct{}),
		inbox:        newInbox(),
	}
	done := make(chan struct{})
	go func() { s.forward(); close(done) }()
	s.inbox.push(map[string]any{"type": "chat"})
	close(s.closeChan)
	s.inbox.finish(nil)
	select {
	case <-done:
		t.Fatal("backlog dropped before the grace period")
	case <-time.After(100 * time.Millisecond):
	}
	if _, ok := <-s.messageQueue; !ok {
		t.Fatal("held message was not delivered to a late consumer")
	}
	select {
	case <-done:
	case <-time.After(time.Second):
		t.Fatal("forwarder did not finish")
	}
}

// Ported from the removed PeerActor tests: an oversized frame must fail before
// the sending chain advances, and must not close the session.
func TestOversizedFrameRejectedBeforeRatchetAdvance(t *testing.T) {
	pair := newSessionPair(t, nil, nil)
	go func() {
		for range pair.bob.Messages() {
		}
	}()
	if _, err := pair.alice.SendReliableBinary(make([]byte, transport.MaxFrameSize)); !errors.Is(err, ErrPayloadTooLarge) {
		t.Fatalf("oversized binary error = %v, want ErrPayloadTooLarge", err)
	}
	if !pair.alice.IsOnline() {
		t.Fatal("rejected payload closed the session")
	}
	if _, err := pair.alice.SendChat("after oversized frame", "alice"); err != nil {
		t.Fatalf("session unusable after rejected frame: %v", err)
	}
}

// Nothing between the two ends stores bytes: while both write, each must still
// read, and acknowledgements must not wait for the reader.
func TestBothSidesMaySendAtOnce(t *testing.T) {
	aliceID, _ := crypto.GenerateIdentityKeyPair()
	bobID, _ := crypto.GenerateIdentityKeyPair()
	ca, cb := net.Pipe()
	made := make(chan *Session, 1)
	go func() {
		priv, pub, _ := crypto.GenerateX25519Keypair()
		s, err := NewSession(cb, false, bobID, priv, pub, "", 5*time.Second)
		if err != nil {
			t.Error(err)
		}
		made <- s
	}()
	priv, pub, _ := crypto.GenerateX25519Keypair()
	alice, err := NewSession(ca, true, aliceID, priv, pub, "", 5*time.Second)
	if err != nil {
		t.Fatal(err)
	}
	bob := <-made
	defer func() { _, _ = alice.Close(), bob.Close() }()
	var wg sync.WaitGroup
	for _, s := range []*Session{alice, bob} {
		go func() {
			for range s.Messages() {
			}
		}()
		for i := range 4 {
			wg.Go(func() {
				id := make([]byte, transport.FileIDSize)
				id[0] = byte(i + 1)
				if _, err := s.SendReliableFileChunk(id, uint32(i), make([]byte, 256<<10)); err != nil {
					t.Error(err)
				}
			})
		}
	}
	done := make(chan struct{})
	go func() { wg.Wait(); close(done) }()
	select {
	case <-done:
	case <-time.After(10 * time.Second):
		t.Fatal("both sides wait for each other")
	}
}

// A slow link is not a dead one: with patience nothing is sent twice.
func TestPatienceDoesNotRepeatFrames(t *testing.T) {
	p := newSessionPair(t, []SessionOption{WithPatience()}, nil)
	p.alice.SetAckTimeout(150 * time.Millisecond)
	stop := make(chan struct{})
	defer close(stop)
	// Bytes of the peer keep arriving, its acknowledgement does not.
	go func() {
		for {
			select {
			case <-stop:
				return
			case <-time.After(20 * time.Millisecond):
				_ = p.bob.sendAck("other")
			}
		}
	}()
	acked := make(chan error, 1)
	go func() {
		_, err := p.alice.sendReliablePlaintext("held", []byte(`{"type":"ack","ack_id":"nothing"}`))
		acked <- err
	}()
	time.Sleep(time.Second)
	before := atomic.LoadUint64(&p.bob.receivedCount)
	if before != 1 {
		t.Fatalf("sent %d times", before)
	}
	_ = p.bob.sendAck("held")
	if err := <-acked; err != nil {
		t.Fatal(err)
	}
}
