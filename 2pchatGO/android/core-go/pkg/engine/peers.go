package engine

import (
	"context"
	"crypto/ed25519"
	"math/rand/v2"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"twopchat/core/pkg/preview"
	"twopchat/core/pkg/session"
)

type peer struct {
	fingerprint string
	contact     bool  // saved by the user; inbound allowed, reconnect enabled
	only        Route // the one route the user allows, or empty for any
	route       Route // route used for dials and of the current session
	endpoints   []string

	session     *session.Session
	since       time.Time // when session was adopted
	initiator   bool
	lastSeen    time.Time
	keyMismatch bool         // Sticky until the contact is removed or the engine closes.
	stalled     bool         // an acknowledgement is overdue; see session.Stalled
	sendMu      sync.Mutex   // serializes frames to one peer; never held with e.mu
	urgent      atomic.Int32 // frames that go before those of groups

	dials     map[Route]*dialState
	attempts  []Attempt // the last one at each address, the newest last
	explicit  int       // dials of the user
	retry     time.Time // no round before it
	upgradeAt time.Time
	// untaken are addresses of session that came while none of Direct were taken.
	untaken    *addressUpdate
	handshakes chan struct{}

	// personal: the session is not that of a member; see members.go.
	personal bool
	// request: the session is that of a stranger who found the search address;
	// see discover.go.
	request bool
	// deliveryV1: the peer runs the earlier preview node.
	deliveryV1 bool
	// kotlin: the peer announced itself with identity_info in this session and
	// does not run this core.
	kotlin bool
	// engine: the peer runs this core.
	engine bool

	// Of this session; see identity.go.
	introduced bool
	presented  bool // the peer has the introduction
	// answered: this session's first addresses from the peer were answered
	// with these, as the peer may have dropped them while it was a request.
	answered bool
	claimed  ed25519.PublicKey // named by the peer
	proven   bool              // claimed also signed the handshake

	profile         Profile // last one received
	profileMu       sync.Mutex
	profileFrames   int
	profileAnswered time.Time
	// stated: the name and picture a request gave of itself in this session.
	// Anyone can state anything; it is shown as such and never kept.
	stated Profile

	restricted    *bool // wish sent to the peer, if any
	forwardFrames int

	wallpaperFrames int
	packAsked       time.Time
	verifyFrames    int

	files preview.AttachmentSet
	// Last reported transfers.
	filesIn, filesOut *preview.AttachmentStatus

	typing      bool
	typingTimer *time.Timer
	typingSent  time.Time
	typingOut   bool
}

func (p *peer) online() bool { return p.session != nil && p.session.IsOnline() }

func (p *peer) state() string {
	switch {
	case p.online():
		return StateOnline
	case p.dialing():
		return StateConnecting
	default:
		return StateOffline
	}
}

func (p *peer) stopTyping() {
	if p.typingTimer != nil {
		p.typingTimer.Stop()
		p.typingTimer = nil
	}
}

// Contact describes a saved peer. Endpoints are tried in order; the engine
// moves an endpoint that completed a handshake to the front.
type Contact struct {
	Fingerprint string   `json:"fingerprint"`
	Route       Route    `json:"route"`
	Endpoints   []string `json:"endpoints,omitempty"`
	// Only is the one route the user allows for this contact, or empty for any.
	Only Route `json:"only,omitempty"`
}

// PeerStatus is one row of Snapshot.
type PeerStatus struct {
	Fingerprint string                    `json:"fingerprint"`
	Contact     bool                      `json:"contact"`
	Route       Route                     `json:"route"`
	State       string                    `json:"state"`
	Typing      bool                      `json:"typing,omitempty"`
	KeyMismatch bool                      `json:"keyMismatch,omitempty"`
	Stalled     bool                      `json:"stalled,omitempty"`
	LastSeen    int64                     `json:"lastSeen,omitempty"`
	Endpoints   []string                  `json:"endpoints,omitempty"`
	Incoming    *preview.AttachmentStatus `json:"incoming,omitempty"`
	Outgoing    *preview.AttachmentStatus `json:"outgoing,omitempty"`
}

