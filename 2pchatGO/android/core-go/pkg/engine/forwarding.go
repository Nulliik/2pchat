package engine

import "twopchat/core/pkg/session"

// Either side may ask the other not to forward messages of their conversation.
// It is a request that honest applications follow, not a protection: the peer
// can read, and so copy, what it received.
const (
	typeForwarding   = "forwarding_state"
	maxForwardFrames = 16 // accepted from a peer per session
)

// KindForwarding reports a contact's wish; State is "restricted" or "allowed".
const KindForwarding = "forwarding"

// SetForwarding tells a contact whether it may forward, now and in every later
// session of this run.
func (e *Engine) SetForwarding(fingerprint string, restricted bool) error {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.closed {
		return ErrClosed
	}
	p := e.peers[fingerprint]
	if p == nil || !p.contact {
		return ErrPeer
	}
	if p.restricted != nil && *p.restricted == restricted {
		return nil
	}
	p.restricted = &restricted
	if p.online() {
		e.shareForwardingLocked(p, p.session)
	}
	return nil
}

// shareForwardingLocked sends the last wish, if there was any. Callers hold
// e.mu.
func (e *Engine) shareForwardingLocked(p *peer, s *session.Session) {
	if p.restricted == nil {
		return
	}
	e.wg.Add(1)
	go func() {
		defer e.wg.Done()
		p.sendMu.Lock()
		defer p.sendMu.Unlock()
		// Read here: of two quick changes the later one must arrive last.
		e.mu.Lock()
		wish := p.restricted
		e.mu.Unlock()
		if wish == nil {
			return
		}
		_, _ = s.SendReliable(map[string]any{"type": typeForwarding, "enabled": *wish})
	}()
}

// receiveForwarding handles the frame and reports whether msg was one.
func (e *Engine) receiveForwarding(p *peer, s *session.Session, msg map[string]any) bool {
	if msg["type"] != typeForwarding {
		return false
	}
	restricted, ok := msg["enabled"].(bool)
	e.mu.Lock()
	ok = ok && !e.closed && p.contact && p.session == s && p.forwardFrames < maxForwardFrames
	if ok {
		p.forwardFrames++
	}
	e.mu.Unlock()
	if ok {
		state := "allowed"
		if restricted {
			state = "restricted"
		}
		e.bus.publish(Event{Kind: KindForwarding, Peer: p.fingerprint, State: state})
	}
	return true
}
