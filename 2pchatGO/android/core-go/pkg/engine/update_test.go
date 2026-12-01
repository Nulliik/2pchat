package engine

import (
	"context"
	"errors"
	"net"
	"testing"

	"twopchat/core/pkg/update"
)

// How the internet is reached follows the routes of the user.
func TestUpdatesFollowTheRoutes(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	dialed := make(chan string, 8)
	listen := func(name string) string {
		l, err := net.Listen("tcp", "127.0.0.1:0")
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = l.Close() })
		go func() {
			for {
				c, err := l.Accept()
				if err != nil {
					return
				}
				dialed <- name
				_ = c.Close()
			}
		}()
		return l.Addr().String()
	}
	site, proxy, tor := listen("site"), listen("proxy"), listen("tor")
	via := func(hidden bool) string {
		dial, err := a.updateDial(hidden)
		if err != nil {
			return err.Error()
		}
		if c, err := dial(context.Background(), "tcp", site); err == nil {
			_ = c.Close()
		}
		return <-dialed
	}
	want := func(what string, hidden bool, name string) {
		t.Helper()
		if got := via(hidden); got != name {
			t.Errorf("%s: %s, want %s", what, got, name)
		}
	}
	want("nothing chosen", false, "site")
	want("hidden without Tor", true, ErrRoute.Error())
	if err := a.SetProxy(proxy); err != nil {
		t.Fatal(err)
	}
	want("a proxy", false, "proxy")
	if _, err := a.StartRoute(Onion, ""); err != nil {
		t.Fatal(err)
	}
	want("Tor not ready", true, ErrRoute.Error())
	if _, err := a.StartRoute(Onion, tor); err != nil {
		t.Fatal(err)
	}
	want("hidden", true, "tor")
	want("a proxy and Tor", false, "proxy")
	if err := a.SetRoutes([]Route{Mesh, Onion}); err != nil {
		t.Fatal(err)
	}
	want("no direct route", false, "tor")
	if err := a.SetRoutes([]Route{Mesh}); err != nil {
		t.Fatal(err)
	}
	want("Yggdrasil only", false, ErrRoute.Error())
	want("Yggdrasil only, hidden", true, ErrRoute.Error())
	if _, err := a.DownloadUpdate(t.TempDir(), false); !errors.Is(err, ErrRoute) {
		t.Error(err)
	}
	if err := a.UnpackUpdate("x", t.TempDir()); !errors.Is(err, update.ErrUpdate) {
		t.Error(err)
	}
	a.Close()
	want("closed", false, ErrClosed.Error())
}
