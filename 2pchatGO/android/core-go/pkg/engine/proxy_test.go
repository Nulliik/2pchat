package engine

import (
	"errors"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"twopchat/core/pkg/preview"
)

func TestProxyCarriesDirectOutsideTheLocalNetwork(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir())
	// Only the proxy knows where this address leads.
	proxy := socksTo(t, b.endpoint)
	if err := a.SetProxy(proxy); err != nil {
		t.Fatal(err)
	}
	if err := b.SetContacts([]Contact{{Fingerprint: a.Fingerprint, Route: Direct}}); err != nil {
		t.Fatal(err)
	}
	if err := a.SetContacts([]Contact{{Fingerprint: b.Fingerprint, Route: Direct, Endpoints: []string{"8.8.8.8:41000"}}}); err != nil {
		t.Fatal(err)
	}
	a.expect(t, "online", func(e Event) bool { return e.Kind == KindPresence && e.State == StateOnline })

	// The session ends with the choice, and never falls back.
	if err := a.SetProxy("127.0.0.1:9"); err != nil {
		t.Fatal(err)
	}
	a.expect(t, "offline", func(e Event) bool { return e.Kind == KindPresence && e.State != StateOnline })
	if err := a.Connect(t.Context(), b.Fingerprint, Direct, "8.8.8.8:41000"); err == nil {
		t.Fatal("connected past the proxy")
	}
	// The local network needs no proxy.
	for deadline := time.Now().Add(10 * time.Second); a.Connect(t.Context(), b.Fingerprint, Direct, b.endpoint()) != nil; {
		// Another attempt of its own may be running.
		if time.Now().After(deadline) {
			t.Fatal("the local network is not reached")
		}
		time.Sleep(20 * time.Millisecond)
	}

	for _, bad := range []string{"127.0.0.1", ":9050", "0.0.0.0:1", "user@host:1", "ho st:1", "[fe80::1%eth0]:1", "1.2.3:4", "host:0", "host:70000", "-a:1"} {
		if err := a.SetProxy(bad); !errors.Is(err, ErrRoute) {
			t.Errorf("%q was accepted", bad)
		}
	}
	for _, good := range []string{"proxy.example:1080", "[2001:db8::1]:1080", "localhost:9050", ""} {
		if err := a.SetProxy(good); err != nil {
			t.Errorf("%q: %v", good, err)
		}
	}
}

func TestProxyCarriesSearches(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	var hosts []string
	tracker := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hosts = append(hosts, r.Host)
		_, _ = w.Write([]byte("d8:intervali60e5:peers0:e"))
	}))
	t.Cleanup(tracker.Close)
	if err := a.SetProxy(socksTo(t, func() string { return strings.TrimPrefix(tracker.URL, "http://") })); err != nil {
		t.Fatal(err)
	}
	// The proxy resolves the name.
	if _, err := a.FindTrackers(Direct, []string{"http://tracker.invalid/announce"}, "n", "c", "", "", 1); err != nil {
		t.Fatal(err)
	}
	if len(hosts) != 1 || hosts[0] != "tracker.invalid" && hosts[0] != "tracker.invalid:80" {
		t.Fatal(hosts)
	}
	if _, err := a.FindTrackers(Direct, []string{"udp://tracker.invalid:80"}, "n", "c", "", "", 2); !errors.Is(err, preview.ErrTracker) {
		t.Fatal(err)
	}
	if _, err := a.FindDHT("127.0.0.1:9", "n", "c", "", 3); !errors.Is(err, preview.ErrDHT) {
		t.Fatal(err)
	}
}

type fakeConn struct {
	net.Conn
	local, remote string
}

func (c fakeConn) LocalAddr() net.Addr  { return &net.TCPAddr{IP: net.ParseIP(c.local), Port: 1} }
func (c fakeConn) RemoteAddr() net.Addr { return &net.TCPAddr{IP: net.ParseIP(c.remote), Port: 2} }

func TestDirectRefusesConnectionsOverTheMesh(t *testing.T) {
	for _, c := range []struct {
		local, remote string
		want          bool
	}{
		{"200:1::1", "201:2::2", true},
		{"3ff::1", "::1", true},
		{"::1", "300::5", true},
		{"127.0.0.1", "127.0.0.1", false},
		{"2.3.4.5", "3.3.3.3", false},
		{"2001:db8::1", "fe80::1", false},
		{"400::1", "100::1", false},
	} {
		if got := overMesh(fakeConn{local: c.local, remote: c.remote}); got != c.want {
			t.Errorf("%+v: %v", c, got)
		}
	}
}
