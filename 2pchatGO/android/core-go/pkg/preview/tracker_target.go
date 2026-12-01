package preview

import (
	"context"
	"net"
	"net/url"
	"strings"

	"twopchat/core/pkg/discovery"
	"twopchat/core/pkg/transport"
)

type trackerTarget struct {
	url, key, address string
	udp, allowLAN     bool
	dial              func(context.Context, string, string) (net.Conn, error)
	meshUDP           bool
	udpRelay          string
}

// TrackerProxies are the loopback proxies of an overlay route. On Direct, TCP
// is the user's own proxy, or empty.
type TrackerProxies struct {
	TCP string
	UDP string
}

func parseTracker(route Route, raw string, proxies TrackerProxies) (*trackerTarget, error) {
	if len(raw) > 512 || route != Direct && route != Mesh {
		return nil, ErrTracker
	}
	u, err := url.Parse(raw)
	if err != nil || u.User != nil || u.Fragment != "" || u.RawQuery != "" || u.ForceQuery {
		return nil, ErrTracker
	}
	host := strings.TrimSuffix(strings.ToLower(u.Hostname()), ".")
	ip := net.ParseIP(host)
	if host == "" || strings.HasSuffix(host, ".onion") || strings.Contains(host, "%") ||
		strings.Contains(host, ":") && ip == nil {
		return nil, ErrTracker
	}
	port := u.Port()
	switch u.Scheme {
	case "udp":
		if port == "" {
			return nil, ErrTracker
		}
	case "http":
		if port == "" {
			port = "80"
		}
	case "https":
		if port == "" {
			port = "443"
		}
	default:
		return nil, ErrTracker
	}
	if !validPort(port) {
		return nil, ErrTracker
	}
	if ip != nil {
		host = ip.String()
	}
	address := net.JoinHostPort(host, port)
	target := &trackerTarget{key: u.Scheme + "://" + address, address: address, udp: u.Scheme == "udp"}
	if route == Mesh && target.udp {
		class, err := transport.ClassifyEndpoint(address)
		if ip == nil || err != nil || class != transport.TransportYggdrasil ||
			proxies.UDP != "" && !isLoopbackProxy(proxies.UDP) {
			return nil, ErrTracker
		}
		target.meshUDP = true
		target.udpRelay = proxies.UDP
	} else if route == Mesh {
		dialer, _, err := routeDialer(Mesh, address, proxies.TCP)
		if err != nil {
			return nil, ErrTracker
		}
		target.dial = dialer.DialContext
	} else {
		if ip != nil {
			class, err := transport.ClassifyEndpoint(address)
			if err != nil || !class.IsDirect() {
				return nil, ErrTracker
			}
			target.allowLAN = class == transport.TransportLAN
		}
		target.dial = (&net.Dialer{}).DialContext
		if proxies.TCP != "" && !target.allowLAN {
			// UDP cannot follow, and would show the address the proxy hides.
			if target.udp || !ValidProxy(proxies.TCP) {
				return nil, ErrTracker
			}
			target.dial = func(ctx context.Context, network, address string) (net.Conn, error) {
				return ProxyDial(ctx, proxies.TCP, network, address)
			}
		}
	}
	u.Host = address
	target.url = u.String()
	return target, nil
}

func (t *trackerTarget) announce(ctx context.Context, hash, peer [20]byte, port int) (*discovery.AnnounceResult, error) {
	if t.udp {
		client := discovery.NewUDPTrackerClient(false, 0)
		if t.meshUDP {
			if t.udpRelay == "" {
				return nil, ErrTracker
			}
			client.SetYggdrasilUDPRelay(t.udpRelay)
		}
		return client.Announce(ctx, t.url, hash, peer, port)
	}
	client := discovery.NewScopedHTTPTrackerClient(func(dialCtx context.Context, network, address string) (net.Conn, error) {
		if network != "tcp" || address != t.address {
			return nil, ErrTracker
		}
		linked, cancel := context.WithCancel(dialCtx)
		defer cancel()
		stop := context.AfterFunc(ctx, cancel)
		defer stop()
		return t.dial(linked, network, address)
	})
	return client.Announce(ctx, t.url, hash, peer, port)
}
