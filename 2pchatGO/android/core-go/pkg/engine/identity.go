package engine

import (
	"bytes"
	"crypto/ed25519"
	"encoding/base64"
	"encoding/json"
	"os"
	"path/filepath"
	"time"

	"twopchat/core/pkg/crypto"
	"twopchat/core/pkg/protocol"
	"twopchat/core/pkg/session"
)

// Groups need a signing key for every member. A fingerprint is an X25519 key, and
// the Ed25519 key cannot be derived from it. The handshake does not bind them
// either: its signature is made by the very key it carries, and that key is not
// part of the key agreement. Someone in the middle can put an own signing key
// into the handshake of another and sign anew, and the session still works.
//
// So a key counts only when the peer names it inside the encrypted session, where
// only the owner of the fingerprint can write, and when the handshake was signed
// with the same key, which shows that the peer has it. The first such key of a
// contact is kept; another one later is not accepted.

const (
	engineVersion  = 2 // in the hello frame; 1 took identity_info for a Kotlin client
	introduceTimes = 6
	signingFile    = "engine-signing"
	signingBefore  = "engine-signing.json" // not sealed
	signingLabel   = "2pchat engine signing keys v1"
	maxSigning     = 1 << 20
)

// capabilities of this core. Group frames pass only when both sides have them.
func (e *Engine) capabilities() protocol.Declaration {
	d := protocol.LocalCapabilities()
	d.Capabilities = append(d.Capabilities, protocol.ViewOnceText)
	if e.groupsOn.Load() {
		d.Capabilities = append(d.Capabilities, protocol.GroupSuiteV1, protocol.GroupTombstones)
	}
	return d
}

// introduceLocked tells the peer of s the capabilities and the signing key of this
// device, once. It carries no name: names come with the profile, and only to
// contacts. Callers hold e.mu.
func (e *Engine) introduceLocked(p *peer, s *session.Session) {
	if e.closed || p.session != s || p.introduced {
		return
	}
	p.introduced = true
	fields := map[string]any{
		"type": string(session.TypeIdentityInfo), "fingerprint": e.Fingerprint, "engine": engineVersion,
		"signing_key": base64.StdEncoding.EncodeToString(e.identity.Verify),
	}
	e.wg.Add(1)
	go func() {
		defer e.wg.Done()
		// Without it the two never know what the other can do.
		for attempt := range introduceTimes {
			p.sendMu.Lock()
			_, err := s.SendReliable(copyFields(fields))
			p.sendMu.Unlock()
			if err == nil {
				e.mu.Lock()
				p.presented = p.presented || p.session == s
				e.mu.Unlock()
				e.groupOnline(p.fingerprint)
				return
			}
			select {
			case <-e.ctx.Done():
				return
			case <-time.After(e.cfg.Backoff(attempt)):
			}
			e.mu.Lock()
			current := !e.closed && p.session == s
			e.mu.Unlock()
			if !current {
				return
			}
		}
	}()
}

// receiveHello learns from a status frame that the peer runs this core.
func (e *Engine) receiveHello(p *peer, s *session.Session, msg map[string]any) {
	version, ok := msg["engine"]
	if !ok {
		return
	}
	e.mu.Lock()
	defer e.mu.Unlock()
	if p.session != s {
		return
	}
	p.engine, p.kotlin = true, false
	// The first version would take it for a Kotlin client and send files without
	// asking.
	if n, _ := version.(float64); n >= engineVersion {
		e.introduceLocked(p, s)
	}
}

// receiveIdentity handles identity_info. The session has checked its fingerprint
// and its capabilities already.
func (e *Engine) receiveIdentity(p *peer, s *session.Session, msg map[string]any) {
	defer e.groupOnline(p.fingerprint)
	e.mu.Lock()
	defer e.mu.Unlock()
	if p.session != s {
		return
	}
	if _, ok := msg["engine"]; ok {
		p.engine, p.kotlin = true, false
	} else if !p.engine {
		p.kotlin = true
	}
	e.introduceLocked(p, s)
	text, _ := msg["signing_key"].(string)
	if key := decodeSigningKey(text); key != nil {
		e.claimLocked(p, s, key)
	}
}

