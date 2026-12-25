package engine

import (
	"net"
	"strconv"
	"testing"
	"time"
)

// A new route port is never one that outgoing connections are given.
func TestNewRoutePortIsBelowDynamicRanges(t *testing.T) {
	n := startNode(t, newSeed(t), t.TempDir())
	mesh, err := n.StartRoute(Mesh, "")
	if err != nil {
		t.Fatal(err)
	}
	for _, port := range []int{n.port, mesh} {
		if port < firstRoutePort || port > lastRoutePort {
			t.Fatalf("port %d is outside %d-%d", port, firstRoutePort, lastRoutePort)
		}
	}
}

// Contacts saved this device's address with the port: a port that is busy for
// a moment, as while the previous run ends, is waited for, not replaced.
func TestSavedRoutePortIsWaitedFor(t *testing.T) {
	seed, dir := newSeed(t), t.TempDir()
	first := startNode(t, seed, dir)
	mesh, err := first.StartRoute(Mesh, "")
	if err != nil {
		t.Fatal(err)
	}
	first.Close()
	held, err := net.Listen("tcp", net.JoinHostPort("127.0.0.1", strconv.Itoa(mesh)))
	if err != nil {
		t.Fatal(err)
	}
	go func() {
		time.Sleep(time.Second)
		_ = held.Close()
	}()
	second := startNode(t, seed, dir)
	if second.port != first.port {
		t.Fatalf("direct port changed: %d, then %d", first.port, second.port)
	}
	again, err := second.StartRoute(Mesh, "")
	if err != nil || again != mesh {
		t.Fatalf("mesh port changed: %d, then %d (%v)", mesh, again, err)
	}
}
