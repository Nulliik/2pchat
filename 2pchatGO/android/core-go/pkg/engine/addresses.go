package engine

import (
	"net"
	"net/netip"
	"slices"
	"strconv"

	"twopchat/core/pkg/preview"
	"twopchat/core/pkg/session"
)

// Addresses exchanged inside an authenticated session let both sides redial
// after a restart or a network change. The frame is the endpoint_update that
// the Kotlin and Python clients already send.
//
// A session on an overlay route carries and accepts addresses of that route and,
// over Yggdrasil, the onion address: it shows nothing more, and without it a contact
// known by Yggdrasil only is lost when one of the two allows only Tor. The other
// way round a contact reached through Tor could advertise its IP address and make
// this engine connect to it outside Tor.
const (
	typeEndpointUpdate = "endpoint_update"
	maxAdvertised      = 12
	// maxUpdates bounds updates processed during one session.
	maxUpdates = 64
)

// routeOf returns the only route that can dial endpoint.
func routeOf(endpoint string) (Route, bool) {
	if _, _, err := preview.DialerFor(Direct, endpoint, ""); err == nil {
		return Direct, true
	}
	for _, route := range []Route{Mesh, Onion} {
		if _, err := preview.PresenceAddress(route, endpoint); err == nil {
			return route, true
		}
	}
	return "", false
}

// advertisedAddress canonicalizes an address that may be exchanged with a
// peer. Addresses that only mean something on the sender's own machine or
// link are refused.
func advertisedAddress(endpoint string) (Route, string, bool) {
	if endpoint == "" || len(endpoint) > maxEndpointLength {
		return "", "", false
	}
	route, ok := routeOf(endpoint)
	if !ok {
		return "", "", false
	}
	if route != Direct {
		canonical, err := preview.PresenceAddress(route, endpoint)
		return route, canonical, err == nil
	}
	parsed, err := netip.ParseAddrPort(endpoint)
	if err != nil {
		return "", "", false
	}
	ip := parsed.Addr().Unmap()
	if !ip.IsValid() || ip.Zone() != "" || ip.IsLoopback() || ip.IsUnspecified() || ip.IsMulticast() ||
		ip.IsLinkLocalUnicast() || ip == netip.AddrFrom4([4]byte{255, 255, 255, 255}) {
		return "", "", false
	}
	return Direct, netip.AddrPortFrom(ip, parsed.Port()).String(), true
}

// carries reports whether a session on route may carry addresses of other.
func carries(route, other Route) bool {
	return route == Direct || route == other || route == Mesh && other == Onion
}

// SetLocalEndpoints replaces the addresses of this device and tells every
// connected peer about the part its session may carry.
func (e *Engine) SetLocalEndpoints(endpoints []string) error {
	local := make([]string, 0, maxAdvertised)
	for _, endpoint := range endpoints {
		if _, address, ok := advertisedAddress(endpoint); ok && !slices.Contains(local, address) && len(local) < maxAdvertised {
			local = append(local, address)
		}
	}
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.closed {
		return ErrClosed
	}
	if slices.Equal(local, e.local) {
		return nil
	}
	e.local = local
	for _, p := range e.peers {
		if p.online() && p.personalLocked() {
			e.announceLocked(p, p.session, p.route)
		}
	}
	return nil
}

// announceLocked sends the local addresses that a session on route may carry.
// It is bound to s, never to a later session of the same peer. Callers hold
// e.mu and have checked that the engine is open.
func (e *Engine) announceLocked(p *peer, s *session.Session, route Route) {
	routes := make([]any, 0, len(e.local))
	for _, address := range e.local {
		// Nor does a contact learn addresses of a route that the user leaves out for it.
		if other, ok := routeOf(address); ok && carries(route, other) && e.permittedLocked(p.fingerprint, other) {
			routes = append(routes, address)
		}
	}
	if len(routes) == 0 {
		return
	}
	e.wg.Add(1)
	go func() {
		defer e.wg.Done()
		p.sendMu.Lock()
		defer p.sendMu.Unlock()
		// A failed update is repeated with the next session.
		_, _ = s.SendReliable(map[string]any{"type": typeEndpointUpdate, "routes": routes})
	}()
}

