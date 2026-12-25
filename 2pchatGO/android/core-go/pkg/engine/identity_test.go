package engine

import (
	"bytes"
	"context"
	"crypto/ed25519"
	"encoding/base64"
	"encoding/json"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"sync/atomic"
	"testing"
	"time"

	"twopchat/core/pkg/crypto"
	"twopchat/core/pkg/protocol"
	"twopchat/core/pkg/session"
	"twopchat/core/pkg/transport"
)

func (n *node) verifyKey() ed25519.PublicKey { return n.identity.Verify }

func (n *node) knowsKeyOf(other *node) bool {
	return bytes.Equal(n.SigningKey(other.Fingerprint), other.verifyKey())
}

// flags returns what n thinks the peer runs, and the key it named.
func (n *node) flags(peer string) (engine, kotlin, introduced bool, claimed ed25519.PublicKey) {
	n.mu.Lock()
	defer n.mu.Unlock()
	if p := n.peers[peer]; p != nil {
		return p.engine, p.kotlin, p.introduced, p.claimed
	}
	return
}

func TestContactsLearnSigningKeys(t *testing.T) {
	a, b := groupNode(t, newSeed(t), t.TempDir()), groupNode(t, newSeed(t), t.TempDir())
	befriend(t, a, b)
	waitBothOnline(t, a, b)
	until(t, 5*time.Second, "keys", func() bool { return a.knowsKeyOf(b) && b.knowsKeyOf(a) })
	for _, n := range []*node{a, b} {
		other := a
		if n == a {
			other = b
		}
		if engine, kotlin, introduced, _ := n.flags(other.Fingerprint); !engine || kotlin || !introduced {
			t.Fatalf("engine %v, Kotlin %v, introduced %v", engine, kotlin, introduced)
		}
	}

	// It is there after a restart, before any session.
	a.Close()
	again := groupNode(t, a.seed, a.dir)
	if again.SigningKey(b.Fingerprint) != nil {
		t.Fatal("key of a peer that is not a contact yet")
	}
	if err := again.SetContacts([]Contact{{Fingerprint: b.Fingerprint, Route: Direct}}); err != nil {
		t.Fatal(err)
	}
	if !again.knowsKeyOf(b) {
		t.Fatal("key after a restart")
	}
	// Returned keys are copies.
	again.SigningKey(b.Fingerprint)[0] ^= 1
	if !again.knowsKeyOf(b) {
		t.Fatal("the kept key was changed from outside")
	}

	// The disk does not say who it is.
	data, err := os.ReadFile(filepath.Join(again.dir, signingFile))
	if err != nil || len(data) == 0 || bytes.Contains(data, []byte(b.Fingerprint)) || bytes.Contains(data, []byte(base64.StdEncoding.EncodeToString(b.verifyKey()))) {
		t.Fatalf("%s %v", data, err)
	}

	// A removed contact is forgotten on disk too.
	if err := again.SetContacts(nil); err != nil {
		t.Fatal(err)
	}
	again.Close()
	again = groupNode(t, a.seed, a.dir)
	_ = again.SetContacts([]Contact{{Fingerprint: b.Fingerprint, Route: Direct}})
	if again.SigningKey(b.Fingerprint) != nil {
		t.Fatal("a removed contact is remembered")
	}
}

// A peer that is paired but not saved leaves no key; saved later, it does.
func TestOnlyContactsAreKept(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir())
	if err := a.AllowPairing(b.Fingerprint); err != nil {
		t.Fatal(err)
	}
	if err := b.Connect(context.Background(), a.Fingerprint, Direct, a.endpoint()); err != nil {
		t.Fatal(err)
	}
	until(t, 5*time.Second, "claim", func() bool { _, _, _, claimed := a.flags(b.Fingerprint); return claimed != nil })
	if _, err := os.Stat(filepath.Join(a.dir, signingFile)); err == nil || a.SigningKey(b.Fingerprint) != nil {
		t.Fatal("key of a peer that is not a contact")
	}
	if err := a.SetContacts([]Contact{{Fingerprint: b.Fingerprint, Route: Direct}}); err != nil {
		t.Fatal(err)
	}
	if !a.knowsKeyOf(b) {
		t.Fatal("key of a new contact")
	}
	// Without the key of the groups nothing can be sealed, so nothing is written.
	if _, err := os.Stat(filepath.Join(a.dir, signingFile)); err == nil {
		t.Fatal("kept on the disk")
	}
}

