package engine

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"net"
	"strings"
	"time"

	"twopchat/core/pkg/discovery"
	"twopchat/core/pkg/preview"
	"twopchat/core/pkg/session"
)

// A search address is the profile name and a code: name#a1b2c3d4-e5f6-a7b8-c9d0.
// The code is the beginning of SHA-256 over the fingerprint. Its first eight
// characters are the code of the Kotlin client, under which both clients
// announce themselves, so each finds the other. The searcher checks the found
// fingerprint against as much of the code as it was given: the full code is
// 80 bits, which nobody can match with a key of their own; the short one is
// 32 bits, which a determined impostor can.
//
// Being discoverable lets strangers who found the address complete a
// handshake. Such a peer is a request: nothing of it reaches the application
// but KindRequest until the user accepts it (AllowPairing) or declines it.

// KindRequest reports a stranger who found the search address: State is
// "open" while its session lasts, "closed" after.
const KindRequest = "request"

const (
	searchCodeLength = 20
	announceEvery    = 15 * time.Minute
	maxRequests      = 8
	maxRefused       = 1024
	declineFor       = 24 * time.Hour
	maxCandidates    = 16
)

var (
	// ErrCode: the address has no valid code.
	ErrCode = errors.New("code")
	// ErrNotFound: no candidate had the code.
	ErrNotFound = errors.New("notFound")
)

func searchCode(fingerprint string) string {
	sum := sha256.Sum256([]byte(fingerprint))
	return hex.EncodeToString(sum[:])[:searchCodeLength]
}

// SearchCode is the code of this profile, grouped for reading.
func (e *Engine) SearchCode() string {
	c := searchCode(e.Fingerprint)
	return c[:8] + "-" + c[8:12] + "-" + c[12:16] + "-" + c[16:]
}

// NormalizeSearchCode removes separators and capitals. It reports false for a
// code that is not the whole 20 hexadecimal digits: a shorter one could be
// matched by a key made to match it.
func NormalizeSearchCode(code string) (string, bool) {
	var b strings.Builder
	for _, r := range strings.ToLower(code) {
		switch {
		case r == '-' || r == ' ':
		case r >= '0' && r <= '9' || r >= 'a' && r <= 'f':
			b.WriteRune(r)
		default:
			return "", false
		}
	}
	c := b.String()
	return c, len(c) == searchCodeLength
}

// codeMatches reports whether fingerprint has the normalized code.
func codeMatches(fingerprint, code string) bool {
	return len(code) == searchCodeLength && searchCode(fingerprint) == code
}

type announcer struct {
	cancel context.CancelFunc
	done   chan struct{}
}

type addressSearch struct {
	id     uint64
	cancel context.CancelFunc
}

// SetDiscoverable announces this device on route's trackers under the key of
// name and the whole code, now and every announceEvery, and lets strangers send requests
// over route. An empty name or no trackers stop it. local and udpRelay are as
// for FindTrackers. Direct does not announce through the user's proxy: the
// trackers would publish the address of the proxy.
func (e *Engine) SetDiscoverable(route Route, name string, trackers []string, local, udpRelay string) error {
	if route != Direct && route != Mesh {
		return ErrRoute
	}
	name = strings.TrimSpace(name)
	if len(name) > 256 || len(trackers) > 16 {
		return ErrSearch
	}
	e.mu.Lock()
	if e.closed {
		e.mu.Unlock()
		return ErrClosed
	}
	previous := e.discover[route]
	delete(e.discover, route)
	var next *announcer
	if name != "" && len(trackers) > 0 {
		ctx, cancel := context.WithCancel(e.ctx)
		next = &announcer{cancel: cancel, done: make(chan struct{})}
		if e.discover == nil {
			e.discover = map[Route]*announcer{}
		}
		e.discover[route] = next
		key, err := discovery.DeriveAddressKey(name, searchCode(e.Fingerprint))
		if err != nil {
			cancel()
			e.mu.Unlock()
			return ErrSearch
		}
		e.wg.Add(1)
		go e.announce(ctx, next, route, key, append([]string(nil), trackers...), local, udpRelay)
	}
	if next == nil {
		// Nobody may find this device any more, so open requests end too.
		for _, p := range e.peers {
			if p.request && !p.personalLocked() && p.route == route {
				e.endLocked(p)
			}
		}
	}
	e.mu.Unlock()
	if previous != nil {
		previous.cancel()
		<-previous.done
	}
	return nil
}

