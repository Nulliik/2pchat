package engine

import (
	"context"
	"encoding/base64"
	"errors"
	"net"
	"strconv"
	"time"

	"twopchat/core/pkg/contactpresence"
	"twopchat/core/pkg/crypto"
	"twopchat/core/pkg/preview"
)

// KindSearch reports a rendezvous search: State is "searching", "found",
// "timeout" or "stopped".
const KindSearch = "search"

// contactSearchDuration matches the previous preview node and plan 007.
const contactSearchDuration = 2 * time.Minute

var ErrSearch = errors.New("search")

func (e *Engine) finder(route Route) (*preview.Finder, string, error) {
	e.mu.Lock()
	defer e.mu.Unlock()
	r := e.routes[route]
	if e.closed || r == nil || r.finder == nil || route != Direct && r.proxy == "" {
		return nil, "", ErrRoute
	}
	if route == Direct {
		return r.finder, e.proxy, nil
	}
	return r.finder, r.proxy, nil
}

// FindTrackers announces route's listening port under the legacy name and
// code key and returns candidate addresses. local is the route address to
// leave out; udpRelay is the route's loopback UDP relay for Yggdrasil.
func (e *Engine) FindTrackers(route Route, urls []string, name, code, local, udpRelay string, id uint64) (preview.TrackerResults, error) {
	finder, proxy, err := e.finder(route)
	if err != nil {
		return preview.TrackerResults{}, err
	}
	return finder.FindTrackers(urls, name, code, local, preview.TrackerProxies{TCP: proxy, UDP: udpRelay}, id)
}

// FindDHT searches the Mainline DHT for Direct candidates.
func (e *Engine) FindDHT(bootstrap, name, code, local string, id uint64) (preview.DHTResults, error) {
	finder, proxy, err := e.finder(Direct)
	if err != nil {
		return preview.DHTResults{}, err
	}
	// The DHT is UDP, which the user's proxy does not carry.
	if proxy != "" {
		return preview.DHTResults{}, preview.ErrDHT
	}
	return finder.FindDHT(bootstrap, name, code, local, id)
}

// StopFind cancels tracker or DHT searches on route with IDs up to through.
func (e *Engine) StopFind(route Route, through uint64) {
	if finder, _, err := e.finder(route); err == nil {
		finder.Stop(through)
	}
	e.stopAddressSearch(route, through)
}

type contactSearch struct {
	route  Route
	cancel context.CancelFunc
	done   chan struct{}
	state  string
}

// FindContact searches for a saved contact through a rendezvous board on an
// overlay route and dials it when it answers the current challenge. The
// normal handshake still authenticates the pinned identity. local is this
// device's address on route; its port must be the route's listening port.
func (e *Engine) FindContact(fingerprint string, route Route, board, local string) error {
	board, err := preview.PresenceAddress(route, board)
	if err != nil {
		return ErrSearch
	}
	local, err = preview.PresenceAddress(route, local)
	if err != nil || board == local {
		return ErrSearch
	}
	decoded, err := base64.StdEncoding.Strict().DecodeString(fingerprint)
	if err != nil {
		return ErrPeer
	}
	peerKey, err := crypto.X25519PublicKeyFromBytes(decoded)
	if err != nil {
		return ErrPeer
	}
	e.mu.Lock()
	r := e.routes[route]
	p := e.peers[fingerprint]
	switch {
	case e.closed:
		e.mu.Unlock()
		return ErrClosed
	case r == nil || r.proxy == "":
		e.mu.Unlock()
		return ErrRoute
	case p == nil || !p.contact:
		e.mu.Unlock()
		return ErrPeer
	case !e.permittedLocked(fingerprint, route):
		e.mu.Unlock()
		return ErrRoute
	case e.searches[fingerprint] != nil:
		e.mu.Unlock()
		return nil
	}
	if _, port, _ := net.SplitHostPort(local); port != strconv.Itoa(r.port) {
		e.mu.Unlock()
		return ErrSearch
	}
	dialer, _, err := preview.DialerFor(route, board, r.proxy)
	if err != nil {
		e.mu.Unlock()
		return ErrSearch
	}
	ctx, cancel := context.WithTimeout(e.ctx, contactSearchDuration)
	exchange, err := contactpresence.NewExchange(ctx, e.identity, peerKey, string(route), board, local, dialer.DialContext)
	if err != nil {
		e.mu.Unlock()
		cancel()
		return ErrSearch
	}
	search := &contactSearch{route: route, cancel: cancel, done: make(chan struct{}), state: "timeout"}
	e.searches[fingerprint] = search
	e.wg.Add(1)
	e.mu.Unlock()
	e.bus.publish(Event{Kind: KindSearch, Peer: fingerprint, Route: route, State: "searching"})
	go e.seekContact(ctx, fingerprint, search, exchange)
	return nil
}

// StopFindContact ends a rendezvous search; the board record expires itself.
func (e *Engine) StopFindContact(fingerprint string) {
	e.mu.Lock()
	search := e.searches[fingerprint]
	if search != nil {
		search.state = "stopped"
	}
	e.mu.Unlock()
	if search != nil {
		search.cancel()
		<-search.done
	}
}

func (e *Engine) stopSearches(route Route) {
	e.mu.Lock()
	var peers []string
	for fingerprint, search := range e.searches {
		if search.route == route {
			peers = append(peers, fingerprint)
		}
	}
	e.mu.Unlock()
	for _, fingerprint := range peers {
		e.StopFindContact(fingerprint)
	}
}

func (e *Engine) seekContact(ctx context.Context, fingerprint string, search *contactSearch, exchange *contactpresence.Exchange) {
	defer e.wg.Done()
	defer func() {
		search.cancel()
		exchange.Close()
		e.mu.Lock()
		delete(e.searches, fingerprint)
		state := search.state
		e.mu.Unlock()
		close(search.done)
		e.bus.publish(Event{Kind: KindSearch, Peer: fingerprint, Route: search.route, State: state})
	}()
	ticker := time.NewTicker(2 * time.Second)
	defer ticker.Stop()
	for ctx.Err() == nil && !e.online(fingerprint) {
		if remote, err := exchange.Lookup(ctx); err == nil && remote != "" {
			if address, err := preview.PresenceAddress(search.route, remote); err == nil &&
				e.dialNow(ctx, fingerprint, search.route, address, dialContact) == nil {
				break
			}
			if err := exchange.Reset(); err != nil {
				return
			}
		}
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
	}
	if e.online(fingerprint) {
		e.mu.Lock()
		search.state = "found"
		e.mu.Unlock()
	}
}

func (e *Engine) online(fingerprint string) bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	p := e.peers[fingerprint]
	return p != nil && p.online()
}