// SetContacts replaces the saved contacts. A removed contact is disconnected
// and is not redialed or accepted again, unless the user pairs with it anew.
func (e *Engine) SetContacts(contacts []Contact) error {
	for _, c := range contacts {
		if !validFingerprint(c.Fingerprint) || c.Fingerprint == e.Fingerprint || !knownRoute(c.Route) ||
			c.Only != "" && !knownRoute(c.Only) ||
			len(c.Endpoints) > maxEndpoints {
			return ErrPeer
		}
		for _, endpoint := range c.Endpoints {
			if len(endpoint) > maxEndpointLength {
				return ErrRoute
			}
		}
	}
	var known []string
	defer func() {
		for _, fingerprint := range known {
			e.publishPresence(fingerprint)
		}
	}()
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.closed {
		return ErrClosed
	}
	was := map[*peer]bool{}
	for _, p := range e.peers {
		was[p] = p.contact
		p.contact = false
	}
	for _, c := range contacts {
		p := e.peerLocked(c.Fingerprint, c.Route)
		p.contact = true
		if p.only != c.Only {
			p.only = c.Only
			p.retryAt(time.Time{})
			p.stopDials()
			if !e.permittedLocked(p.fingerprint, p.route) {
				e.endLocked(p)
			}
		}
		if !was[p] && p.online() {
			if e.becomePersonalLocked(p) {
				known = append(known, p.fingerprint)
			} else if p.route == Mesh {
				// Only a saved contact learns the direct addresses there.
				e.announceLocked(p, p.session, p.route)
			}
			e.keepSigningLocked(p)
			e.shareProfileLocked(p, p.session)
			e.requestProfileLocked(p, p.session)
		}
		if p.session == nil {
			p.route = c.Route
		}
		for _, endpoint := range c.Endpoints {
			p.rememberEndpoint(endpoint, false)
		}
	}
	for p, contact := range was {
		if contact && !p.contact {
			p.keyMismatch = false
			p.endpoints, p.attempts, p.restricted, p.only = nil, nil, nil, ""
			delete(e.pairing, p.fingerprint)
			e.forgetProfileLocked(p.fingerprint)
			e.forgetSigningLocked(p.fingerprint)
			p.stopDials()
			e.endLocked(p)
		}
	}
	return nil
}

// AllowPairing lets fingerprint complete an inbound handshake for a limited
// time after the user verified it, before it is saved as a contact.
func (e *Engine) AllowPairing(fingerprint string) error {
	if !validFingerprint(fingerprint) || fingerprint == e.Fingerprint {
		return ErrPeer
	}
	personal := false
	defer func() {
		if personal {
			e.publishPresence(fingerprint)
		}
	}()
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.closed {
		return ErrClosed
	}
	now := time.Now()
	for fp, until := range e.pairing {
		if now.After(until) {
			delete(e.pairing, fp)
		}
	}
	e.pairing[fingerprint] = now.Add(pairingTTL)
	if p := e.peers[fingerprint]; p != nil {
		personal = e.becomePersonalLocked(p)
	}
	return nil
}

// Connect dials fingerprint at endpoint over route now. A successful handshake
// adds the endpoint to the peer's known addresses.
func (e *Engine) Connect(ctx context.Context, fingerprint string, route Route, endpoint string) error {
	if !validFingerprint(fingerprint) || fingerprint == e.Fingerprint {
		return ErrPeer
	}
	e.mu.Lock()
	if e.closed {
		e.mu.Unlock()
		return ErrClosed
	}
	if !e.permittedLocked(fingerprint, route) {
		e.mu.Unlock()
		return ErrRoute
	}
	p := e.peerLocked(fingerprint, route)
	if p.online() {
		defer e.mu.Unlock()
		if p.route == route {
			return nil
		}
		// Already connected over another route: keep the session and remember
		// the address the user gave, so reconnects can use both routes.
		r := e.routes[route]
		if r == nil {
			return ErrRoute
		}
		if _, _, err := preview.DialerFor(route, endpoint, r.proxy); err != nil {
			return ErrRoute
		}
		if !slices.Contains(p.endpoints, endpoint) {
			p.endpoints = slices.Insert(p.endpoints, min(1, len(p.endpoints)), endpoint)
			p.endpoints = p.endpoints[:min(len(p.endpoints), maxEndpoints)]
			e.bus.publish(Event{Kind: KindEndpoint, Peer: fingerprint, Route: p.route, Endpoints: slices.Clone(p.endpoints)})
		}
		return nil
	}
	if p.session == nil {
		p.route = route
	}
	e.mu.Unlock()
	return e.dialNow(ctx, fingerprint, route, endpoint, dialExplicit)
}

// Nudge retries every disconnected contact now, for example after a network
// change or when the application returns to the foreground.
func (e *Engine) Nudge() {
	e.mu.Lock()
	for _, p := range e.peers {
		p.retryAt(time.Time{})
	}
	e.remapLocked()
	e.mu.Unlock()
}