func (e *Engine) announce(ctx context.Context, a *announcer, route Route, key [20]byte, trackers []string, local, udpRelay string) {
	defer e.wg.Done()
	defer close(a.done)
	for {
		e.mu.Lock()
		r := e.routes[route]
		port, proxy := 0, ""
		ready := r != nil && e.allowedLocked(route) && (route == Direct && e.proxy == "" || route == Mesh && r.proxy != "")
		if ready {
			port, proxy = r.port, r.proxy
		}
		e.mu.Unlock()
		if ready {
			finder := preview.NewFinder(ctx, route, port, nil)
			_, _ = finder.FindTrackersKey(trackers, key, local, preview.TrackerProxies{TCP: proxy, UDP: udpRelay}, 0)
			finder.Wait()
		}
		wait := announceEvery
		if !ready {
			// The route may start soon.
			wait = time.Minute
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(wait):
		}
	}
}

// requestableLocked reports whether a stranger may complete an inbound
// handshake over route as a request. Callers hold e.mu.
func (e *Engine) requestableLocked(fingerprint string, route Route) bool {
	if fingerprint == e.Fingerprint || e.blocked[fingerprint] || e.discover[route] == nil || time.Now().Before(e.declined[fingerprint]) {
		return false
	}
	open := 0
	for _, p := range e.peers {
		if p.request && !p.personalLocked() && p.online() {
			if p.fingerprint == fingerprint {
				return true
			}
			open++
		}
	}
	return open < maxRequests
}

// Requests lists the strangers whose requests are open.
func (e *Engine) Requests() []string {
	e.mu.Lock()
	defer e.mu.Unlock()
	var list []string
	for _, p := range e.peers {
		if p.request && !p.personalLocked() && p.online() {
			list = append(list, p.fingerprint)
		}
	}
	return list
}

// DeclineRequest ends the session of a request and refuses the stranger for a
// day.
func (e *Engine) DeclineRequest(fingerprint string) error {
	if !validFingerprint(fingerprint) {
		return ErrPeer
	}
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.closed {
		return ErrClosed
	}
	now := time.Now()
	for fp, until := range e.declined {
		if now.After(until) {
			delete(e.declined, fp)
		}
	}
	if e.declined == nil {
		e.declined = map[string]time.Time{}
	}
	if len(e.declined) < maxRefused {
		e.declined[fingerprint] = now.Add(declineFor)
	}
	if p := e.peers[fingerprint]; p != nil && p.request && !p.personalLocked() {
		e.endLocked(p)
	}
	return nil
}

// SetBlocked replaces the fingerprints whose requests are refused for good. The
// application leaves them out of SetContacts too, so they get no session but
// that of a member of a common group, which carries nothing personal. An
// explicit pairing by the user still counts.
func (e *Engine) SetBlocked(fingerprints []string) error {
	blocked := make(map[string]bool, len(fingerprints))
	for _, fingerprint := range fingerprints {
		if !validFingerprint(fingerprint) {
			return ErrPeer
		}
		blocked[fingerprint] = true
	}
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.closed {
		return ErrClosed
	}
	for fingerprint := range blocked {
		if e.blocked[fingerprint] {
			continue
		}
		delete(e.pairing, fingerprint)
		if p := e.peers[fingerprint]; p != nil && !p.contact && !e.members[fingerprint] {
			e.endLocked(p)
		}
	}
	e.blocked = blocked
	return nil
}

