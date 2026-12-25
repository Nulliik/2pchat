package main

import (
	"crypto/subtle"
	"encoding/binary"
	"net"
	"net/netip"
	"sync"
	"time"
)

// A datagram is "YUDK", the secret of this run, the tracker's address and port,
// then the payload: other programs reach loopback ports too.
const (
	tokenSize     = 16
	yudpHeader    = 4 + tokenSize + 18
	maxUDPPayload = packetMTU - 40 - 8
	maxUDPFlows   = 32
	udpLifetime   = 8 * time.Second
)

type udpFlow struct {
	client  netip.AddrPort
	tracker netip.AddrPort
}

// The local client keeps the same mesh-side UDP source port for BEP 15
// connect and announce. Each socket receives only from its own tracker.
func serveUDPRelay(local *net.UDPConn, token []byte, dial func(netip.AddrPort) (net.Conn, error)) error {
	flows := make(map[udpFlow]net.Conn)
	var mu sync.Mutex
	defer func() {
		mu.Lock()
		defer mu.Unlock()
		for _, conn := range flows {
			_ = conn.Close()
		}
	}()
	var datagram [65535]byte
	for {
		n, client, err := local.ReadFromUDPAddrPort(datagram[:])
		if err != nil {
			return err
		}
		tracker, payload := parseYUDP(datagram[:n], token)
		if !tracker.IsValid() || !client.Addr().IsLoopback() {
			continue
		}
		flow := udpFlow{client: client, tracker: tracker}
		mu.Lock()
		conn := flows[flow]
		if conn == nil && len(flows) < maxUDPFlows {
			if remote, err := dial(tracker); err == nil {
				if err := remote.SetDeadline(time.Now().Add(udpLifetime)); err != nil {
					_ = remote.Close()
				} else {
					conn = remote
					flows[flow] = remote
					go func() {
						forwardUDPReplies(local, client, remote)
						_ = remote.Close()
						mu.Lock()
						delete(flows, flow)
						mu.Unlock()
					}()
				}
			}
		}
		mu.Unlock()
		if conn != nil {
			_, _ = conn.Write(payload)
		}
	}
}

func parseYUDP(packet, token []byte) (netip.AddrPort, []byte) {
	if len(packet) <= yudpHeader || len(packet) > yudpHeader+maxUDPPayload || string(packet[:4]) != "YUDK" ||
		len(token) != tokenSize || subtle.ConstantTimeCompare(packet[4:4+tokenSize], token) != 1 {
		return netip.AddrPort{}, nil
	}
	at := 4 + tokenSize
	ip := netip.AddrFrom16([16]byte(packet[at : at+16]))
	port := binary.BigEndian.Uint16(packet[at+16 : yudpHeader])
	if port == 0 || !meshRange.Contains(ip) {
		return netip.AddrPort{}, nil
	}
	return netip.AddrPortFrom(ip, port), packet[yudpHeader:]
}

func forwardUDPReplies(local *net.UDPConn, client netip.AddrPort, remote net.Conn) {
	var reply [maxUDPPayload + 1]byte
	for {
		n, err := remote.Read(reply[:])
		if err != nil {
			return
		}
		if n == 0 || n > maxUDPPayload {
			continue
		}
		if _, err := local.WriteToUDPAddrPort(reply[:n], client); err != nil {
			return
		}
	}
}