// Snapshot returns every known peer and the sequence of the newest event, so a
// reader can continue with Wait from that cursor.
func (e *Engine) Snapshot() ([]PeerStatus, uint64) {
	e.mu.Lock()
	defer e.mu.Unlock()
	statuses := make([]PeerStatus, 0, len(e.peers))
	for _, p := range e.peers {
		if e.hiddenLocked(p) {
			continue
		}
		status := PeerStatus{
			Fingerprint: p.fingerprint, Contact: p.contact, Route: p.route, State: p.state(),
			Typing: p.typing, KeyMismatch: p.keyMismatch, Stalled: p.online() && p.stalled, Endpoints: slices.Clone(p.endpoints),
		}
		status.Incoming, status.Outgoing = p.files.Status()
		if !p.lastSeen.IsZero() {
			status.LastSeen = p.lastSeen.UnixMilli()
		}
		statuses = append(statuses, status)
	}
	slices.SortFunc(statuses, func(a, b PeerStatus) int { return strings.Compare(a.Fingerprint, b.Fingerprint) })
	e.bus.mu.Lock()
	cursor := e.bus.next - 1
	e.bus.mu.Unlock()
	return statuses, cursor
}

// SetTyping tells an online peer that the user is typing. Repeated true values
// are sent at most every typingRefresh; false is sent once.
func (e *Engine) SetTyping(fingerprint string, typing bool) error {
	e.mu.Lock()
	p := e.peers[fingerprint]
	if p == nil || !p.online() {
		e.mu.Unlock()
		return ErrOffline
	}
	now := time.Now()
	if typing == p.typingOut && (!typing || now.Sub(p.typingSent) < typingRefresh(e.cfg.TypingTTL)) {
		e.mu.Unlock()
		return nil
	}
	p.typingOut, p.typingSent = typing, now
	e.mu.Unlock()
	return e.sendFrame(fingerprint, map[string]any{"type": "typing_state", "is_typing": typing})
}

// typingRefresh keeps a remote typing state alive: half of its lifetime.
func typingRefresh(ttl time.Duration) time.Duration { return ttl / 2 }

func (e *Engine) sendFrame(fingerprint string, fields map[string]any) error {
	_, err := e.sendRouted(fingerprint, fields)
	return err
}

// sendRouted returns the route that carried the frame.
func (e *Engine) sendRouted(fingerprint string, fields map[string]any) (Route, error) {
	var tried *session.Session
	// One retry covers a session replaced while the frame was in flight, for
	// example by the simultaneous-dial tie-break. The receiver deduplicates.
	for range 2 {
		e.mu.Lock()
		p := e.peers[fingerprint]
		if e.closed || p == nil || !p.online() || !sendableLocked(p, fields) {
			e.mu.Unlock()
			return "", ErrOffline
		}
		if p.session == tried {
			e.mu.Unlock()
			return "", ErrSend
		}
		s := p.session
		e.wg.Add(1)
		e.mu.Unlock()
		p.urgent.Add(1)
		p.sendMu.Lock()
		p.urgent.Add(-1)
		_, err := s.SendReliable(copyFields(fields))
		p.sendMu.Unlock()
		e.wg.Done()
		if err == nil {
			return sessionRoute(s), nil
		}
		tried = s
	}
	return "", ErrSend
}

// copyFields gives each attempt its own map: SendReliable adds the transport ID.
func copyFields(fields map[string]any) map[string]any {
	out := make(map[string]any, len(fields))
	for k, v := range fields {
		out[k] = v
	}
	return out
}

func knownRoute(route Route) bool { return route == Direct || route == Mesh || route == Onion }

// peerLocked returns the peer for fingerprint, creating it. Callers hold e.mu.
func (e *Engine) peerLocked(fingerprint string, route Route) *peer {
	p := e.peers[fingerprint]
	if p == nil {
		p = &peer{fingerprint: fingerprint, route: route}
		e.peers[fingerprint] = p
	}
	return p
}

// rememberEndpoint records endpoint; first moves it to the front. Callers hold
// e.mu.
func (p *peer) rememberEndpoint(endpoint string, first bool) {
	if endpoint == "" {
		return
	}
	index := slices.Index(p.endpoints, endpoint)
	switch {
	case index == 0:
		return
	case index > 0 && !first:
		return
	case index > 0:
		p.endpoints = slices.Delete(p.endpoints, index, index+1)
	}
	if first || len(p.endpoints) == 0 {
		p.endpoints = slices.Insert(p.endpoints, 0, endpoint)
	} else {
		p.endpoints = append(p.endpoints, endpoint)
	}
	if len(p.endpoints) > maxEndpoints {
		p.endpoints = p.endpoints[:maxEndpoints]
	}
}

