package engine

import "twopchat/core/pkg/session"

// A contact may ask to compare fingerprints and learns the answer. Both frames
// are the Kotlin client's. They only inform: whether a contact is verified is
// decided by the user of this device, never by what the contact says.
const (
	typeVerifyRequest  = "verification_request"
	typeVerifyResponse = "verification_response"

	maxVerifyFrames = 8 // accepted from a peer per session
)

// KindVerification: State is "request", "yes" or "no".
const KindVerification = "verification"

// SendVerification asks an online contact, or answers with "yes" or "no".
func (e *Engine) SendVerification(fingerprint, state string) error {
	fields := map[string]any{"type": typeVerifyResponse, "success": state == "yes"}
	switch state {
	case "request":
		fields = map[string]any{"type": typeVerifyRequest}
	case "yes", "no":
	default:
		return ErrPeer
	}
	e.mu.Lock()
	p := e.peers[fingerprint]
	if p == nil || !p.contact {
		e.mu.Unlock()
		return ErrPeer
	}
	s, online := p.session, !e.closed && p.online()
	e.mu.Unlock()
	if !online {
		return ErrOffline
	}
	return e.sendOn(fingerprint, s, fields)
}

// receiveVerification handles the frames and reports whether msg was one.
func (e *Engine) receiveVerification(p *peer, s *session.Session, msg map[string]any) bool {
	state := ""
	switch msg["type"] {
	case typeVerifyRequest:
		state = "request"
	case typeVerifyResponse:
		success, ok := msg["success"].(bool)
		if !ok {
			return true
		}
		state = "no"
		if success {
			state = "yes"
		}
	default:
		return false
	}
	e.mu.Lock()
	ok := !e.closed && p.contact && p.session == s && p.verifyFrames < maxVerifyFrames
	if ok {
		p.verifyFrames++
	}
	e.mu.Unlock()
	if ok {
		e.bus.publish(Event{Kind: KindVerification, Peer: p.fingerprint, State: state})
	}
	return true
}
