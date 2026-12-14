package main

import (
	"net/netip"
	"testing"

	"golang.zx2c4.com/wireguard/tun/netstack"
	"gvisor.dev/gvisor/pkg/tcpip"
	"gvisor.dev/gvisor/pkg/tcpip/transport/tcp"
)

// The stack is reached and RACK is off; a newer netstack that renames or
// retypes its field fails here instead of in the field.
func TestStackRecoveryIsClassic(t *testing.T) {
	_, n, err := netstack.CreateNetTUN([]netip.Addr{netip.MustParseAddr("200::1")}, nil, packetMTU)
	if err != nil {
		t.Fatal(err)
	}
	s := netStack(n)
	if s == nil {
		t.Fatal("stack not found")
	}
	var before tcpip.TCPRecovery
	if err := s.TransportProtocolOption(tcp.ProtocolNumber, &before); err != nil || before == 0 {
		t.Fatalf("default recovery %v, %v: the test no longer sees the stack's own setting", before, err)
	}
	if err := tuneStack(n); err != nil {
		t.Fatal(err)
	}
	var after tcpip.TCPRecovery
	if err := s.TransportProtocolOption(tcp.ProtocolNumber, &after); err != nil || after != 0 {
		t.Fatalf("recovery = %v, %v", after, err)
	}
}
