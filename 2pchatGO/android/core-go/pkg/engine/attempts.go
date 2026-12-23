package engine

import (
	"context"
	"errors"
	"net"
	"slices"
	"syscall"
	"time"
)

// Outcomes of an Attempt.
const (
	AttemptRunning     = "running"
	AttemptConnected   = "connected"
	AttemptSilent      = "silent"      // no answer in time
	AttemptRefused     = "refused"     // the host answered that the port is closed
	AttemptUnreachable = "unreachable" // the network or the proxy found no way
	AttemptRejected    = "rejected"    // a connection, but no session with the peer
	AttemptStopped     = "stopped"     // broken off, mostly as another address was first
)

// maxAttempts bounds the addresses of one peer whose last attempt is kept: those
// it has now, and as many that it had before.
const maxAttempts = 2 * maxEndpoints

// Attempt is the last time this device dialed one address of a peer. It is kept
// in memory only.
type Attempt struct {
	Endpoint string `json:"endpoint"`
	Route    Route  `json:"route"`
	At       int64  `json:"at"` // when it began, in Unix milliseconds
	State    string `json:"state"`
}

// Attempts returns the last attempt at each address of a peer, the newest first.
func (e *Engine) Attempts(fingerprint string) []Attempt {
	e.mu.Lock()
	defer e.mu.Unlock()
	p := e.peers[fingerprint]
	if p == nil || e.hiddenLocked(p) {
		return nil
	}
	attempts := slices.Clone(p.attempts)
	slices.Reverse(attempts)
	return attempts
}

// attemptBegins records a dial. A search has no peer yet and records none.
func (e *Engine) attemptBegins(fingerprint string, route Route, endpoint string) {
	e.mu.Lock()
	defer e.mu.Unlock()
	p := e.peers[fingerprint]
	if p == nil {
		return
	}
	p.attempts = slices.DeleteFunc(p.attempts, func(a Attempt) bool { return a.Endpoint == endpoint })
	if len(p.attempts) >= maxAttempts {
		p.attempts = slices.Delete(p.attempts, 0, 1)
	}
	p.attempts = append(p.attempts, Attempt{endpoint, route, time.Now().UnixMilli(), AttemptRunning})
}

// attemptEnds records the outcome of a running attempt; the first one counts.
func (e *Engine) attemptEnds(fingerprint, endpoint, state string) {
	e.mu.Lock()
	defer e.mu.Unlock()
	p := e.peers[fingerprint]
	if p == nil {
		return
	}
	for i := range p.attempts {
		if a := &p.attempts[i]; a.Endpoint == endpoint && a.State == AttemptRunning {
			a.State = state
		}
	}
}

// Winsock errors, which the syscall package does not match with its own names.
const (
	wsaTimedOut syscall.Errno = 10060
	wsaRefused  syscall.Errno = 10061
)

// dialOutcome names why a connection failed. ctx is that of the caller, without
// the time limit of the dial. Through a proxy only the proxy itself can refuse.
func dialOutcome(ctx context.Context, err error, proxied bool) string {
	var timeout net.Error
	switch {
	case ctx.Err() != nil:
		return AttemptStopped
	case errors.Is(err, context.DeadlineExceeded), errors.Is(err, wsaTimedOut),
		errors.As(err, &timeout) && timeout.Timeout():
		return AttemptSilent
	case !proxied && (errors.Is(err, syscall.ECONNREFUSED) || errors.Is(err, wsaRefused)):
		return AttemptRefused
	}
	return AttemptUnreachable
}
