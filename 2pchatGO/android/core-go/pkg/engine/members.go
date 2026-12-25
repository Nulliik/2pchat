package engine

import (
	"strings"
	"time"
)

// A member is someone known only from a group in which the user and that member
// both chose Tor. It must never learn the address of this device: it is dialed
// and accepted over Tor alone, whatever the other settings allow, and nothing but
// group frames passes. Everyone else who shares a group and is not a contact is a
// stranger here and gets no session at all.
//
// A contact follows the choices made for contacts. A peer the user is pairing
// with follows those of pairing, also when it is a member.

const maxMembers = 4096

// SetMembers replaces the members. Sessions that are not allowed any more end.
func (e *Engine) SetMembers(fingerprints []string) error {
	if len(fingerprints) > maxMembers {
		return ErrPeer
	}
	members := make(map[string]bool, len(fingerprints))
	for _, fingerprint := range fingerprints {
		if !validFingerprint(fingerprint) || fingerprint == e.Fingerprint {
			return ErrPeer
		}
		members[fingerprint] = true
	}
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.closed {
		return ErrClosed
	}
	was := e.members
	e.members = members
	for fingerprint := range was {
		p := e.peers[fingerprint]
		if members[fingerprint] || p == nil || p.contact || e.pairingLocked(fingerprint) {
			continue
		}
		p.endpoints = nil
		p.stopDials()
		if !p.personal {
			e.endLocked(p)
		}
	}
	e.restrainMembersLocked()
	return nil
}

// restrainMembersLocked applies the rules of members to sessions that began under
// others: by pairing that has ended since, or before the peer became a member.
// Callers hold e.mu.
func (e *Engine) restrainMembersLocked() {
	for fingerprint := range e.members {
		p := e.peers[fingerprint]
		if p == nil || p.contact || e.pairingLocked(fingerprint) {
			continue
		}
		p.personal = false
		if p.session != nil && !e.permittedLocked(fingerprint, p.route) {
			p.stopDials()
			e.endLocked(p)
		}
	}
}

// endLocked closes the session of p without waiting. Callers hold e.mu.
func (e *Engine) endLocked(p *peer) {
	if s := p.session; s != nil {
		e.wg.Add(1)
		go func() { defer e.wg.Done(); _ = s.Close() }()
	}
}

func (e *Engine) pairingLocked(fingerprint string) bool {
	until, ok := e.pairing[fingerprint]
	return ok && time.Now().Before(until)
}

// personalLocked reports whether the session of p is more than that of a member:
// whether messages, addresses and the profile may pass. Callers hold e.mu.
func (p *peer) personalLocked() bool { return p.contact || p.personal }

// hiddenLocked reports whether the application does not hear of p as a person.
// Callers hold e.mu.
func (e *Engine) hiddenLocked(p *peer) bool {
	return (e.members[p.fingerprint] || p.request) && !p.personalLocked()
}

// becomePersonalLocked lifts the rules of members from the present session: the
// user saved the peer or pairs with it. Callers hold e.mu and publish the presence
// afterwards if it reports true.
func (e *Engine) becomePersonalLocked(p *peer) bool {
	if p.personal || p.session == nil {
		return false
	}
	p.personal = true
	p.request = false
	p.stated = Profile{}
	if p.online() {
		e.announceLocked(p, p.session, p.route)
	}
	return true
}

// sendable reports whether a frame may go to p. Callers hold e.mu.
func sendableLocked(p *peer, fields map[string]any) bool {
	kind, _ := fields["type"].(string)
	return p.personalLocked() || strings.HasPrefix(kind, "group_")
}

// acceptable reports whether a frame from p may be handled. It is asked for every
// frame: the peer may become a contact, or cease to be one, at any time.
func (e *Engine) acceptable(p *peer, msg map[string]any) bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	if sendableLocked(p, msg) {
		return true
	}
	kind, _ := msg["type"].(string)
	return kind == "status" || kind == "identity_info" || kind == typeProfile && p.request
}