// applyUpdate records addresses the peer of s sent over a session on route.
func (e *Engine) applyUpdate(p *peer, s *session.Session, route Route, message map[string]any) {
	raw, _ := message["routes"].([]any)
	var addresses []string
	replaced := map[Route]bool{}
	for _, item := range raw[:min(len(raw), maxAdvertised)] {
		other, address, ok := advertisedAddress(addressText(item))
		if !ok || !carries(route, other) || slices.Contains(addresses, address) {
			continue
		}
		addresses = append(addresses, address)
		// An overlay address identifies one key: a new one ends the old one.
		if other != Direct {
			replaced[other] = true
		}
	}
	if len(addresses) == 0 {
		return
	}
	e.mu.Lock()
	if e.closed || p.session != s {
		e.mu.Unlock()
		return
	}
	var merged []string
	keep := func(address string) {
		if !slices.Contains(merged, address) {
			merged = append(merged, address)
		}
	}
	stale := func(address string) bool {
		other, ok := routeOf(address)
		return ok && replaced[other] && !slices.Contains(addresses, address)
	}
	// A list of direct addresses is all of them: local ones that are not in it
	// belong to a network the peer left.
	if slices.ContainsFunc(addresses, func(address string) bool { other, ok := routeOf(address); return ok && other == Direct }) {
		outdated := stale
		stale = func(address string) bool {
			return outdated(address) || localAddress(address) && !slices.Contains(addresses, address)
		}
	}
	// The address that last completed a handshake stays first.
	if len(p.endpoints) > 0 && (!stale(p.endpoints[0]) || localAddress(p.endpoints[0])) {
		keep(p.endpoints[0])
	}
	for _, address := range addresses {
		keep(address)
	}
	for _, address := range p.endpoints {
		if !stale(address) {
			keep(address)
		}
	}
	merged = merged[:min(len(merged), maxEndpoints)]
	changed := !slices.Equal(merged, p.endpoints)
	p.endpoints = merged
	// A peer that searched for this device told its addresses while it was a
	// request here, which takes none; this device's first update after
	// accepting it is answered once, so each side can dial the other later.
	if !p.answered && p.personalLocked() {
		p.answered = true
		e.announceLocked(p, s, route)
	}
	e.mu.Unlock()
	if changed {
		e.bus.publish(Event{Kind: KindEndpoint, Peer: p.fingerprint, Route: route, Endpoints: slices.Clone(merged)})
	}
}

// localAddress reports a Direct address of a local network.
func localAddress(address string) bool {
	parsed, err := netip.ParseAddrPort(address)
	if err != nil {
		return false
	}
	ip := parsed.Addr().Unmap()
	return ip.IsPrivate() && ip.As16()[0]&0xfe != 2 || ip.IsLoopback()
}

// addressText reads one element of routes: "host:port", or the older
// {"host", "port"} object.
func addressText(item any) string {
	switch value := item.(type) {
	case string:
		return value
	case map[string]any:
		host, _ := value["host"].(string)
		number, _ := value["port"].(float64)
		if host == "" || number < 1 || number > 65535 || number != float64(int(number)) {
			return ""
		}
		return net.JoinHostPort(host, strconv.Itoa(int(number)))
	}
	return ""
}

// candidatesLocked returns the peer's addresses of every route that may and can
// dial now, the last verified one first. Callers hold e.mu.
func (e *Engine) candidatesLocked(p *peer) map[Route][]string {
	groups := map[Route][]string{}
	for _, endpoint := range p.endpoints {
		route, ok := routeOf(endpoint)
		if !ok || !e.permittedLocked(p.fingerprint, route) {
			continue
		}
		if r := e.routes[route]; r == nil || route != Direct && r.proxy == "" {
			continue
		}
		groups[route] = append(groups[route], endpoint)
	}
	return groups
}
