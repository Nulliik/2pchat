package dht

import (
	"context"
	"encoding/binary"
	"fmt"
	"net"
	"net/netip"
	"testing"
	"time"

	"github.com/trim21/go-bencode"
)

func TestLookupAndAnnounceWithLocalNode(t *testing.T) {
	node, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	defer node.Close()
	_ = node.SetDeadline(time.Now().Add(4 * time.Second))
	const token = "test token"
	const id = "01234567890123456789"
	hash := [20]byte{1, 2, 3}
	seed := node.LocalAddr().(*net.UDPAddr).AddrPort()
	var published []string
	done := make(chan error, 1)
	go func() {
		var packet [maxDatagram]byte
		for i, method := range []string{"get_peers", "announce_peer", "get_peers", "announce_peer"} {
			n, source, err := node.ReadFromUDP(packet[:])
			if err != nil {
				done <- err
				return
			}
			var request queryMessage
			if err := bencode.Unmarshal(packet[:n], &request); err != nil || request.Method != method ||
				request.Type != "q" || request.Passive != 1 || len(request.Transaction) != 4 ||
				len(request.Args.ID) != 20 || request.Args.InfoHash != string(hash[:]) {
				done <- fmt.Errorf("invalid DHT request for %s: %v", method, err)
				return
			}
			answer := responseMessage{Transaction: request.Transaction, Type: "r", Response: reply{ID: id}}
			if method == "get_peers" {
				answer.Response.Token = token
				answer.Response.Values = append(append([]string(nil), published...), string([]byte{1, 1, 1, 1, 1, 1}))
			} else {
				port := request.Args.Port
				if port != 43001+i/2 || request.Args.Token != token {
					done <- fmt.Errorf("incorrect TCP port or token for %s", method)
					return
				}
				published = append(published, string(binary.BigEndian.AppendUint16([]byte{127, 0, 0, 1}, uint16(port))))
			}
			stale := answer
			stale.Transaction = "stale"
			wrong, _ := bencode.Marshal(stale)
			_, _ = node.WriteToUDP(wrong, source)
			wire, err := bencode.Marshal(answer)
			if err != nil {
				done <- err
				return
			}
			if _, err := node.WriteToUDP(wire, source); err != nil {
				done <- err
				return
			}
		}
		done <- nil
	}()
	first := Search(context.Background(), seed, hash, 43001)
	second := Search(context.Background(), seed, hash, 43002)
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	if first.Responded != 1 || first.Announced != 1 || len(first.Peers) != 0 {
		t.Fatalf("first search: %+v", first)
	}
	if second.Responded != 1 || second.Announced != 1 || len(second.Peers) != 1 ||
		second.Peers[0].String() != "127.0.0.1:43001" {
		t.Fatalf("second search: %+v", second)
	}
}

func TestReferralsExcludeLocalAndDuplicateEndpoints(t *testing.T) {
	id := "01234567890123456789"
	record := func(ip []byte) string { return id + string(append(ip, 26, 225)) }
	message := record([]byte{127, 0, 0, 1}) + record([]byte{100, 64, 0, 1}) +
		record([]byte{192, 168, 1, 2}) + record([]byte{1, 1, 1, 1}) + record([]byte{1, 1, 1, 1})
	got := appendReferrals(nil, make(map[netip.AddrPort]bool), message)
	if len(got) != 1 || got[0].address.String() != "1.1.1.1:6881" {
		t.Fatalf("unexpected referrals: %+v", got)
	}
}

func TestCancelPendingQuery(t *testing.T) {
	node, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	defer node.Close()
	_ = node.SetReadDeadline(time.Now().Add(time.Second))
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	done := make(chan Result, 1)
	go func() { done <- Search(ctx, node.LocalAddr().(*net.UDPAddr).AddrPort(), [20]byte{}, 43001) }()
	var packet [maxDatagram]byte
	if _, _, err := node.ReadFromUDP(packet[:]); err != nil {
		t.Fatal(err)
	}
	cancel()
	select {
	case result := <-done:
		if result.Responded != 0 || result.Announced != 0 {
			t.Fatalf("canceled search returned %+v", result)
		}
	case <-time.After(500 * time.Millisecond):
		t.Fatal("DHT query did not stop after cancellation")
	}
}