// adopt makes s the session for its peer, keeping one session per peer. With
// simultaneous dials both sides keep the session initiated by the smaller
// fingerprint, as preview.Node does. An older session that the peer dials over
// is half-open (a restart on an overlay sends no FIN) and is replaced. It
// reports whether the peer may have a session at all: a contact may have been
// removed while it was dialed.
func (e *Engine) adopt(s *session.Session, route Route, initiator bool, endpoint string, mode dialMode, started time.Time) bool {
	fingerprint := s.PeerFingerprint()
	e.mu.Lock()
	if e.closed || e.routes[route] == nil || !e.permittedLocked(fingerprint, route) ||
		mode != dialExplicit && e.trustedLocked(fingerprint, route) != nil {
		e.mu.Unlock()
		_ = s.Close()
		return false
	}
	p := e.peerLocked(fingerprint, route)
	previous := p.session
	preferInitiator := e.Fingerprint < fingerprint
	// By when the peer began, not by when it was confirmed: on a slow network one
	// of two that began at once would seem to come much later.
	halfOpen := !initiator && started.Sub(p.since) > e.cfg.ReplaceAfter
	upgrade := mode == dialUpgrade && previous != nil && headStart(route) < headStart(p.route)
	if previous != nil && previous.IsOnline() && !halfOpen && !upgrade && (p.initiator == preferInitiator || initiator != preferInitiator) {
		e.mu.Unlock()
		_ = s.Close()
		return true
	}
	p.session, p.initiator, p.route, p.since = s, initiator, route, time.Now()
	p.stalled = false
	p.engine = false
	// Only a request passes trustedLocked without being any of these.
	p.request = !initiator && !p.contact && !e.pairingLocked(fingerprint) && !e.members[fingerprint]
	p.personal = p.contact || e.pairingLocked(fingerprint) || !e.members[fingerprint] && !p.request
	request := p.request
	p.introduced, p.presented, p.claimed, p.proven = false, false, nil, false
	p.answered = false
	p.untaken = nil
	p.kotlin, p.profileFrames, p.forwardFrames, p.wallpaperFrames, p.verifyFrames = false, 0, 0, 0, 0
	p.stated = Profile{}
	p.upgradeAt = time.Now().Add(upgradeFirst + e.upgradeTurn(p))
	p.retryAt(time.Time{})
	p.stopDials()
	learned := initiator && endpoint != "" && (len(p.endpoints) == 0 || p.endpoints[0] != endpoint)
	if initiator {
		p.rememberEndpoint(endpoint, true)
	}
	endpoints := slices.Clone(p.endpoints)
	if p.personal {
		e.announceLocked(p, s, route)
	} else {
		learned = false
	}
	if p.contact {
		e.shareProfileLocked(p, s)
		e.shareForwardingLocked(p, s)
	}
	e.wg.Add(1)
	e.mu.Unlock()
	if previous != nil {
		_ = previous.Close()
	}
	if learned {
		e.bus.publish(Event{Kind: KindEndpoint, Peer: fingerprint, Route: route, Endpoint: endpoint, Endpoints: endpoints})
	}
	e.publishPresence(fingerprint)
	if request {
		e.bus.publish(Event{Kind: KindRequest, Peer: fingerprint, State: "open", Route: route})
	}
	go e.receive(p, s, route)
	return true
}

func (e *Engine) receive(p *peer, s *session.Session, route Route) {
	defer e.wg.Done()
	updates := 0
	for msg := range s.Messages() {
		if !e.acceptable(p, msg) {
			continue
		}
		if preview.IsAttachment(msg) {
			e.receiveFile(p, s, msg)
			continue
		}
		if e.receiveGroup(p, s, msg) {
			continue
		}
		if e.receiveFileFrame(p, s, msg) || e.receiveProfile(p, s, msg) || e.receiveForwarding(p, s, msg) ||
			e.receiveWallpaper(p, s, msg) || e.receiveStickerRequest(p, s, msg) ||
			e.receiveVerification(p, s, msg) || e.receiveChat(p, s, msg) {
			continue
		}
		switch msg["type"] {
		case string(session.TypeStatus):
			e.receiveHello(p, s, msg)
		case string(session.TypeIdentityInfo):
			e.receiveIdentity(p, s, msg)
		case "typing_state":
			typing, _ := msg["is_typing"].(bool)
			e.setTyping(p, s, typing)
		case typeEndpointUpdate:
			if updates++; updates <= maxUpdates {
				e.applyUpdate(p, s, route, msg)
			}
		}
	}
	e.mu.Lock()
	current := p.session == s
	request := current && p.request && !p.personalLocked()
	if current {
		p.session = nil
		p.stalled = false
		p.files.Expire(false)
		p.lastSeen = time.Now()
		// Retry soon: the peer may have changed network or restarted.
		p.retryAt(time.Now().Add(e.cfg.Backoff(0)))
	}
	e.mu.Unlock()
	if current {
		e.publishFiles(p)
		e.setTyping(p, s, false)
		e.publishOfflineLater(p)
	}
	if request {
		e.bus.publish(Event{Kind: KindRequest, Peer: p.fingerprint, State: "closed"})
	}
}

