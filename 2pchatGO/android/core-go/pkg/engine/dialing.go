package engine

import (
	"context"
	"errors"
	"net"
	"slices"
	"time"

	"twopchat/core/pkg/crypto"
	"twopchat/core/pkg/preview"
	"twopchat/core/pkg/session"
)

// Every route to a peer is dialed on its own, so that a slow network does not
// delay the others. Several addresses of a route race to connect, and the first
// one is used, as in the Kotlin core. Only connecting is done at once: one
// handshake with a peer runs at a time and is never broken off for another. Two
// that end at once would let each side keep a different session and close the
// other's.
const (
	dialStagger = 250 * time.Millisecond
	// How long a connection waits for the handshake of another.
	waitHandshake = 5 * time.Second
	waitExplicit  = 15 * time.Second
	// A session that the peer does not confirm within this time is dropped.
	confirmDirect  = 10 * time.Second
	confirmOverlay = 45 * time.Second
	// A direct handshake that is answered at all is answered soon.
	outboundDirect = 6 * time.Second

	upgradeFirst = time.Minute
	upgradeEvery = 5 * time.Minute
	// upgradeStagger is how much later the side with the larger fingerprint tries:
	// the attempt of the other has ended by then.
	upgradeStagger = 30 * time.Second
	// upgradeSettle is added to ReplaceAfter: the peer takes a second session only
	// when the first is older than that, by its own clock.
	upgradeSettle = 5 * time.Second
)

// headStart is how long a route leaves the way to better ones, as in the Kotlin
// core: a direct path first, then Yggdrasil, then Tor. Without it the first to
// connect would win, and two networks would be used where one is enough.
func headStart(route Route) time.Duration {
	switch route {
	case Direct:
		return 0
	case Mesh:
		return 300 * time.Millisecond
	}
	return 500 * time.Millisecond
}

// dialWidth is how many addresses of a route are dialed at once.
func dialWidth(route Route) int {
	if route == Direct {
		return 4
	}
	// An overlay address names one key: more than one are old ones.
	return 1
}

// dialMode says why a peer is dialed.
type dialMode int

const (
	dialContact  dialMode = iota // a saved contact without a session
	dialExplicit                 // the user asked for it
	dialUpgrade                  // a better route than that of the session
)

type dialState struct {
	active   bool
	attempts int
	next     time.Time
	cancel   context.CancelFunc
}

func (p *peer) dialState(route Route) *dialState {
	if p.dials == nil {
		p.dials = map[Route]*dialState{}
	}
	st := p.dials[route]
	if st == nil {
		st = &dialState{}
		p.dials[route] = st
	}
	return st
}

func (p *peer) dialing() bool {
	if p.explicit > 0 {
		return true
	}
	for _, st := range p.dials {
		if st.active {
			return true
		}
	}
	return false
}

// retryAt sets when the next round of every route starts, as after a first
// failure. Callers hold e.mu.
func (p *peer) retryAt(at time.Time) {
	for _, st := range p.dials {
		st.attempts, st.next = 0, at
	}
	p.retry = at
}

// stopDials ends connecting to a peer; a handshake goes on and is decided by the
// tie-break when it ends. Callers hold e.mu.
func (p *peer) stopDials() {
	for _, st := range p.dials {
		if st.active && st.cancel != nil {
			st.cancel()
		}
	}
}

// betterRouteLocked returns the route that a session may move to, or nothing. From
// Tor it goes to Yggdrasil only: a direct path shows the internet address, and may
// follow from there. Callers hold e.mu.
func (e *Engine) betterRouteLocked(p *peer) Route {
	switch {
	case p.route == Mesh && e.upgrades:
		return Direct
	case p.route == Onion && !e.torGroups[p.fingerprint]:
		return Mesh
	}
	return ""
}

// upgradeTurn is how long this side leaves an upgrade to the other.
func (e *Engine) upgradeTurn(p *peer) time.Duration {
	if e.Fingerprint > p.fingerprint {
		return upgradeStagger
	}
	return 0
}

// upgradeSoonLocked has a new address of p tried as soon as the peer would take
// the session. Callers hold e.mu.
func (e *Engine) upgradeSoonLocked(p *peer) {
	at := p.since.Add(e.cfg.ReplaceAfter + upgradeSettle)
	if now := time.Now(); at.Before(now) {
		at = now
	}
	if at = at.Add(e.upgradeTurn(p)); at.Before(p.upgradeAt) {
		p.upgradeAt = at
	}
}

