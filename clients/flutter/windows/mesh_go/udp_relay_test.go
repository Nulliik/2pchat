package main

import (
	"encoding/binary"
	"net"
	"net/netip"
	"testing"
	"time"
)

func TestYUDPValidation(t *testing.T) {
	valid := udpFrame("[200::1]:6969", "tracker")
	target, payload := parseYUDP(valid)
	if target.String() != "[200::1]:6969" || string(payload) != "tracker" {
		t.Fatalf("unexpected frame result: %s %q", target, payload)
	}
	for _, malformed := range [][]byte{
		valid[:22],
		append([]byte("NOPE"), valid[4:]...),
		udpFrame("[2001:db8::1]:6969", "tracker"),
		udpFrame("[200::1]:0", "tracker"),
		udpFrame("[200::1]:6969", string(make([]byte, maxUDPPayload+1))),
	} {
		if destination, _ := parseYUDP(malformed); destination.IsValid() {
			t.Errorf("accepted malformed or out-of-route datagram to %s", destination)
		}
	}
}

func TestUDPRelayReusesFlowAcrossDatagrams(t *testing.T) {
	relay := listenUDP(t)
	tracker := listenUDP(t)
	_ = tracker.SetDeadline(time.Now().Add(2 * time.Second))
	finished := make(chan error, 1)
	go func() {
		finished <- serveUDPRelay(relay, func(target netip.AddrPort) (net.Conn, error) {
			if target.String() != "[200::1]:6969" {
				t.Errorf("unexpected mesh destination: %s", target)
			}
			return net.DialUDP("udp4", nil, tracker.LocalAddr().(*net.UDPAddr))
		})
	}()
	defer func() { _ = relay.Close(); <-finished }()
	client, err := net.DialUDP("udp4", nil, relay.LocalAddr().(*net.UDPAddr))
	if err != nil {
		t.Fatal(err)
	}
	defer client.Close()
	_ = client.SetDeadline(time.Now().Add(2 * time.Second))
	var previous netip.AddrPort
	var data [128]byte
	for _, request := range []string{"connect", "announce"} {
		if _, err := client.Write(udpFrame("[200::1]:6969", request)); err != nil {
			t.Fatal(err)
		}
		n, sender, err := tracker.ReadFromUDPAddrPort(data[:])
		if err != nil || string(data[:n]) != request || previous.IsValid() && sender != previous {
			t.Fatalf("mesh flow changed or received invalid data: %s %q %v", sender, data[:n], err)
		}
		previous = sender
		if _, err := tracker.WriteToUDPAddrPort([]byte("ack"), sender); err != nil {
			t.Fatal(err)
		}
		n, err = client.Read(data[:])
		if err != nil || string(data[:n]) != "ack" {
			t.Fatalf("UDP reply: %q %v", data[:n], err)
		}
	}
}

func listenUDP(t *testing.T) *net.UDPConn {
	t.Helper()
	conn, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = conn.Close() })
	return conn
}

func udpFrame(address, data string) []byte {
	target := netip.MustParseAddrPort(address)
	ip := target.Addr().As16()
	frame := append([]byte("YUDP"), ip[:]...)
	frame = binary.BigEndian.AppendUint16(frame, target.Port())
	return append(frame, data...)
}
