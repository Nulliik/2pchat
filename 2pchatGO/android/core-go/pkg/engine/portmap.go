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

const (
	mappingTimeout = 15 * time.Second
	mappingRetry   = 10 * time.Minute // also finds a router after a move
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
	mapping := &portMapping{cancel: cancel, state: MappingSearch}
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

func (e *Engine) keepPort(ctx context.Context, mapping *portMapping) {
	for ctx.Err() == nil {
		e.mu.Lock()
		port := 0
		if r := e.routes[Direct]; r != nil {
			port = r.port
		}
		e.mu.Unlock()
		mapper := newPortMapper()
		state, endpoint := MappingFailed, ""
		if port > 0 {
			try, cancel := context.WithTimeout(ctx, mappingTimeout)
			err := mapper.DiscoverAndMapPort(try, port)
			cancel()
			if mapped, external, outside, _ := mapper.GetStatus(); err == nil && mapped {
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
		e.mu.Lock()
		mapping.state, mapping.endpoint = state, endpoint
		e.mu.Unlock()
		timer := time.NewTimer(mappingRetry)
		select {
		case <-ctx.Done():
		case <-timer.C:
		}
		timer.Stop()
		mapper.Unmap()
	}
}

var sharedRange = netip.MustParsePrefix("100.64.0.0/10")

func publicAddress(ip netip.Addr) bool {
	ip = ip.Unmap()
	return ip.Is4() && ip.IsGlobalUnicast() && !ip.IsPrivate() && !sharedRange.Contains(ip)
}