// startRoundsLocked starts the rounds of p that are due. Callers hold e.mu.
func (e *Engine) startRoundsLocked(p *peer, now time.Time, busy bool) {
	mode, better := dialContact, Route("")
	if p.online() {
		better = e.betterRouteLocked(p)
		// Only this core gives way to a second session. Both sides try, as often only
		// one of them can be reached, but not at the same time.
		if busy || better == "" || !p.engine || now.Before(p.upgradeAt) {
			return
		}
		mode = dialUpgrade
		p.upgradeAt = now.Add(upgradeEvery)
	}
	if now.Before(p.retry) && mode == dialContact {
		return
	}
	candidates := e.candidatesLocked(p)
	for route, endpoints := range candidates {
		if mode == dialUpgrade && route != better {
			continue
		}
		st := p.dialState(route)
		if st.active || mode == dialContact && now.Before(st.next) {
			continue
		}
		width := min(dialWidth(route), len(endpoints))
		targets := make([]string, 0, width)
		for i := range width {
			targets = append(targets, endpoints[(st.attempts*width+i)%len(endpoints)])
		}
		ctx, cancel := context.WithCancel(e.ctx)
		st.active, st.cancel = true, cancel
		var wait time.Duration
		for other := range candidates {
			if other != route && headStart(other) < headStart(route) {
				wait = headStart(route)
			}
		}
		rounds := (len(endpoints) + width - 1) / width
		e.wg.Add(1)
		go func() {
			defer e.wg.Done()
			defer cancel()
			e.publishPresence(p.fingerprint)
			select {
			case <-time.After(wait):
			case <-ctx.Done():
			}
			// A session that began meanwhile needs no other: a second one only
			// causes both sides to choose.
			ok := mode != dialUpgrade && e.online(p.fingerprint) ||
				e.dialAny(ctx, p.fingerprint, route, targets, mode)
			e.mu.Lock()
			st.active, st.cancel = false, nil
			if !ok {
				st.attempts++
				// The delay grows once per round over all usable addresses.
				st.next = time.Now().Add(e.cfg.Backoff(st.attempts / rounds))
			}
			e.mu.Unlock()
			if !ok && mode == dialContact {
				e.publishFailedDial(p)
			}
		}()
	}
}

// dialAny connects to targets, one a little after the other, and uses the first
// that answers; the others are tried again if its handshake fails. It reports
// whether the peer has a session now.
func (e *Engine) dialAny(ctx context.Context, fingerprint string, route Route, targets []string, mode dialMode) bool {
	for len(targets) > 0 && ctx.Err() == nil && e.usable(fingerprint, route) {
		conn, endpoint, proxy := e.race(ctx, fingerprint, route, targets)
		if conn == nil {
			return false
		}
		err := e.handshake(ctx, conn, fingerprint, route, endpoint, proxy, mode)
		e.handshakeEnds(ctx, fingerprint, endpoint, err)
		if err == nil {
			return true
		}
		targets = slices.DeleteFunc(slices.Clone(targets), func(t string) bool { return t == endpoint })
	}
	return false
}

type raced struct {
	conn     net.Conn
	endpoint string
	proxy    string
}

func (e *Engine) race(ctx context.Context, fingerprint string, route Route, targets []string) (net.Conn, string, string) {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	results := make(chan raced, len(targets))
	for i, endpoint := range targets {
		e.wg.Add(1)
		go func() {
			defer e.wg.Done()
			select {
			case <-time.After(time.Duration(i) * dialStagger):
				conn, proxy, _ := e.connect(ctx, fingerprint, route, endpoint)
				results <- raced{conn, endpoint, proxy}
			case <-ctx.Done():
				results <- raced{}
			}
		}()
	}
	var won raced
	for range targets {
		r := <-results
		switch {
		case r.conn == nil:
		case won.conn == nil:
			won = r
			cancel()
		default:
			closeQuietly(r.conn)
			e.attemptEnds(fingerprint, r.endpoint, AttemptStopped)
		}
	}
	return won.conn, won.endpoint, won.proxy
}

// dialNow dials one address for the user.
func (e *Engine) dialNow(ctx context.Context, fingerprint string, route Route, endpoint string, mode dialMode) error {
	e.mu.Lock()
	r := e.routes[route]
	p := e.peers[fingerprint]
	if e.closed || r == nil || p == nil || !e.permittedLocked(fingerprint, route) {
		refused := r == nil || !e.permittedLocked(fingerprint, route)
		e.mu.Unlock()
		if refused {
			return ErrRoute
		}
		return ErrOffline
	}
	p.explicit++
	e.wg.Add(1)
	e.mu.Unlock()
	defer e.wg.Done()
	e.publishPresence(fingerprint)
	conn, proxy, err := e.connect(ctx, fingerprint, route, endpoint)
	if err == nil {
		err = e.handshake(ctx, conn, fingerprint, route, endpoint, proxy, mode)
		e.handshakeEnds(ctx, fingerprint, endpoint, err)
	}
	e.mu.Lock()
	p.explicit--
	e.mu.Unlock()
	if err != nil {
		e.publishPresence(fingerprint)
	}
	return err
}

