package main

import (
	"context"
	"crypto/subtle"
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

// socksUser is the user name the engine gives; the password is the secret.
const socksUser = "2pchat"

// The proxy accepts a SOCKS5 CONNECT only for a numeric Yggdrasil IPv6 address.
// It lives on loopback and has no resolver or system-IP fallback. Other
// programs reach loopback ports too, so it asks for the secret of this run
// (RFC 1929): without it nobody uses the user's Yggdrasil address.
func serveSocks(conn net.Conn, stack *netstack.Net, secret string) {
	_ = conn.SetDeadline(time.Now().Add(12 * time.Second))
	var greeting [2]byte
	if _, err := io.ReadFull(conn, greeting[:]); err != nil || greeting[0] != 5 || greeting[1] == 0 {
		return
	}
	var methods [255]byte
	if _, err := io.ReadFull(conn, methods[:greeting[1]]); err != nil {
		return
	}
	if !slices.Contains(methods[:greeting[1]], byte(2)) {
		_, _ = conn.Write([]byte{5, 255})
		return
	}
	if _, err := conn.Write([]byte{5, 2}); err != nil {
		return
	}
	if !socksLogin(conn, secret) {
		_, _ = conn.Write([]byte{1, 1})
		return
	}
	if _, err := conn.Write([]byte{1, 0}); err != nil {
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

// socksLogin reads a user/password request and checks it in constant time.
func socksLogin(conn net.Conn, secret string) bool {
	var head [2]byte
	if _, err := io.ReadFull(conn, head[:]); err != nil || head[0] != 1 {
		return false
	}
	user := make([]byte, head[1])
	if _, err := io.ReadFull(conn, user); err != nil {
		return false
	}
	var size [1]byte
	if _, err := io.ReadFull(conn, size[:]); err != nil {
		return false
	}
	password := make([]byte, size[0])
	if _, err := io.ReadFull(conn, password); err != nil {
		return false
	}
	return subtle.ConstantTimeCompare(user, []byte(socksUser)) == 1 &&
		subtle.ConstantTimeCompare(password, []byte(secret)) == 1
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
