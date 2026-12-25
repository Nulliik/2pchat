package preview

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"fmt"
	"net"
	"net/netip"
	"testing"
	"time"

	"twopchat/core/pkg/discovery"
)

func TestMeshUDPTrackerRequiresLocalRelay(t *testing.T) {
	const endpoint = "udp://[200::1]:6969/announce"
	if _, err := parseTracker(Mesh, endpoint, TrackerProxies{UDP: "192.168.0.1:5555"}); !errors.Is(err, ErrTracker) {
		t.Fatalf("accepted external relay: %v", err)
	}
	target, err := parseTracker(Mesh, endpoint, TrackerProxies{})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := target.announce(context.Background(), [20]byte{}, [20]byte{}, 1234); !errors.Is(err, ErrTracker) {
		t.Fatalf("expected no UDP connection without a relay: %v", err)
	}
}

func TestMeshUDPTrackerUsesYUDPAndReadsIPv6Peers(t *testing.T) {
	first, _ := pairedPreview(t, Mesh)
	loopback, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	defer loopback.Close()
	_ = loopback.SetDeadline(time.Now().Add(2 * time.Second))
	result := make(chan error, 1)
	go func() { result <- emulateUDPTrackerRelay(loopback, first.Port, nil) }()
	peers, err := first.FindTrackers([]string{"udp://[200::1]:6969/announce"}, "contact", "fixture", "",
		TrackerProxies{UDP: loopback.LocalAddr().String()}, 1)
	if err != nil || peers.Responded != 1 || len(peers.Peers) != 1 || peers.Peers[0] != "[200::2]:41300" {
		t.Fatalf("unexpected tracker result: %+v (%v)", peers, err)
	}
	if err := <-result; err != nil {
		t.Fatal(err)
	}
}

// The relay of the application asks for its secret in each datagram.
func TestMeshUDPTrackerSendsTheRelaySecret(t *testing.T) {
	first, _ := pairedPreview(t, Mesh)
	loopback, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	defer loopback.Close()
	_ = loopback.SetDeadline(time.Now().Add(2 * time.Second))
	token := []byte("0123456789abcdef")
	result := make(chan error, 1)
	go func() { result <- emulateUDPTrackerRelay(loopback, first.Port, token) }()
	relay := hex.EncodeToString(token) + "@" + loopback.LocalAddr().String()
	peers, err := first.FindTrackers([]string{"udp://[200::1]:6969/announce"}, "contact", "fixture", "",
		TrackerProxies{UDP: relay}, 1)
	if err != nil || peers.Responded != 1 || len(peers.Peers) != 1 {
		t.Fatalf("unexpected tracker result: %+v (%v)", peers, err)
	}
	if err := <-result; err != nil {
		t.Fatal(err)
	}
	// A malformed secret is never sent in the clear instead.
	if _, err := parseTracker(Mesh, "udp://[200::1]:6969/announce", TrackerProxies{UDP: "zz@" + loopback.LocalAddr().String()}); err != nil {
		t.Fatal(err)
	}
	if _, err := first.FindTrackers([]string{"udp://[200::1]:6969/announce"}, "contact", "fixture", "",
		TrackerProxies{UDP: "zz@" + loopback.LocalAddr().String()}, 2); err == nil {
		t.Fatal("a malformed relay secret was accepted")
	}
}

func emulateUDPTrackerRelay(local *net.UDPConn, port int, token []byte) error {
	var packet [256]byte
	expected := netip.MustParseAddrPort("[200::1]:6969")
	var client netip.AddrPort
	for index, length := range []int{16, 98} {
		n, from, err := local.ReadFromUDPAddrPort(packet[:])
		if err != nil {
			return err
		}
		magic, header := "YUDP", 4
		if token != nil {
			magic, header = "YUDK", 4+len(token)
		}
		if n != header+18+length || string(packet[:4]) != magic || !bytes.Equal(packet[4:header], token) ||
			netip.AddrPortFrom(netip.AddrFrom16([16]byte(packet[header:header+16])),
				binary.BigEndian.Uint16(packet[header+16:header+18])) != expected {
			return errors.New("invalid UDP relay envelope")
		}
		query := packet[header+18 : n]
		action := binary.BigEndian.Uint32(query[8:12])
		response := binary.BigEndian.AppendUint32(nil, action)
		response = append(response, query[12:16]...)
		if index == 0 && action == uint32(discovery.ActionConnect) {
			client = from
			response = binary.BigEndian.AppendUint64(response, 10)
		} else if index == 1 && action == uint32(discovery.ActionAnnounce) && from == client &&
			binary.BigEndian.Uint64(query[:8]) == 10 && int(binary.BigEndian.Uint16(query[96:98])) == port {
			response = binary.BigEndian.AppendUint32(response, 60)
			response = append(response, make([]byte, 8)...)
			address := netip.MustParseAddr("200::2").As16()
			response = binary.BigEndian.AppendUint16(append(response, address[:]...), 41300)
		} else {
			return fmt.Errorf("unexpected tracker action %d", action)
		}
		if _, err := local.WriteToUDPAddrPort(response, from); err != nil {
			return err
		}
	}
	return nil
}