// connect opens a connection and returns the proxy of the user it went through.
// The attempt is recorded for fingerprint, unless it is empty.
func (e *Engine) connect(ctx context.Context, fingerprint string, route Route, endpoint string) (net.Conn, string, error) {
	e.mu.Lock()
	r := e.routes[route]
	if e.closed || r == nil {
		e.mu.Unlock()
		return nil, "", ErrRoute
	}
	proxy := r.proxy
	if route == Direct {
		proxy = e.proxy
	}
	e.mu.Unlock()
	dialer, timeout, err := preview.DialerFor(route, endpoint, proxy)
	if err != nil {
		return nil, "", ErrRoute
	}
	e.attemptBegins(fingerprint, route, endpoint)
	asked := ctx
	ctx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	stop := context.AfterFunc(e.ctx, cancel)
	defer stop()
	dial := dialer.DialContext
	proxied := route != Direct || proxy != "" && preview.UsesProxy(endpoint)
	if route == Direct && proxied {
		dial = func(ctx context.Context, network, address string) (net.Conn, error) {
			return preview.ProxyDial(ctx, proxy, network, address)
		}
	}
	conn, err := dial(ctx, "tcp", endpoint)
	if err != nil {
		e.attemptEnds(fingerprint, endpoint, dialOutcome(asked, err, proxied))
		return nil, "", ErrOffline
	}
	return conn, proxy, nil
}

// handshakeEnds records the outcome of an attempt that connected. A session of
// its own is recorded by handshake: without an error the peer may have another.
func (e *Engine) handshakeEnds(ctx context.Context, fingerprint, endpoint string, err error) {
	state := AttemptRejected
	if err == nil || ctx.Err() != nil {
		state = AttemptStopped
	}
	e.attemptEnds(fingerprint, endpoint, state)
}

// handshake makes conn a session with the peer, or closes it. It returns nil
// when the peer has a session, this one or another. ctx ends only the waiting
// before it: a handshake that the peer may have taken already is not broken off.
func (e *Engine) handshake(ctx context.Context, conn net.Conn, fingerprint string, route Route, endpoint, proxy string, mode dialMode) error {
	e.mu.Lock()
	p := e.peers[fingerprint]
	if e.closed || p == nil {
		e.mu.Unlock()
		closeQuietly(conn)
		return ErrOffline
	}
	if p.handshakes == nil {
		p.handshakes = make(chan struct{}, 1)
	}
	slot := p.handshakes
	e.mu.Unlock()
	limit := waitHandshake
	if mode == dialExplicit {
		limit = waitExplicit
	}
	timer := time.NewTimer(limit)
	defer timer.Stop()
	select {
	case slot <- struct{}{}:
		defer func() { <-slot }()
	case <-timer.C:
		closeQuietly(conn)
		return ErrOffline
	case <-ctx.Done():
		closeQuietly(conn)
		if e.online(fingerprint) {
			return nil
		}
		return ErrOffline
	case <-e.ctx.Done():
		closeQuietly(conn)
		return ErrOffline
	}
	// The peer may have connected while this dial was in progress. A handshake
	// now would look to it like a reconnect and replace that session.
	if mode != dialUpgrade && e.online(fingerprint) {
		closeQuietly(conn)
		return nil
	}
	// The user may have left out the route in the meantime.
	if !e.usable(fingerprint, route) {
		closeQuietly(conn)
		return ErrRoute
	}
	e.mu.Lock()
	priv, pub := e.prekey, e.prekeyPub
	e.mu.Unlock()
	timeout := handshakeTimeout
	if route == Direct {
		timeout = outboundDirect
	}
	interrupt := context.AfterFunc(e.ctx, func() { closeQuietly(conn) })
	s, err := session.NewSession(e.metered(conn, route), true, e.identity, priv, pub, fingerprint,
		timeout, e.sessionOptions(route)...)
	if errors.Is(err, session.ErrFingerprintMismatch) {
		e.mu.Lock()
		p := e.peers[fingerprint]
		warn := p != nil && p.contact && !p.keyMismatch
		if warn {
			p.keyMismatch = true
		}
		e.mu.Unlock()
		if warn {
			e.publishPresence(fingerprint)
		}
	}
	if err == nil && !e.confirm(s, route) {
		_ = s.Close()
		err = ErrOffline
	}
	if !interrupt() {
		// Shutdown closed the socket during the handshake.
		if err == nil {
			_ = s.Close()
		}
		return ErrOffline
	}
	if err != nil {
		return ErrOffline
	}
	// The user chose another proxy in the meantime.
	if route == Direct && e.currentProxy() != proxy {
		_ = s.Close()
		return ErrOffline
	}
	if !e.adopt(s, route, true, endpoint, mode, time.Now()) {
		return ErrPeer
	}
	e.attemptEnds(fingerprint, endpoint, AttemptConnected)
	return nil
}

