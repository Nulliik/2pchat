package engine

import "slices"

// Two choices of the user limit the routes, as NetworkPolicy does in the Kotlin
// core; a route must pass both, and that of members (members.go) as well. Nothing falls back to a route they leave out:
// that would show this device's address to a contact who must not know it.

// SetRoutes allows only these routes, for every contact. The others stop: their
// listeners, searches and sessions end, and StartRoute refuses them. An empty list
// that is not nil keeps the engine offline.
func (e *Engine) SetRoutes(routes []Route) error {
	if routes == nil || slices.ContainsFunc(routes, func(r Route) bool { return !knownRoute(r) }) {
		return ErrRoute
	}
	allowed := map[Route]bool{}
	for _, route := range routes {
		allowed[route] = true
	}
	e.mu.Lock()
	if e.closed {
		e.mu.Unlock()
		return ErrClosed
	}
	e.allowed = allowed
	e.mu.Unlock()
	if !allowed[Direct] {
		e.SetPortMapping(false)
		e.SetPublicLookup(false)
	}
	for _, route := range []Route{Direct, Mesh, Onion} {
		if !allowed[route] {
			e.StopRoute(route)
		}
	}
	e.Nudge()
	return nil
}

// allowedLocked reports whether route may be used at all. Callers hold e.mu.
func (e *Engine) allowedLocked(route Route) bool { return e.allowed == nil || e.allowed[route] }

// permittedLocked reports whether a peer may be reached over route, or reach this
// device over it. For a stranger it only says that the route may be used: who may
// have a session is up to the user who dials, or to trustedLocked. Callers hold
// e.mu.
func (e *Engine) permittedLocked(fingerprint string, route Route) bool {
	if !e.allowedLocked(route) {
		return false
	}
	p := e.peers[fingerprint]
	if p != nil && p.only != "" && p.only != route {
		return false
	}
	return p != nil && p.contact || e.pairingLocked(fingerprint) || !e.members[fingerprint] || route == Onion
}

// usable reports whether a handshake with a peer may begin over route now.
func (e *Engine) usable(fingerprint string, route Route) bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	return !e.closed && e.routes[route] != nil && e.permittedLocked(fingerprint, route)
}