// publishFailedDial reports the state after a dial. Right after a session was lost
// the peer is given the same time as without a dial.
func (e *Engine) publishFailedDial(p *peer) {
	e.mu.Lock()
	recent := time.Since(p.lastSeen) < e.cfg.OfflineGrace
	e.mu.Unlock()
	if recent {
		e.publishOfflineLater(p)
		return
	}
	e.publishPresence(p.fingerprint)
}

// publishOfflineLater reports a lost session after OfflineGrace unless a new
// session or a dial changed the state meanwhile.
func (e *Engine) publishOfflineLater(p *peer) {
	if e.cfg.OfflineGrace < 0 {
		e.publishPresence(p.fingerprint)
		return
	}
	time.AfterFunc(e.cfg.OfflineGrace, func() {
		e.mu.Lock()
		// One that was lost again since has a time of its own.
		still := !e.closed && p.state() == StateOffline && time.Since(p.lastSeen) >= e.cfg.OfflineGrace
		e.mu.Unlock()
		if still {
			e.publishPresence(p.fingerprint)
		}
	})
}

// setTyping applies a typing state received on s. A true state expires after
// TypingTTL unless refreshed.
func (e *Engine) setTyping(p *peer, s *session.Session, typing bool) {
	e.mu.Lock()
	if p.session != s && typing {
		e.mu.Unlock()
		return
	}
	changed := p.typing != typing
	p.typing = typing
	p.stopTyping()
	if typing && !e.closed {
		p.typingTimer = time.AfterFunc(e.cfg.TypingTTL, func() { e.setTyping(p, s, false) })
	}
	e.mu.Unlock()
	if changed {
		e.bus.publish(Event{Kind: KindTyping, Peer: p.fingerprint, Typing: typing})
	}
}

func (e *Engine) publishPresence(fingerprint string) {
	e.mu.Lock()
	p := e.peers[fingerprint]
	if p == nil || e.hiddenLocked(p) {
		e.mu.Unlock()
		return
	}
	event := Event{Kind: KindPresence, Peer: fingerprint, State: p.state(), Route: p.route, KeyMismatch: p.keyMismatch, Stalled: p.online() && p.stalled}
	if !p.lastSeen.IsZero() {
		event.LastSeen = p.lastSeen.UnixMilli()
	}
	e.mu.Unlock()
	e.bus.publish(event)
}

// schedule redials disconnected contacts whose backoff elapsed.
func (e *Engine) schedule() {
	defer e.wg.Done()
	ticker := time.NewTicker(e.cfg.Tick)
	defer ticker.Stop()
	for {
		select {
		case <-e.ctx.Done():
			return
		case <-ticker.C:
		}
		e.expireFiles()
		e.hub().sendDeclined()
		e.hub().updateMembers(time.Now())
		busy := e.filePeers()
		now := time.Now()
		e.mu.Lock()
		e.restrainMembersLocked()
		for _, p := range e.peers {
			if p.contact && !e.closed {
				e.startRoundsLocked(p, now, busy[p.fingerprint])
			}
		}
		e.dialMembersLocked(now)
		stalled := e.stalledLocked()
		e.mu.Unlock()
		for _, fingerprint := range stalled {
			e.publishPresence(fingerprint)
		}
	}
}

// stalledLocked updates whether each session waits for an overdue
// acknowledgement and returns the peers whose state changed. Callers hold e.mu.
func (e *Engine) stalledLocked() []string {
	var changed []string
	for _, p := range e.peers {
		stalled := p.online() && p.session.Stalled()
		if stalled != p.stalled {
			p.stalled = stalled
			changed = append(changed, p.fingerprint)
		}
	}
	return changed
}

// defaultBackoff grows from 2 s to 5 min with ±20% jitter.
func defaultBackoff(attempt int) time.Duration {
	delay := 2 * time.Second
	for range min(attempt, 10) {
		delay *= 2
	}
	delay = min(delay, 5*time.Minute)
	jitter := time.Duration(rand.Int64N(int64(delay)/5*2+1)) - delay/5
	return delay + jitter
}