// A peer does not get another signing key, whatever it says.
func TestSigningKeyDoesNotChange(t *testing.T) {
	seedA, seedB := newSeed(t), newSeed(t)
	idB, err := crypto.IdentityKeyPairFromSeed(seedB)
	if err != nil {
		t.Fatal(err)
	}
	other, _, err := ed25519.GenerateKey(nil)
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	stored, _ := json.Marshal(map[string]string{idB.Fingerprint(): base64.StdEncoding.EncodeToString(other)})
	// As an earlier version left it, not sealed.
	if err := os.WriteFile(filepath.Join(dir, signingBefore), stored, 0o600); err != nil {
		t.Fatal(err)
	}
	a, b := groupNode(t, seedA, dir), groupNode(t, seedB, t.TempDir())
	if _, err := os.Stat(filepath.Join(dir, signingBefore)); err == nil {
		t.Fatal("the open file is still there")
	}
	befriend(t, a, b)
	if !bytes.Equal(a.SigningKey(b.Fingerprint), other) {
		t.Fatal("stored key")
	}
	waitBothOnline(t, a, b)
	until(t, 5*time.Second, "claim", func() bool { _, _, _, claimed := a.flags(b.Fingerprint); return claimed != nil })
	if a.SigningKey(b.Fingerprint) != nil {
		t.Fatal("a key that the session contradicts")
	}
	// What an open file says later does not count any more.
	mine, _ := json.Marshal(map[string]string{idB.Fingerprint(): base64.StdEncoding.EncodeToString(b.verifyKey())})
	if err := os.WriteFile(filepath.Join(dir, signingBefore), mine, 0o600); err != nil {
		t.Fatal(err)
	}
	a.Close()
	a = groupNode(t, seedA, dir)
	_ = a.SetContacts([]Contact{{Fingerprint: b.Fingerprint, Route: Direct}})
	a.mu.Lock()
	kept := a.signing[b.Fingerprint]
	a.mu.Unlock()
	if !bytes.Equal(kept, other) {
		t.Fatal("the stored key was replaced")
	}
}

func TestFirstClaimOfASessionStands(t *testing.T) {
	a, b := pair(t)
	until(t, 5*time.Second, "keys", func() bool { return a.knowsKeyOf(b) })
	other, _, _ := ed25519.GenerateKey(nil)
	for _, key := range []string{base64.StdEncoding.EncodeToString(other), "", "AAAA", "!", base64.RawStdEncoding.EncodeToString(b.verifyKey())} {
		b.sessionOf(a.Fingerprint).raw(t, map[string]any{"type": "identity_info", "engine": 2, "signing_key": key})
	}
	// The frames were handled when a later one is.
	b.sessionOf(a.Fingerprint).raw(t, map[string]any{"type": "typing_state", "is_typing": true})
	a.expect(t, "typing", func(ev Event) bool { return ev.Kind == KindTyping && ev.Typing })
	if !a.knowsKeyOf(b) {
		t.Fatal("a later claim counted")
	}
}

// A key that did not sign the handshake proves nothing: the peer may not have it.
func TestKeyOfAnotherIsNotKept(t *testing.T) {
	a, b := pair(t)
	stranger, _, _ := ed25519.GenerateKey(nil)
	a.mu.Lock()
	p := a.peers[b.Fingerprint]
	delete(a.signing, b.Fingerprint)
	p.claimed, p.proven = nil, false
	a.claimLocked(p, p.session, stranger)
	kept, proven := a.signing[b.Fingerprint], p.proven
	a.mu.Unlock()
	if kept != nil || proven || a.SigningKey(b.Fingerprint) != nil {
		t.Fatal("kept")
	}
}

