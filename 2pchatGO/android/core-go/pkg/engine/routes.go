package engine

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"math/rand/v2"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"time"

	"twopchat/core/pkg/preview"
	"twopchat/core/pkg/session"
	"twopchat/core/pkg/transport"
)

const portsFile = "engine-ports.json"

type routeState struct {
	route    Route
	listener net.Listener
	port     int
	proxy    string    // loopback SOCKS proxy for outbound overlay dials
	child    io.Closer // job object of the route's process, if supervised
	finder   *preview.Finder
}

// StartRoute listens for peers on route and makes it available for dials.
// Direct listens on all interfaces; overlay routes listen on loopback, where
// the platform's Yggdrasil or Tor adapter forwards inbound streams. The port
// is reused across runs so saved contact addresses stay valid. Calling it for a
// running route only updates the proxy.
//
// An overlay route may start without a proxy: the listener exists so the
// platform can point its Yggdrasil or Tor process at the port, and dials fail
// with ErrRoute until a second call supplies the proxy.
func (e *Engine) StartRoute(route Route, proxy string) (int, error) {
	host := "127.0.0.1"
	switch route {
	case Direct:
		host = ""
	case Mesh, Onion:
		if proxy != "" && !loopbackAddress(proxy) {
			return 0, ErrRoute
		}
	default:
		return 0, ErrRoute
	}
	e.mu.Lock()
	if e.closed {
		e.mu.Unlock()
		return 0, ErrClosed
	}
	if !e.allowedLocked(route) {
		e.mu.Unlock()
		return 0, ErrRoute
	}
	if r := e.routes[route]; r != nil {
		changed := r.proxy != proxy
		r.proxy = proxy
		port := r.port
		e.mu.Unlock()
		if changed {
			e.bus.publish(Event{Kind: KindRoute, Route: route, Port: port, State: routeEventState(proxy, route)})
			e.Nudge()
		}
		return port, nil
	}
	e.mu.Unlock()

	saved := e.savedPorts()
	listener, err := listen(host, saved[route])
	if err != nil {
		return 0, err
	}
	r := &routeState{route: route, listener: listener, port: listener.Addr().(*net.TCPAddr).Port, proxy: proxy}
	if route != Onion {
		r.finder = preview.NewFinder(e.ctx, route, r.port, nil)
	}
	e.mu.Lock()
	if e.closed || e.routes[route] != nil || !e.allowedLocked(route) {
		e.mu.Unlock()
		_ = listener.Close()
		if e.closed {
			return 0, ErrClosed
		}
		return e.StartRoute(route, proxy)
	}
	e.routes[route] = r
	e.wg.Add(1)
	e.mu.Unlock()
	go e.accept(r)
	if saved[route] != r.port {
		saved[route] = r.port
		e.savePorts(saved)
	}
	e.bus.publish(Event{Kind: KindRoute, Route: route, Port: r.port, State: routeEventState(proxy, route)})
	e.Nudge()
	return r.port, nil
}

// SetProxy makes Direct connections outside the local network go through a
// SOCKS5 proxy of the user, or through none if address is empty. They never go
// around it. Direct sessions end: they show an address that the choice concerns.
func (e *Engine) SetProxy(address string) error {
	if address != "" && !preview.ValidProxy(address) {
		return ErrRoute
	}
	e.mu.Lock()
	if e.closed {
		e.mu.Unlock()
		return ErrClosed
	}
	if e.proxy == address {
		e.mu.Unlock()
		return nil
	}
	e.proxy = address
	var sessions []*session.Session
	for _, p := range e.peers {
		if p.session != nil && p.route == Direct {
			sessions = append(sessions, p.session)
		}
	}
	finder := e.routes[Direct]
	e.mu.Unlock()
	if finder != nil {
		finder.finder.Stop(0)
	}
	for _, s := range sessions {
		_ = s.Close()
	}
	e.Nudge()
	return nil
}

func (e *Engine) currentProxy() string {
	e.mu.Lock()
	defer e.mu.Unlock()
	return e.proxy
}

// routeEventState reports an overlay route without a proxy as connecting.
func routeEventState(proxy string, route Route) string {
	if route != Direct && proxy == "" {
		return StateConnecting
	}
	return StateOnline
}

// SuperviseRoute ends the route's process together with the route or the
// engine. Windows only; pid must be a child of this process.
func (e *Engine) SuperviseRoute(route Route, pid uint32) error {
	job, err := preview.SuperviseChild(pid)
	if err != nil {
		return ErrRoute
	}
	e.mu.Lock()
	r := e.routes[route]
	if e.closed || r == nil || r.child != nil {
		e.mu.Unlock()
		_ = job.Close()
		return ErrRoute
	}
	r.child = job
	e.mu.Unlock()
	return nil
}

// StopRoute closes the listener and every session that uses route.
func (e *Engine) StopRoute(route Route) {
	e.mu.Lock()
	r := e.routes[route]
	delete(e.routes, route)
	var sessions []*session.Session
	for _, p := range e.peers {
		if p.session != nil && p.route == route {
			sessions = append(sessions, p.session)
		}
		if st := p.dials[route]; st != nil && st.active && st.cancel != nil {
			st.cancel()
		}
	}
	e.mu.Unlock()
	if r == nil {
		return
	}
	_ = r.listener.Close()
	if r.child != nil {
		_ = r.child.Close()
	}
	if r.finder != nil {
		r.finder.Stop(0)
	}
	e.stopSearches(route)
	for _, s := range sessions {
		_ = s.Close()
	}
	e.bus.publish(Event{Kind: KindRoute, Route: route, State: StateOffline})
}