// helloFrame is acknowledged by every client and shown by none. It must not
// count as a message: the Kotlin core decides between two sessions that begin at
// once by the fingerprints only while neither carried one.
func helloFrame() map[string]any {
	return map[string]any{"type": string(session.TypeStatus), "state": "online", "engine": engineVersion}
}

// confirm waits until the other side proves that it is there. Either half of
// the handshake may be a recording of an earlier one, which is signed as well;
// only the owner of the keys can encrypt a frame, or acknowledge this one.
func (e *Engine) confirm(s *session.Session, route Route) bool {
	e.wg.Add(1)
	go func() {
		defer e.wg.Done()
		_, _ = s.SendReliable(helloFrame())
	}()
	limit := confirmOverlay
	if route == Direct {
		limit = confirmDirect
	}
	timer := time.NewTimer(limit)
	defer timer.Stop()
	select {
	case <-s.Confirmed():
		return s.IsOnline()
	case <-s.Done():
	case <-timer.C:
	case <-e.ctx.Done():
	}
	return false
}

// inbound is a connection whose handshake has not proved anything yet.
type inbound struct {
	conn net.Conn
	host string // empty for a forwarded one, which hides where it comes from
}

const (
	maxPendingInbound = 32
	maxPendingPerHost = 4
	inboundDirect     = 8 * time.Second
)

// admit adds a connection to those waiting for a handshake. Strangers must not
// be able to keep others out: the oldest one gives way, since an honest
// handshake is quick.
func (e *Engine) admit(conn net.Conn) *inbound {
	in := &inbound{conn: conn}
	if addr, ok := conn.RemoteAddr().(*net.TCPAddr); ok && !addr.IP.IsLoopback() {
		in.host = addr.IP.String()
	}
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.closed {
		return nil
	}
	drop := -1
	if in.host != "" {
		count := 0
		for i, other := range e.waiting {
			if other.host == in.host {
				if count++; drop < 0 {
					drop = i
				}
			}
		}
		if count < maxPendingPerHost {
			drop = -1
		}
	}
	if drop < 0 && len(e.waiting) >= maxPendingInbound {
		drop = 0
	}
	if drop >= 0 {
		closeQuietly(e.waiting[drop].conn)
		e.waiting = append(e.waiting[:drop:drop], e.waiting[drop+1:]...)
	}
	e.waiting = append(e.waiting, in)
	e.wg.Add(1)
	return in
}

// proven ends the waiting of a connection; it can no longer be pushed out.
func (e *Engine) proven(in *inbound) {
	e.mu.Lock()
	defer e.mu.Unlock()
	for i, other := range e.waiting {
		if other == in {
			e.waiting = append(e.waiting[:i:i], e.waiting[i+1:]...)
			return
		}
	}
}

// maxSeenHandshakes bounds what one prekey must remember.
const maxSeenHandshakes = 4096

// takeHandshake accepts an ephemeral key once for the prekey of generation. A
// recorded connection could otherwise be played again from its beginning. With
// a new prekey no recording decrypts any more, so the old keys are forgotten.
func (e *Engine) takeHandshake(ephemeral []byte, generation int) error {
	if len(ephemeral) != crypto.KeySize {
		return ErrPeer
	}
	key := [crypto.KeySize]byte(ephemeral)
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.closed || generation != e.prekeyGeneration || e.handshakes[key] {
		return ErrPeer
	}
	e.handshakes[key] = true
	if len(e.handshakes) >= maxSeenHandshakes {
		priv, pub, err := crypto.GenerateX25519Keypair()
		if err != nil {
			return err
		}
		old := e.prekey
		e.prekey, e.prekeyPub = priv, pub
		e.prekeyGeneration++
		e.handshakes = map[[crypto.KeySize]byte]bool{}
		// Handshakes that began with it end before that.
		time.AfterFunc(time.Minute, func() { crypto.Zeroize(old[:]) })
	}
	return nil
}

// SetUpgrades allows a Yggdrasil session to take direct addresses of the peer
// and to move to a direct one when an address answers.
func (e *Engine) SetUpgrades(allowed bool) {
	e.mu.Lock()
	e.upgrades = allowed
	var untaken []*addressUpdate
	for _, p := range e.peers {
		if u := p.untaken; allowed && u != nil {
			p.untaken = nil
			untaken = append(untaken, u)
		}
	}
	e.mu.Unlock()
	for _, u := range untaken {
		e.applyUpdate(u.peer, u.session, u.route, u.message)
	}
}