// FindAddress looks up name and code on route's trackers and connects to the
// first candidate whose fingerprint has the code. It returns that fingerprint;
// the peer is then being paired with, as after AllowPairing.
func (e *Engine) FindAddress(route Route, trackers []string, name, code, local, udpRelay string, id uint64) (string, error) {
	code, ok := NormalizeSearchCode(code)
	if !ok || strings.TrimSpace(name) == "" {
		return "", ErrCode
	}
	key, err := discovery.DeriveAddressKey(name, code)
	if err != nil {
		return "", ErrCode
	}
	if code == searchCode(e.Fingerprint)[:len(code)] {
		return "", ErrPeer
	}
	finder, proxy, err := e.finder(route)
	if err != nil {
		return "", err
	}
	found, err := finder.FindTrackersKey(trackers, key, local,
		preview.TrackerProxies{TCP: proxy, UDP: udpRelay}, id)
	if err != nil {
		return "", err
	}
	ctx, cancel := context.WithCancel(e.ctx)
	defer cancel()
	e.mu.Lock()
	if e.searching == nil {
		e.searching = map[Route]addressSearch{}
	}
	e.searching[route] = addressSearch{id: id, cancel: cancel}
	e.mu.Unlock()
	defer func() {
		e.mu.Lock()
		if s, ok := e.searching[route]; ok && s.id == id {
			delete(e.searching, route)
		}
		e.mu.Unlock()
	}()
	return e.reach(ctx, route, found.Peers, code)
}

// stopAddressSearch cancels the connecting stage of FindAddress with an ID up to
// through; zero cancels any.
func (e *Engine) stopAddressSearch(route Route, through uint64) {
	e.mu.Lock()
	s, ok := e.searching[route]
	e.mu.Unlock()
	if ok && (through == 0 || s.id <= through) {
		s.cancel()
	}
}

// reach tries candidates in turn until one has the code.
func (e *Engine) reach(ctx context.Context, route Route, candidates []string, code string) (string, error) {
	for i, endpoint := range candidates {
		if i == maxCandidates || ctx.Err() != nil {
			break
		}
		conn, proxy, err := e.connect(ctx, "", route, endpoint)
		if err != nil {
			continue
		}
		if fingerprint, err := e.handshakeCode(ctx, conn, route, endpoint, proxy, code); err == nil {
			return fingerprint, nil
		}
	}
	if ctx.Err() != nil {
		return "", ErrOffline
	}
	return "", ErrNotFound
}

// handshakeCode completes an outbound handshake with whoever answers at
// endpoint and keeps the session only if its fingerprint has the code. The
// check comes before anything is sent in the session.
func (e *Engine) handshakeCode(ctx context.Context, conn net.Conn, route Route, endpoint, proxy, code string) (string, error) {
	e.mu.Lock()
	priv, pub := e.prekey, e.prekeyPub
	e.mu.Unlock()
	timeout := handshakeTimeout
	if route == Direct {
		timeout = outboundDirect
	}
	interrupt := context.AfterFunc(ctx, func() { closeQuietly(conn) })
	defer interrupt()
	s, err := session.NewSession(e.metered(conn, route), true, e.identity, priv, pub, "", timeout, e.sessionOptions(route)...)
	if err != nil {
		return "", ErrOffline
	}
	fingerprint := s.PeerFingerprint()
	if !validFingerprint(fingerprint) || fingerprint == e.Fingerprint || !codeMatches(fingerprint, code) {
		_ = s.Close()
		return "", ErrPeer
	}
	if err := e.AllowPairing(fingerprint); err != nil || !e.usable(fingerprint, route) {
		_ = s.Close()
		return "", ErrRoute
	}
	if !e.confirm(s, route) {
		_ = s.Close()
		return "", ErrOffline
	}
	if route == Direct && e.currentProxy() != proxy {
		_ = s.Close()
		return "", ErrOffline
	}
	if !e.adopt(s, route, true, endpoint, dialExplicit, time.Now()) {
		return "", ErrPeer
	}
	return fingerprint, nil
}
