package engine

import (
	"context"
	"errors"
	"net/netip"
	"strconv"
	"sync/atomic"
	"testing"
	"time"
)

func TestPublicAddressIsAskedOnlyOnRequest(t *testing.T) {
	var asked atomic.Int32
	var answer atomic.Pointer[netip.Addr]
	set := func(ip string) { addr := netip.MustParseAddr(ip); answer.Store(&addr) }
	set("198.51.101.7")
	before, gap := askPublicAddress, publicGap
	askPublicAddress = func(_ context.Context, server string) (netip.Addr, error) {
		asked.Add(1)
		if server == stunServers[0] {
			return netip.Addr{}, errors.New("blocked")
		}
		return *answer.Load(), nil
	}
	publicGap = 100 * time.Millisecond
	a := startNode(t, newSeed(t), t.TempDir())
	defer func() { a.Close(); askPublicAddress, publicGap = before, gap }()
	a.Nudge()
	if a.PublicEndpoint() != "" || asked.Load() != 0 {
		t.Fatal("asked without permission")
	}
	a.SetPublicLookup(true)
	a.SetPublicLookup(true)
	// The next server answers when the first does not.
	want := "198.51.101.7:" + strconv.Itoa(a.port)
	until(t, 5*time.Second, want, func() bool { return a.PublicEndpoint() == want })
	set("100.64.1.1")
	a.Nudge()
	until(t, 5*time.Second, "no shared address", func() bool { return a.PublicEndpoint() == "" })
	// The servers would see this device in spite of the proxy.
	if err := a.SetProxy("127.0.0.1:9"); err != nil {
		t.Fatal(err)
	}
	time.Sleep(3 * publicGap)
	count := asked.Load()
	a.Nudge()
	time.Sleep(3 * publicGap)
	if asked.Load() != count {
		t.Fatal("asked past the proxy")
	}
	if err := a.SetRoutes([]Route{Mesh}); err != nil {
		t.Fatal(err)
	}
	a.SetPublicLookup(true)
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.lookup != nil {
		t.Fatal("asked although Direct is not allowed")
	}
}
