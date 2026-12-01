package main

import (
	"context"
	"encoding/binary"
	"io"
	"net"
	"net/netip"
	"slices"
	"time"

	"golang.zx2c4.com/wireguard/tun/netstack"
)

var meshRange = netip.MustParsePrefix("200::/7")

// maxConnections bounds each listener; a contact takes one.
const maxConnections = 256

func serve(listener net.Listener, handle func(net.Conn)) error {
	slots := make(chan struct{}, maxConnections)
	for {
		conn, err := listener.Accept()
		if err != nil {
			return err
		}
		select {
		case slots <- struct{}{}:
			go func() {
				defer func() { <-slots }()
				defer conn.Close()
				handle(conn)
			}()
		default:
			_ = conn.Close()
		}
	}
}

// The proxy accepts a SOCKS5 CONNECT only for a numeric Yggdrasil IPv6 address.
// It lives on loopback and has no resolver or system-IP fallback.
func serveSocks(conn net.Conn, stack *netstack.Net) {
	_ = conn.SetDeadline(time.Now().Add(12 * time.Second))
	var greeting [2]byte
	if _, err := io.ReadFull(conn, greeting[:]); err != nil || greeting[0] != 5 || greeting[1] == 0 {
		return
	}
	var methods [255]byte
	if _, err := io.ReadFull(conn, methods[:greeting[1]]); err != nil {
		return
	}
	if !slices.Contains(methods[:greeting[1]], byte(0)) {
		_, _ = conn.Write([]byte{5, 255})
		return
	}
	if _, err := conn.Write([]byte{5, 0}); err != nil {
		return
	}
	var header [4]byte
	if _, err := io.ReadFull(conn, header[:]); err != nil || header[0] != 5 || header[2] != 0 {
		return
	}
	if header[1] != 1 || header[3] != 4 {
		_ = socksReply(conn, 8)
		return
	}
	var address [16]byte
	var portBytes [2]byte
	if _, err := io.ReadFull(conn, address[:]); err != nil {
		return
	}
	if _, err := io.ReadFull(conn, portBytes[:]); err != nil {
		return
	}
	ip, port := netip.AddrFrom16(address), binary.BigEndian.Uint16(portBytes[:])
	if port == 0 || !meshRange.Contains(ip) {
		_ = socksReply(conn, 2)
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	remote, err := stack.DialContextTCPAddrPort(ctx, netip.AddrPortFrom(ip, port))
	cancel()
	if err != nil {
		_ = socksReply(conn, 4)
		return
	}
	defer remote.Close()
	if err := socksReply(conn, 0); err != nil {
		return
	}
	_ = conn.SetDeadline(time.Time{})
	relay(conn, remote)
}

func socksReply(conn net.Conn, status byte) error {
	_, err := conn.Write([]byte{5, status, 0, 1, 0, 0, 0, 0, 0, 0})
	return err
}

func relay(first, second net.Conn) {
	done := make(chan struct{})
	go func() {
		_, _ = io.Copy(first, second)
		_ = first.Close()
		_ = second.Close()
		close(done)
	}()
	_, _ = io.Copy(second, first)
	_ = first.Close()
	_ = second.Close()
	<-done
}