// resigner sits between two peers and puts its own signing key into the first
// handshake frame, until it is told to be honest. It changes nothing else, so the
// session works.
func resigner(t *testing.T, target string, honest *atomic.Bool) (string, ed25519.PublicKey) {
	t.Helper()
	pub, priv, err := ed25519.GenerateKey(nil)
	if err != nil {
		t.Fatal(err)
	}
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = l.Close() })
	raw := func(text string) []byte { b, _ := base64.StdEncoding.DecodeString(text); return b }
	go func() {
		for {
			in, err := l.Accept()
			if err != nil {
				return
			}
			go func() {
				defer func() { _ = in.Close() }()
				frame, err := transport.ReadFrame(in, transport.MaxHandshakeSize)
				var h session.HandshakeJSON
				if err != nil || json.Unmarshal(frame, &h) != nil {
					return
				}
				out, err := net.Dial("tcp", target)
				if err != nil {
					return
				}
				defer func() { _ = out.Close() }()
				sign := func(parts ...[]byte) string {
					return base64.StdEncoding.EncodeToString(ed25519.Sign(priv, bytes.Join(parts, nil)))
				}
				h.VerifyPub = base64.StdEncoding.EncodeToString(pub)
				h.PrekeySignature = sign([]byte(crypto.SignedPrekeyContext), raw(h.SignedPrekeyPub))
				h.Signature = sign([]byte(crypto.X3DHHandshakeContext), []byte("init"), raw(h.IdentityPub), pub, raw(h.SignedPrekeyPub), raw(h.EphemeralPub))
				changed, _ := json.Marshal(h)
				if honest.Load() {
					changed = frame
				}
				if transport.WriteFrame(out, changed) != nil {
					return
				}
				done := make(chan struct{}, 2)
				pipe := func(dst, src net.Conn) {
					buf := make([]byte, 4096)
					for {
						n, err := src.Read(buf)
						if n > 0 {
							if _, err := dst.Write(buf[:n]); err != nil {
								break
							}
						}
						if err != nil {
							break
						}
					}
					done <- struct{}{}
				}
				go pipe(out, in)
				go pipe(in, out)
				<-done
			}()
		}
	}()
	return l.Addr().String(), pub
}

func TestReplacedHandshakeKeyIsNotBelieved(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir())
	var honest atomic.Bool
	address, attacker := resigner(t, a.endpoint(), &honest)
	for n, other := range map[*node]*node{a: b, b: a} {
		if err := n.SetContacts([]Contact{{Fingerprint: other.Fingerprint, Route: Direct}}); err != nil {
			t.Fatal(err)
		}
	}
	if err := b.Connect(context.Background(), a.Fingerprint, Direct, address); err != nil {
		t.Fatal(err)
	}
	a.expect(t, "online", presence(b.Fingerprint, StateOnline))
	until(t, 5*time.Second, "claim", func() bool { _, _, _, claimed := a.flags(b.Fingerprint); return claimed != nil })
	a.mu.Lock()
	s := a.peers[b.Fingerprint].session
	a.mu.Unlock()
	// The handshake alone names the key of the one in the middle. If this fails,
	// the handshake binds the key now and identity.go may become simpler.
	if !bytes.Equal(s.PeerVerifyKey(), attacker) {
		t.Fatal("the handshake key was not replaced")
	}
	if a.SigningKey(b.Fingerprint) != nil {
		t.Fatal("a replaced key was kept")
	}
	// Nothing spoils the next session without one in the middle.
	honest.Store(true)
	_ = s.Close()
	until(t, 5*time.Second, "key", func() bool { return a.knowsKeyOf(b) })
}

// The first version of the engine would take identity_info for a Kotlin client.
func TestFirstEngineIsNotIntroduced(t *testing.T) {
	a, b := pair(t)
	until(t, 5*time.Second, "keys", func() bool { return a.knowsKeyOf(b) })
	a.mu.Lock()
	p := a.peers[b.Fingerprint]
	s := p.session
	p.introduced, p.engine = false, false
	a.mu.Unlock()
	a.receiveHello(p, s, map[string]any{"engine": 1.0})
	if engine, _, introduced, _ := a.flags(b.Fingerprint); !engine || introduced {
		t.Fatal("introduced")
	}
	// A frame of an earlier session changes nothing.
	a.receiveHello(p, nil, map[string]any{"engine": 2.0})
	if _, _, introduced, _ := a.flags(b.Fingerprint); introduced {
		t.Fatal("introduced by another session")
	}
}

// Announced engines still ask before a file comes.
func TestIntroducedEnginesAskForFiles(t *testing.T) {
	a, b := pair(t)
	until(t, 5*time.Second, "keys", func() bool { return a.knowsKeyOf(b) && b.knowsKeyOf(a) })
	src, _ := writeFile(t, 1000)
	raw, err := a.PrepareFile(src, "x.bin", fileMsg)
	if err != nil {
		t.Fatal(err)
	}
	if err := a.SendFile(b.Fingerprint, raw); err != nil {
		t.Fatal(err)
	}
	if offer := b.expect(t, "offer", kind(KindFileOffer)); offer.State == "auto" {
		t.Fatal("accepted without asking")
	}
	time.Sleep(200 * time.Millisecond)
	if found := b.storeFiles(t); len(found) != 0 {
		t.Fatal(found)
	}
}

