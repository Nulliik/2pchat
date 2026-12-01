package preview

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"testing"
	"time"
)

func TestCancelledDialCannotInstallPendingHandshake(t *testing.T) {
	first, _ := pairedPreview(t, Direct)
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	_ = listener.(*net.TCPListener).SetDeadline(time.Now().Add(2 * time.Second))
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	dialled := make(chan error, 1)
	go func() { dialled <- first.dial(ctx, listener.Addr().String(), "") }()
	conn, err := listener.Accept()
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	_ = conn.SetReadDeadline(time.Now().Add(time.Second))
	var firstByte [1]byte
	if _, err := io.ReadFull(conn, firstByte[:]); err != nil {
		t.Fatal(err)
	}
	cancel()
	select {
	case err := <-dialled:
		if err == nil || first.Poll().Online {
			t.Fatal("cancelled handshake installed a session")
		}
	case <-time.After(time.Second):
		t.Fatal("cancelled handshake remained active")
	}
}

func TestContactSearchDoesNotFallBack(t *testing.T) {
	const onion = "pg6mmjiyjmcrsslvykfwnntlaru7p5svn6y2ymmju6nubxndf4pscryd.onion"
	for _, test := range []struct {
		route   Route
		address string
	}{
		{Direct, "127.0.0.1:1234"},
		{Direct, "[200::1]:1234"},
		{Mesh, "127.0.0.1:1234"},
		{Mesh, onion + ":1234"},
		{Mesh, "[200::1%eth0]:1234"},
		{Onion, "example.org:1234"},
		{Onion, "[200::1]:1234"},
	} {
		if _, err := presenceAddress(test.route, test.address); !errors.Is(err, ErrPresence) {
			t.Errorf("%s accepted %q: %v", test.route, test.address, err)
		}
	}
	if got, err := presenceAddress(Mesh, "[0200:0000::1]:1234"); got != "[200::1]:1234" || err != nil {
		t.Fatalf("mesh address: %q, %v", got, err)
	}
}

func TestStopContactSearchStopsPendingTorProxyConnection(t *testing.T) {
	first, _ := pairedPreview(t, Onion)
	proxy, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer proxy.Close()
	greeting := make(chan error, 1)
	closed := make(chan error, 1)
	go func() {
		conn, err := proxy.Accept()
		if err != nil {
			greeting <- err
			return
		}
		defer conn.Close()
		_ = conn.SetDeadline(time.Now().Add(3 * time.Second))
		var request [3]byte
		_, err = io.ReadFull(conn, request[:])
		greeting <- err
		_, err = conn.Read(request[:]) // No SOCKS reply until stop cancels the dial.
		closed <- err
	}()
	board := "pg6mmjiyjmcrsslvykfwnntlaru7p5svn6y2ymmju6nubxndf4pscryd.onion:40960"
	local := fmt.Sprintf("sp3k262uwy4r2k3ycr5awluarykdpag6a7y33jxop4cs2lu5uz5sseqd.onion:%d", first.Port)
	if err := first.StartPresence(board, local, proxy.Addr().String()); err != nil {
		t.Fatal(err)
	}
	select {
	case err := <-greeting:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("preview did not use the Tor SOCKS proxy")
	}
	first.StopPresence()
	select {
	case err := <-closed:
		if !errors.Is(err, io.EOF) {
			t.Fatalf("SOCKS connection remained open: %v", err)
		}
	case <-time.After(time.Second):
		t.Fatal("SOCKS connection was not closed")
	}
	if status := first.Poll(); status.Presence != "" || status.Online {
		t.Fatalf("search not stopped: %+v", status)
	}
}
