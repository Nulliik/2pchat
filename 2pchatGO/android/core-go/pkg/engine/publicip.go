package engine

import (
	"context"
	"net/netip"
	"strconv"
	"time"

	"twopchat/core/pkg/transport"
)

// Without a mapping on the router the internet address of this device is asked
// of public STUN servers, as in the Kotlin core. They tell the address only: that
// the Direct port is open under the same number is up to the user's router.
const publicTimeout = 3 * time.Second

var (
	// Providers change addresses without anything changing here.
	publicRenew = 30 * time.Minute
	publicRetry = 5 * time.Minute
	// A network change asks at once, but not more often than this.
	publicGap = 30 * time.Second

	stunServers = []string{transport.DefaultSTUNCloudflare, transport.DefaultSTUNGoogle1, transport.DefaultSTUNGoogle2}

	askPublicAddress = func(ctx context.Context, server string) (netip.Addr, error) {
		found, err := transport.QuerySTUNServer(ctx, server, false)
		if err != nil {
			return netip.Addr{}, err
		}
		ip, _ := netip.AddrFromSlice(found.IP)
		return ip.Unmap(), nil
	}
)

type publicLookup struct {
	cancel context.CancelFunc
	wake   chan struct{}
	ip     netip.Addr
}

// SetPublicLookup finds out the internet address of this device, or no longer
// does. The servers see it, so nothing is asked unless the user lets it be told.
func (e *Engine) SetPublicLookup(on bool) {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.closed || on == (e.lookup != nil) || on && !e.allowedLocked(Direct) {
		return
	}
	if !on {
		e.lookup.cancel()
		e.lookup = nil
		return
	}
	ctx, cancel := context.WithCancel(e.ctx)
	lookup := &publicLookup{cancel: cancel, wake: make(chan struct{}, 1)}
	e.lookup = lookup
	e.wg.Add(1)
	go func() {
		defer e.wg.Done()
		defer cancel()
		e.keepPublicAddress(ctx, lookup)
	}()
}

// PublicEndpoint returns the internet address with the Direct port, or nothing
// while it is unknown.
func (e *Engine) PublicEndpoint() string {
	e.mu.Lock()
	defer e.mu.Unlock()
	r := e.routes[Direct]
	if e.lookup == nil || !e.lookup.ip.IsValid() || r == nil || e.proxy != "" {
		return ""
	}
	return e.lookup.ip.String() + ":" + strconv.Itoa(r.port)
}

func (e *Engine) keepPublicAddress(ctx context.Context, lookup *publicLookup) {
	for ctx.Err() == nil {
		asked := time.Now()
		select { // this request answers every change until now
		case <-lookup.wake:
		default:
		}
		var found netip.Addr
		for _, server := range stunServers {
			// STUN does not go through the user's proxy.
			if ctx.Err() != nil || e.currentProxy() != "" {
				break
			}
			try, cancel := context.WithTimeout(ctx, publicTimeout)
			ip, err := askPublicAddress(try, server)
			cancel()
			if err == nil && publicAddress(ip) {
				found = ip
				break
			}
		}
		e.mu.Lock()
		lookup.ip = found
		e.mu.Unlock()
		wait := publicRenew
		if !found.IsValid() {
			wait = publicRetry
		}
		renew := time.NewTimer(time.Until(asked.Add(wait)))
		select {
		case <-ctx.Done():
		case <-renew.C:
		case <-lookup.wake:
			gap := time.NewTimer(time.Until(asked.Add(publicGap)))
			select {
			case <-ctx.Done():
			case <-gap.C:
			}
			gap.Stop()
		}
		renew.Stop()
	}
}