func decodeSigningKey(text string) ed25519.PublicKey {
	key, err := base64.StdEncoding.Strict().DecodeString(text)
	if err != nil || len(key) != ed25519.PublicKeySize || base64.StdEncoding.EncodeToString(key) != text {
		return nil
	}
	return key
}

// claimLocked takes a signing key that the peer of s named inside it. The first
// claim of a session stands. Callers hold e.mu.
func (e *Engine) claimLocked(p *peer, s *session.Session, key ed25519.PublicKey) {
	if e.closed || p.session != s || p.claimed != nil {
		return
	}
	p.claimed = key
	p.proven = bytes.Equal(key, s.PeerVerifyKey())
	e.keepSigningLocked(p)
}

// keepSigningLocked keeps the proven key of a contact that has none yet. Callers
// hold e.mu.
func (e *Engine) keepSigningLocked(p *peer) {
	if !p.contact || !p.proven || e.signing[p.fingerprint] != nil {
		return
	}
	e.signing[p.fingerprint] = bytes.Clone(p.claimed)
	e.saveSigningLocked()
}

// forgetSigningLocked forgets the key of a removed contact. Callers hold e.mu.
func (e *Engine) forgetSigningLocked(fingerprint string) {
	if e.signing[fingerprint] != nil {
		delete(e.signing, fingerprint)
		e.saveSigningLocked()
	}
}

// SigningKey returns the signing key of a contact, or nil when it is not known or
// its present session names or uses another one.
func (e *Engine) SigningKey(fingerprint string) ed25519.PublicKey {
	e.mu.Lock()
	defer e.mu.Unlock()
	key, p := e.signing[fingerprint], e.peers[fingerprint]
	if key == nil || p == nil || !p.contact {
		return nil
	}
	if s := p.session; s != nil && (!bytes.Equal(key, s.PeerVerifyKey()) || p.claimed != nil && !bytes.Equal(key, p.claimed)) {
		return nil
	}
	return bytes.Clone(key)
}

// loadSigning reads the keys, which the key of the groups seals: they say who the
// contacts are, and only groups need them. It is called before routes start.
func (e *Engine) loadSigning(root []byte) error {
	key, err := crypto.HKDFSHA256(root, nil, []byte(signingLabel), 32)
	if err != nil {
		return err
	}
	e.mu.Lock()
	defer e.mu.Unlock()
	e.signingKey = key
	before := filepath.Join(e.cfg.StateDir, signingBefore)
	data, err := os.ReadFile(filepath.Join(e.cfg.StateDir, signingFile))
	sealed := err == nil
	if sealed {
		data, err = crypto.XChaCha20Poly1305Decrypt(key, data, []byte(signingLabel))
	} else {
		data, err = os.ReadFile(before)
	}
	var stored map[string]string
	if err == nil && len(data) <= maxSigning && json.Unmarshal(data, &stored) == nil {
		for fingerprint, text := range stored {
			if key := decodeSigningKey(text); key != nil && validFingerprint(fingerprint) && e.signing[fingerprint] == nil {
				e.signing[fingerprint] = key
			}
		}
	}
	if sealed || e.saveSigningLocked() {
		_ = os.Remove(before)
	}
	return nil
}

// saveSigningLocked writes the keys and reports whether they are on the disk.
// Callers hold e.mu.
func (e *Engine) saveSigningLocked() bool {
	if e.signingKey == nil {
		return false
	}
	stored := make(map[string]string, len(e.signing))
	for fingerprint, key := range e.signing {
		stored[fingerprint] = base64.StdEncoding.EncodeToString(key)
	}
	data, err := json.Marshal(stored)
	if err != nil {
		return false
	}
	sealed, err := crypto.XChaCha20Poly1305Encrypt(e.signingKey, data, []byte(signingLabel))
	return err == nil && e.saveState(signingFile, sealed)
}
