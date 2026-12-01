package preview

import (
	"context"
	"net"
	"net/netip"
	"regexp"
	"strings"
	"time"

	"golang.org/x/net/proxy"
	"twopchat/core/pkg/transport"
)

var proxyHost = regexp.MustCompile(`^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*$`)

// ValidProxy reports whether address names a SOCKS5 proxy of the user: a host
// name or an IP address, with a port.
func ValidProxy(address string) bool {
	host, port, err := net.SplitHostPort(address)
	if err != nil || len(host) > 253 || !validPort(port) {
		return false
	}
	if ip, err := netip.ParseAddr(host); err == nil {
		return ip.Zone() == "" && !ip.IsUnspecified() && !ip.IsMulticast()
	}
	// An address that is not quite one is not a name either.
	return proxyHost.MatchString(host) && strings.Trim(host, "0123456789.") != ""
}

// ProxyDial connects through the user's SOCKS5 proxy and never past it. The
// proxy resolves names.
func ProxyDial(ctx context.Context, proxyAddress, network, address string) (net.Conn, error) {
	if !ValidProxy(proxyAddress) || network != "tcp" {
		return nil, ErrRoute
	}
	dialer, err := proxy.SOCKS5("tcp", proxyAddress, nil, &net.Dialer{Timeout: 12 * time.Second})
	if err != nil {
		return nil, ErrRoute
	}
	return dialer.(proxy.ContextDialer).DialContext(ctx, network, address)
}

// UsesProxy reports whether a Direct endpoint lies outside the local network,
// so that it is reached through the user's proxy.
func UsesProxy(endpoint string) bool {
	class, err := transport.ClassifyEndpoint(endpoint)
	return err != nil || class != transport.TransportLAN
}