// A route's port is part of the addresses that contacts saved, so it changes
// only when it cannot be had. A new one comes from below the ranges that
// Windows (49152 and up) and Linux and Android (32768 and up) give outgoing
// connections: one of those holding the port at the next start would change
// the address.
const (
	firstRoutePort = 20000
	lastRoutePort  = 32767
	routePortTries = 32
	// The previous run, or its Yggdrasil or Tor process, may still be ending.
	rebindWait  = 3 * time.Second
	rebindPause = 100 * time.Millisecond
)

func listen(host string, port int) (net.Listener, error) {
	if port > 0 {
		deadline := time.Now().Add(rebindWait)
		for {
			if l, err := net.Listen("tcp", net.JoinHostPort(host, strconv.Itoa(port))); err == nil {
				return l, nil
			}
			if time.Now().After(deadline) {
				break
			}
			time.Sleep(rebindPause)
		}
	}
	for range routePortTries {
		port := firstRoutePort + rand.IntN(lastRoutePort-firstRoutePort+1)
		if l, err := net.Listen("tcp", net.JoinHostPort(host, strconv.Itoa(port))); err == nil {
			return l, nil
		}
	}
	return net.Listen("tcp", net.JoinHostPort(host, "0"))
}

func (e *Engine) accept(r *routeState) {
	defer e.wg.Done()
	for {
		conn, err := r.listener.Accept()
		if err != nil {
			var ne net.Error
			if errors.As(err, &ne) && ne.Timeout() {
				continue
			}
			return
		}
		if r.route == Direct && overMesh(conn) {
			closeQuietly(conn)
			continue
		}
		in := e.admit(conn)
		if in == nil {
			closeQuietly(conn)
			continue
		}
		go func() {
			defer e.wg.Done()
			e.acceptOne(r.route, in)
		}()
	}
}

func (e *Engine) acceptOne(route Route, in *inbound) {
	defer e.proven(in)
	started := time.Now()
	// Engine shutdown interrupts a handshake in progress.
	stop := context.AfterFunc(e.ctx, func() { closeQuietly(in.conn) })
	defer stop()
	timeout := handshakeTimeout
	if route == Direct {
		timeout = inboundDirect
	}
	e.mu.Lock()
	priv, pub, generation := e.prekey, e.prekeyPub, e.prekeyGeneration
	e.mu.Unlock()
	options := append(e.sessionOptions(route), session.WithPeerValidator(func(peer string) error { return e.trusted(peer, route) }),
		session.WithReplayGuard(func(ephemeral []byte) error {
			err := e.takeHandshake(ephemeral, generation)
			if err == nil {
				e.proven(in)
			}
			return err
		}))
	s, err := session.NewSession(e.metered(in.conn, route), false, e.identity, priv, pub, "", timeout, options...)
	if err != nil {
		return
	}
	if !e.confirm(s, route) {
		_ = s.Close()
		return
	}
	e.adopt(s, route, false, "", dialContact, started)
}

// overMesh reports whether a connection came over a Yggdrasil interface of the
// system, where Direct listens as well. As a Direct session it would carry
// addresses of other networks.
func overMesh(conn net.Conn) bool {
	for _, addr := range []net.Addr{conn.LocalAddr(), conn.RemoteAddr()} {
		if ip, ok := addr.(*net.TCPAddr); ok && len(ip.IP) == net.IPv6len && ip.IP[0]&0xfe == 2 {
			return true
		}
	}
	return false
}

func loopbackAddress(address string) bool {
	address, _ = transport.SplitProxyAuth(address)
	host, port, err := net.SplitHostPort(address)
	if err != nil || host != "127.0.0.1" {
		return false
	}
	n, err := strconv.Atoi(port)
	return err == nil && n > 0 && n <= 65535 && strconv.Itoa(n) == port
}

func (e *Engine) savedPorts() map[Route]int {
	ports := map[Route]int{}
	if e.cfg.StateDir == "" {
		return ports
	}
	data, err := os.ReadFile(filepath.Join(e.cfg.StateDir, portsFile))
	if err != nil || len(data) > 4096 {
		return ports
	}
	var stored map[Route]int
	if json.Unmarshal(data, &stored) != nil {
		return ports
	}
	for _, route := range []Route{Direct, Mesh, Onion} {
		if port := stored[route]; port > 0 && port <= 65535 {
			ports[route] = port
		}
	}
	return ports
}

func (e *Engine) savePorts(ports map[Route]int) {
	if data, err := json.Marshal(ports); err == nil {
		e.saveState(portsFile, data)
	}
}

// saveState replaces a file of the state directory.
func (e *Engine) saveState(file string, data []byte) bool {
	if e.cfg.StateDir == "" {
		return false
	}
	tmp, err := os.CreateTemp(e.cfg.StateDir, ".engine-*")
	if err != nil {
		return false
	}
	name := tmp.Name()
	_, err = tmp.Write(data)
	if closeErr := tmp.Close(); err == nil {
		err = closeErr
	}
	if err == nil {
		err = os.Rename(name, filepath.Join(e.cfg.StateDir, file))
	}
	if err != nil {
		_ = os.Remove(name)
	}
	return err == nil
}
