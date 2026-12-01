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
			go func() { defer proxy.Close(); serveSocks(proxy, nil) }()
			if _, err := client.Write([]byte{5, 1, 0}); err != nil {
				t.Fatal(err)
			}
			var greeting [2]byte
			if _, err := io.ReadFull(client, greeting[:]); err != nil || greeting != [2]byte{5, 0} {
				t.Fatalf("unexpected greeting %v: %v", greeting, err)
			}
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