func TestGroupCapabilities(t *testing.T) {
	for _, groups := range [][2]bool{{false, false}, {true, false}, {true, true}} {
		a := startNode(t, newSeed(t), t.TempDir(), func(c *Config) { c.Groups = groups[0] })
		b := startNode(t, newSeed(t), t.TempDir(), func(c *Config) { c.Groups = groups[1] })
		befriend(t, a, b)
		waitBothOnline(t, a, b)
		both := groups[0] && groups[1]
		for n, other := range map[*node]*node{a: b, b: a} {
			negotiated := func() *protocol.NegotiatedSession {
				n.mu.Lock()
				defer n.mu.Unlock()
				if s := n.peers[other.Fingerprint].session; s != nil {
					return s.NegotiatedProtocol()
				}
				return nil
			}
			until(t, 5*time.Second, "negotiation", func() bool { return negotiated() != nil })
			got := negotiated()
			if got.Supports(protocol.GroupSuiteV1) != both || got.Supports(protocol.GroupTombstones) != both ||
				got.Supports(protocol.GroupSuiteV2) || got.Supports(protocol.GroupSuccession) || got.Supports(protocol.GroupInviteRelay) {
				t.Fatalf("%v: %+v", groups, got)
			}
			err := n.sendFrame(other.Fingerprint, map[string]any{"type": "group_typing_v1", "version": 1})
			if (err == nil) != both {
				t.Fatalf("%v: group frame %v", groups, err)
			}
		}
	}
}

// The network core of the Kotlin client with the capabilities that its Android
// bridge declares, and without a name.
func TestIdentityWithKotlinCore(t *testing.T) {
	for _, groups := range []bool{false, true} {
		for _, engineDials := range []bool{true, false} {
			k := startKotlin(t, protocol.AndroidCapabilities())
			e := startNode(t, newSeed(t), t.TempDir(), func(c *Config) { c.Groups = groups })
			if err := e.SetContacts([]Contact{{Fingerprint: k.fingerprint, Route: Direct}}); err != nil {
				t.Fatal(err)
			}
			if engineDials {
				if err := e.Connect(context.Background(), k.fingerprint, Direct, net.JoinHostPort("127.0.0.1", strconv.Itoa(k.port))); err != nil {
					t.Fatal(err)
				}
			} else if _, err := k.ConnectPeer(e.endpoint(), e.Fingerprint); err != nil {
				t.Fatal(err)
			}
			e.expect(t, "online", presence(k.fingerprint, StateOnline))
			info := k.expect(t, "identity_info", typed("identity_info"))
			if _, named := info["nickname"]; named || info["fingerprint"] != e.Fingerprint || info["protocol"] == nil {
				t.Fatalf("%v", info)
			}
			until(t, 5*time.Second, "Kotlin", func() bool { engine, kotlin, _, _ := e.flags(k.fingerprint); return kotlin && !engine })
			// Its identity_info names no key, so none is known yet.
			if e.SigningKey(k.fingerprint) != nil {
				t.Fatal("key from the handshake alone")
			}
			frame, _ := json.Marshal(map[string]any{"type": "group_typing_v1", "version": 1, "group_id": "g"})
			_, err := k.SendMessage(e.Fingerprint, string(frame))
			if (err == nil) != groups {
				t.Fatalf("groups %v: Kotlin sent a group frame: %v", groups, err)
			}
			if err := e.sendFrame(k.fingerprint, map[string]any{"type": "group_typing_v1", "version": 1, "group_id": "g"}); (err == nil) != groups {
				t.Fatalf("groups %v: sent a group frame: %v", groups, err)
			}
			if groups {
				k.expect(t, "group frame", typed("group_typing_v1"))
			}
			// Private messages go on.
			if err := e.SendMessage(k.fingerprint, Message{ID: fileMsg, Text: "hello"}); err != nil {
				t.Fatal(err)
			}
			k.expect(t, "text", typed("text"))
		}
	}
}

func FuzzSigningKey(f *testing.F) {
	f.Add("")
	f.Add(base64.StdEncoding.EncodeToString(make([]byte, 32)))
	f.Add(base64.StdEncoding.EncodeToString(make([]byte, 32)) + "\n")
	f.Fuzz(func(t *testing.T, text string) {
		if key := decodeSigningKey(text); key != nil && (len(key) != 32 || base64.StdEncoding.EncodeToString(key) != text) {
			t.Fatal(text)
		}
	})
}
