package engine

import (
	"errors"

	"twopchat/core/pkg/preview"
)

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

func (e *Engine) online(fingerprint string) bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	p := e.peers[fingerprint]
	return p != nil && p.online()
}
