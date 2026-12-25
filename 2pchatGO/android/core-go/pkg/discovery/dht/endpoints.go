package dht

import (
	"context"
	"encoding/binary"
	"net"
	"net/netip"
	"sync"
	"time"

	"twopchat/core/pkg/transport"
)

const bootstrapPort = 6881

var bootstrapHosts = [...]string{"router.bittorrent.com", "router.utorrent.com", "dht.transmissionbt.com"}
var carrierNAT = netip.MustParsePrefix("100.64.0.0/10")

// ParseBootstrap accepts an explicitly configured IPv4 DHT node.
func ParseBootstrap(value string) (netip.AddrPort, bool) {
	addr, err := netip.ParseAddrPort(value)
	if err != nil || !addr.Addr().Is4() || addr.Port() == 0 {
		return netip.AddrPort{}, false
	}
	if isLocal(addr) || isPublic(addr) {
		return addr, true
	}
	return netip.AddrPort{}, false
}

func isLocal(endpoint netip.AddrPort) bool {
	ip := endpoint.Addr()
	return endpoint.Port() != 0 && (ip.IsLoopback() || ip.IsPrivate())
}

func isPublic(endpoint netip.AddrPort) bool {
	ip := endpoint.Addr()
	if endpoint.Port() == 0 || !ip.IsGlobalUnicast() || ip.IsPrivate() || carrierNAT.Contains(ip) {
		return false
	}
	if ip.Is4() && ip.As4()[0] == 0 {
		return false
	}
	class, err := transport.ClassifyEndpoint(endpoint.String())
	return err == nil && class == transport.TransportWAN
}

func resolveBootstrap(ctx context.Context) []netip.AddrPort {
	ctx, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	var resolved [len(bootstrapHosts)][]netip.AddrPort
	var workers sync.WaitGroup
	for i, host := range bootstrapHosts {
		workers.Go(func() {
			ips, _ := net.DefaultResolver.LookupNetIP(ctx, "ip4", host)
			for _, ip := range ips {
				address := netip.AddrPortFrom(ip.Unmap(), bootstrapPort)
				if address.Addr().Is4() && isPublic(address) {
					resolved[i] = append(resolved[i], address)
					if len(resolved[i]) == 2 {
						break
					}
				}
			}
		})
	}
	workers.Wait()
	var nodes []netip.AddrPort
	for _, addresses := range resolved {
		nodes = append(nodes, addresses...)
	}
	return nodes
}

func compactEndpoint(data string) netip.AddrPort {
	if len(data) != 6 && len(data) != 18 {
		return netip.AddrPort{}
	}
	portOffset := len(data) - 2
	ip, _ := netip.AddrFromSlice([]byte(data[:portOffset]))
	return netip.AddrPortFrom(ip.Unmap(), binary.BigEndian.Uint16([]byte(data[portOffset:])))
}
