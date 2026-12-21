package engine

import (
	"context"
	"net/netip"
	"time"

	"twopchat/core/pkg/transport"
)

// Port mapping states.
const (
	MappingOff     = "off"
	MappingSearch  = "searching"
	MappingOpen    = "open"
	MappingFailed  = "failed"  // no router, or it refused
	MappingPrivate = "private" // the router itself has no public address
)

const mappingTimeout = 15 * time.Second

var (
	// The router is asked again in this time, which renews the lease of an hour
	// and finds a router after a move that no one reported.
	mappingRetry = 10 * time.Minute
	// A network change asks the router at once, but not more often than this.
	mappingGap = 30 * time.Second
)

// portMapper is transport.UPnPMapper, or a stand-in of a test.
type portMapper interface {
	DiscoverAndMapPort(ctx context.Context, port int) error
	GetStatus() (mapped bool, externalIP string, port int, service string)
	Unmap()
}

var newPortMapper = func() portMapper { return transport.NewUPnPMapper(false) }

type portMapping struct {
	cancel   context.CancelFunc
	wake     chan struct{}
	state    string
	endpoint string
}

// SetPortMapping asks the router by UPnP to forward the Direct port, or no
// longer does. Nothing is asked unless the user wants it.
func (e *Engine) SetPortMapping(on bool) {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.closed || on == (e.mapping != nil) || on && !e.allowedLocked(Direct) {
		return
	}
	if !on {
		e.mapping.cancel()
		e.mapping = nil
		return
	}
	ctx, cancel := context.WithCancel(e.ctx)
	mapping := &portMapping{cancel: cancel, wake: make(chan struct{}, 1), state: MappingSearch}
	e.mapping = mapping
	e.wg.Add(1)
	go func() {
		defer e.wg.Done()
		defer cancel()
		e.keepPort(ctx, mapping)
	}()
}

// PortMapping returns the state and, while open, the public address.
func (e *Engine) PortMapping() (state, endpoint string) {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.mapping == nil {
		return MappingOff, ""
	}
	return e.mapping.state, e.mapping.endpoint
}

// remapLocked has the router and the internet address asked again soon, after
// the network or the Direct port has changed.
func (e *Engine) remapLocked() {
	if e.lookup != nil {
		select {
		case e.lookup.wake <- struct{}{}:
		default:
		}
	}
	if e.mapping == nil {
		return
	}
	select {
	case e.mapping.wake <- struct{}{}:
	default:
	}
}

func (e *Engine) directPort() int {
	e.mu.Lock()
	defer e.mu.Unlock()
	if r := e.routes[Direct]; r != nil {
		return r.port
	}
	return 0
}

// keepPort keeps one mapping on the router. Asking again renews it in place:
// the port is not closed between two requests. It is removed only when the
// port changes or the user no longer wants it.
func (e *Engine) keepPort(ctx context.Context, mapping *portMapping) {
	var (
		mapper portMapper
		mapped int
		asked  time.Time
	)
	defer func() {
		if mapper != nil {
			mapper.Unmap()
		}
	}()
	for ctx.Err() == nil {
		port := e.directPort()
		if mapper != nil && port != mapped {
			mapper.Unmap()
			mapper = nil
		}
		if mapper == nil {
			mapper = newPortMapper()
		}
		mapped = port
		asked = time.Now()
		select { // this request answers every change until now
		case <-mapping.wake:
		default:
		}
		state, endpoint := MappingFailed, ""
		if port > 0 {
			try, cancel := context.WithTimeout(ctx, mappingTimeout)
			err := mapper.DiscoverAndMapPort(try, port)
			cancel()
			if ok, external, outside, _ := mapper.GetStatus(); err == nil && ok {
				ip, parseErr := netip.ParseAddr(external)
				switch {
				case parseErr != nil:
				case publicAddress(ip):
					state, endpoint = MappingOpen, netip.AddrPortFrom(ip, uint16(outside)).String()
				default:
					state = MappingPrivate
				}
			}
		}
		if ctx.Err() != nil {
			return
		}
		e.mu.Lock()
		mapping.state, mapping.endpoint = state, endpoint
		e.mu.Unlock()
		if !e.waitRemap(ctx, mapping, asked, port) {
			return
		}
	}
}

// waitRemap waits for the next renewal, or for a change that is not too soon
// after the last request. A new Direct port is asked for at once.
func (e *Engine) waitRemap(ctx context.Context, mapping *portMapping, asked time.Time, port int) bool {
	renew := time.NewTimer(time.Until(asked.Add(mappingRetry)))
	defer renew.Stop()
	select {
	case <-ctx.Done():
		return false
	case <-renew.C:
		return true
	case <-mapping.wake:
	}
	if e.directPort() != port {
		return true
	}
	gap := time.NewTimer(time.Until(asked.Add(mappingGap)))
	defer gap.Stop()
	select {
	case <-ctx.Done():
		return false
	case <-gap.C:
	case <-renew.C:
	}
	return true
}

var sharedRange = netip.MustParsePrefix("100.64.0.0/10")

func publicAddress(ip netip.Addr) bool {
	ip = ip.Unmap()
	return ip.Is4() && ip.IsGlobalUnicast() && !ip.IsPrivate() && !sharedRange.Contains(ip)
}
