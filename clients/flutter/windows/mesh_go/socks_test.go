package main

import (
	"io"
	"net"
	"net/netip"
	"testing"
	"time"
)

func TestSocksRejectsOtherRoutes(t *testing.T) {
	publicIPv6 := netip.MustParseAddr("2001:db8::1").As16()
	for name, request := range map[string][]byte{
		"IPv4":     {5, 1, 0, 1, 127, 0, 0, 1, 0, 80},
		"hostname": {5, 1, 0, 3, 4, 't', 'e', 's', 't', 0, 80},
		"IPv6":     append(append([]byte{5, 1, 0, 4}, publicIPv6[:]...), 0, 80),
	} {
		t.Run(name, func(t *testing.T) {
			client, proxy := net.Pipe()
			defer client.Close()
			_ = client.SetDeadline(time.Now().Add(time.Second))
			go func() { defer proxy.Close(); serveSocks(proxy, nil, "secret") }()
			login(t, client, "secret")
			if _, err := client.Write(request[:4]); err != nil {
				t.Fatal(err)
			}
			if request[3] == 4 {
				// This branch must validate the IPv6 address before invoking the stack.
				if _, err := client.Write(request[4:]); err != nil {
					t.Fatal(err)
				}
			}
			var reply [10]byte
			if _, err := io.ReadFull(client, reply[:]); err != nil || reply[1] == 0 {
				t.Fatalf("route was accepted: %v, %v", reply, err)
			}
		})
	}
}

// login greets with user/password authentication and expects success.
func login(t *testing.T, client net.Conn, secret string) {
	t.Helper()
	if _, err := client.Write([]byte{5, 1, 2}); err != nil {
		t.Fatal(err)
	}
	var greeting [2]byte
	if _, err := io.ReadFull(client, greeting[:]); err != nil || greeting != [2]byte{5, 2} {
		t.Fatalf("unexpected greeting %v: %v", greeting, err)
	}
	request := append([]byte{1, byte(len(socksUser))}, socksUser...)
	request = append(append(request, byte(len(secret))), secret...)
	if _, err := client.Write(request); err != nil {
		t.Fatal(err)
	}
	var status [2]byte
	if _, err := io.ReadFull(client, status[:]); err != nil || status != [2]byte{1, 0} {
		t.Fatalf("login refused %v: %v", status, err)
	}
}

// Other programs on the device reach the proxy too: without the secret of
// this run, they get nothing.
func TestSocksAsksForTheSecret(t *testing.T) {
	for name, greet := range map[string]func(net.Conn) []byte{
		"no authentication": func(c net.Conn) []byte {
			_, _ = c.Write([]byte{5, 1, 0})
			reply := make([]byte, 2)
			_, _ = io.ReadFull(c, reply)
			return reply
		},
		"wrong secret": func(c net.Conn) []byte {
			_, _ = c.Write([]byte{5, 1, 2})
			reply := make([]byte, 2)
			_, _ = io.ReadFull(c, reply)
			request := append([]byte{1, byte(len(socksUser))}, socksUser...)
			_, _ = c.Write(append(append(request, 5), "guess"...))
			_, _ = io.ReadFull(c, reply)
			return reply
		},
	} {
		t.Run(name, func(t *testing.T) {
			client, proxy := net.Pipe()
			defer client.Close()
			_ = client.SetDeadline(time.Now().Add(time.Second))
			go func() { defer proxy.Close(); serveSocks(proxy, nil, "secret") }()
			if reply := greet(client); reply[1] == 0 {
				t.Fatalf("let in: %v", reply)
			}
		})
	}
}
