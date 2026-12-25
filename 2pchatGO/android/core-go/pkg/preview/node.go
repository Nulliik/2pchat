// Package preview exposes one manually paired text session for the Flutter client.
package preview

import (
	"context"
	"encoding/base64"
	"errors"
	"io"
	"net"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
	"unicode/utf8"

	"twopchat/core/pkg/crypto"
	"twopchat/core/pkg/session"
	"twopchat/core/pkg/transport"
)

type Route string

const (
	Direct  Route = "direct"
	Mesh    Route = "yggdrasil"
	Onion   Route = "tor"
	maxText       = 16000
	// maxEvents bounds received chat events waiting for Poll. A full buffer
	// pauses this reader; the session inbox and TCP apply backpressure
	// instead of the old behaviour of closing the session.
	maxEvents = 256
)

var (
	ErrRoute   = errors.New("route")
	ErrPeer    = errors.New("peer")
	ErrOffline = errors.New("offline")
	ErrBusy    = errors.New("busy")
	ErrText    = errors.New("text")
	ErrConnect = errors.New("connect")
	ErrSend    = errors.New("send")
	ErrProfile = errors.New("profile")
)

type Status struct {
	Online       bool              `json:"online"`
	Closed       bool              `json:"closed,omitempty"`
	Messages     []string          `json:"messages,omitempty"`
	Delivery     []DeliveryEvent   `json:"delivery,omitempty"`
	Presence     string            `json:"presence,omitempty"`
	IncomingFile *AttachmentStatus `json:"incomingFile,omitempty"`
	OutgoingFile *AttachmentStatus `json:"outgoingFile,omitempty"`
}

// Node owns the listener, in-memory keys and one authenticated peer on a route.
type Node struct {
	Route       Route
	Fingerprint string
	Port        int
	listener    net.Listener
	identity    *crypto.IdentityKeyPair
	prekey      *crypto.X25519PrivateKey
	prekeyPub   *crypto.X25519PublicKey
	ctx         context.Context
	cancel      context.CancelFunc
	wg          sync.WaitGroup
	mu          sync.Mutex
	closed      bool
	peer        string
	active      *session.Session
	routeChild  io.Closer
	initiator   bool
	pending     map[net.Conn]struct{}
	dialing     bool
	presence    *contactSearch
	searchEnded bool
	events      chan receivedChat
	attachments attachmentState
	sendMu      sync.Mutex
	startedAt   time.Time
	lastPoll    atomic.Int64

	finder *Finder
}

func Open(route Route) (*Node, error) {
	return open(route, crypto.GenerateIdentityKeyPair)
}

// OpenWithSeed uses a seed restored by the application's platform key store.
// The caller owns the seed and clears it after this call.
func OpenWithSeed(route Route, seed []byte) (*Node, error) {
	return open(route, func() (*crypto.IdentityKeyPair, error) {
		return crypto.IdentityKeyPairFromSeed(seed)
	})
}

func open(route Route, identity func() (*crypto.IdentityKeyPair, error)) (*Node, error) {
	listenHost := "127.0.0.1"
	switch route {
	case Direct:
		listenHost = ""
	case Mesh, Onion:
	default:
		return nil, ErrRoute
	}
	id, err := identity()
	if err != nil {
		return nil, err
	}
	priv, pub, err := crypto.GenerateX25519Keypair()
	if err != nil {
		id.Zeroize()
		return nil, err
	}
	listener, err := net.Listen("tcp", net.JoinHostPort(listenHost, "0"))
	if err != nil {
		id.Zeroize()
		crypto.Zeroize(priv[:])
		return nil, err
	}
	ctx, cancel := context.WithCancel(context.Background())
	n := &Node{Route: route, Fingerprint: id.Fingerprint(), Port: listener.Addr().(*net.TCPAddr).Port,
		listener: listener, identity: id, prekey: priv, prekeyPub: pub, ctx: ctx, cancel: cancel,
		pending: make(map[net.Conn]struct{}), events: make(chan receivedChat, maxEvents), startedAt: time.Now()}
	n.finder = NewFinder(ctx, route, n.Port, func() bool {
		n.mu.Lock()
		defer n.mu.Unlock()
		return n.closed || n.active != nil && n.active.IsOnline()
	})
	n.wg.Add(1)
	go n.accept()
	go n.expireWithoutUI()
	return n, nil
}

func (n *Node) expireWithoutUI() {
	ticker := time.NewTicker(10 * time.Second)
	defer ticker.Stop()
	for {
		select {
		case <-n.ctx.Done():
			return
		case <-ticker.C:
			if time.Since(n.startedAt)-time.Duration(n.lastPoll.Load()) >= 45*time.Second {
				n.Close()
				return
			}
		}
	}
}

func (n *Node) Pin(peer string) error {
	decoded, err := base64.StdEncoding.Strict().DecodeString(peer)
	if err != nil || len(decoded) != 32 || base64.StdEncoding.EncodeToString(decoded) != peer || peer == n.Fingerprint {
		return ErrPeer
	}
	n.mu.Lock()
	defer n.mu.Unlock()
	if n.closed {
		return ErrOffline
	}
	if n.peer != "" && n.peer != peer {
		return ErrPeer
	}
	n.peer = peer
	return nil
}

func (n *Node) accept() {
	defer n.wg.Done()
	for {
		conn, err := n.listener.Accept()
		if err != nil {
			return
		}
		n.mu.Lock()
		if n.closed || n.peer == "" || len(n.pending) >= 4 || (n.active != nil && n.active.IsOnline()) {
			n.mu.Unlock()
			_ = conn.Close()
			continue
		}
		n.pending[conn] = struct{}{}
		peer := n.peer
		n.wg.Add(1)
		n.mu.Unlock()
		go func() {
			defer n.wg.Done()
			_ = n.handshake(conn, peer, false, nil)
		}()
	}
}

func (n *Node) Dial(endpoint, localProxy string) error {
	return n.dial(n.ctx, endpoint, localProxy)
}

func (n *Node) dial(ctx context.Context, endpoint, localProxy string) error {
	dialer, timeout, err := routeDialer(n.Route, endpoint, localProxy)
	if err != nil {
		return err
	}
	n.mu.Lock()
	if n.closed || n.peer == "" || ctx.Err() != nil {
		n.mu.Unlock()
		return ErrOffline
	}
	if n.active != nil && n.active.IsOnline() {
		n.mu.Unlock()
		return nil
	}
	if n.dialing {
		n.mu.Unlock()
		return ErrBusy
	}
	n.dialing = true
	peer := n.peer
	n.wg.Add(1)
	n.mu.Unlock()
	defer n.wg.Done()
	defer func() { n.mu.Lock(); n.dialing = false; n.mu.Unlock() }()
	connect, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	conn, err := dialer.DialContext(connect, "tcp", endpoint)
	if err != nil {
		return ErrConnect
	}
	n.mu.Lock()
	if n.closed || ctx.Err() != nil {
		n.mu.Unlock()
		_ = conn.Close()
		return ErrOffline
	}
	n.pending[conn] = struct{}{}
	n.mu.Unlock()
	handoff := context.AfterFunc(ctx, func() { _ = conn.Close() })
	defer handoff()
	return n.handshake(conn, peer, true, handoff)
}

func routeDialer(route Route, endpoint, localProxy string) (*transport.AdaptiveDialer, time.Duration, error) {
	host, port, err := net.SplitHostPort(endpoint)
	if err != nil || !validPort(port) {
		return nil, 0, ErrRoute
	}
	class, err := transport.ClassifyEndpoint(endpoint)
	if err != nil {
		return nil, 0, ErrRoute
	}
	dialer := transport.NewAdaptiveDialer("", false, 12*time.Second)
	timeout := 15 * time.Second
	switch route {
	case Direct:
		if net.ParseIP(host) == nil || !class.IsDirect() {
			return nil, 0, ErrRoute
		}
		dialer.SetPolicy(transport.NetworkPolicy{AllowLAN: true, AllowWAN: true})
	case Mesh, Onion:
		if !isLoopbackProxy(localProxy) {
			return nil, 0, ErrRoute
		}
		if route == Mesh && class == transport.TransportYggdrasil {
			dialer.SetPolicy(transport.NetworkPolicy{AllowYggdrasil: true})
			dialer.SetYggdrasilConfig(transport.YggdrasilModeProxy, localProxy)
		} else if route == Onion && class == transport.TransportTor {
			dialer.SetPolicy(transport.PolicyTorStrict)
			dialer.SetTorProxy(true, localProxy)
			// Tor itself gives up after 120 s. Through bridges a first connection to
			// an onion service can take most of that.
			timeout = 125 * time.Second
		} else {
			return nil, 0, ErrRoute
		}
	default:
		return nil, 0, ErrRoute
	}
	return dialer, timeout, nil
}

func isLoopbackProxy(address string) bool {
	address, _ = transport.SplitProxyAuth(address)
	host, port, err := net.SplitHostPort(address)
	return err == nil && host == "127.0.0.1" && validPort(port)
}

func validPort(port string) bool {
	number, err := strconv.Atoi(port)
	return err == nil && number > 0 && number <= 65535 && strconv.Itoa(number) == port
}

type writeBoundConn struct{ net.Conn }

func (c writeBoundConn) Write(data []byte) (int, error) {
	if err := c.SetWriteDeadline(time.Now().Add(15 * time.Second)); err != nil {
		return 0, err
	}
	return c.Conn.Write(data)
}

func (n *Node) handshake(conn net.Conn, peer string, initiator bool, handoff func() bool) error {
	defer func() { n.mu.Lock(); delete(n.pending, conn); n.mu.Unlock() }()
	// Both sides require the manually supplied fingerprint, including before a
	// responder exposes its public identity in a handshake reply.
	s, err := session.NewSession(writeBoundConn{conn}, initiator, n.identity, n.prekey, n.prekeyPub,
		peer, 20*time.Second, session.WithTorTransport(n.Route == Onion), session.WithYggdrasilTransport(n.Route == Mesh),
		session.WithKeepalive(keepaliveFor(n.Route)))
	if err != nil {
		_ = conn.Close()
		return ErrConnect
	}
	n.mu.Lock()
	if n.closed || handoff != nil && !handoff() {
		n.mu.Unlock()
		_ = s.Close()
		return ErrOffline
	}
	previous := n.active
	preferInitiator := n.Fingerprint < peer
	if previous != nil && previous.IsOnline() && (n.initiator == preferInitiator || initiator != preferInitiator) {
		n.mu.Unlock()
		_ = s.Close()
		return nil
	}
	n.attachments.clear()
	n.active, n.initiator = s, initiator
	n.wg.Add(1)
	n.mu.Unlock()
	if previous != nil {
		_ = previous.Close()
	}
	go n.receive(s)
	if initiator {
		// The engine takes a session once a frame proves that it is not a
		// recording of one.
		go func() {
			_, _ = s.SendReliable(map[string]any{"type": string(session.TypeStatus), "state": "online"})
		}()
	}
	return nil
}

func (n *Node) receive(s *session.Session) {
	defer n.wg.Done()
	defer s.Close()
	for msg := range s.Messages() {
		if _, attachment := msg[attachmentField]; attachment {
			n.receiveAttachment(s, msg)
			continue
		}
		chat, ok := decodeChat(msg)
		if !ok {
			continue
		}
		n.mu.Lock()
		current := !n.closed && n.active == s
		n.mu.Unlock()
		if !current {
			return
		}
		select {
		case n.events <- chat:
		case <-n.ctx.Done():
			return
		}
	}
}

// keepaliveFor returns the ping interval and the silence after which a session
// counts as lost. Overlay routes get longer budgets for mesh gaps and Tor
// circuit rebuilds; see YggdrasilAckTimeout in pkg/session.
func keepaliveFor(route Route) (time.Duration, time.Duration) {
	switch route {
	case Mesh:
		return 30 * time.Second, 3 * time.Minute
	case Onion:
		return 30 * time.Second, 2 * time.Minute
	default:
		return 15 * time.Second, 45 * time.Second
	}
}

func validText(text string) bool {
	return len(text) <= maxText && utf8.ValidString(text) && strings.TrimSpace(text) != ""
}

func (n *Node) Send(text string) error {
	if !validText(text) {
		return ErrText
	}
	return n.sendChat(map[string]any{"body": text, "timestamp": time.Now().Unix()})
}

func (n *Node) sendChat(fields map[string]any) error {
	if !n.sendMu.TryLock() {
		return ErrBusy
	}
	defer n.sendMu.Unlock()
	n.mu.Lock()
	s := n.active
	if n.closed || s == nil || !s.IsOnline() {
		n.mu.Unlock()
		return ErrOffline
	}
	n.wg.Add(1)
	n.mu.Unlock()
	defer n.wg.Done()
	fields["type"] = string(session.TypeChat)
	if _, err := s.SendReliable(fields); err != nil {
		return ErrSend
	}
	return nil
}

func (n *Node) Poll() Status {
	n.lastPoll.Store(int64(time.Since(n.startedAt)))
	n.mu.Lock()
	status := Status{Online: !n.closed && n.active != nil && n.active.IsOnline(), Closed: n.closed}
	n.attachments.expire(status.Online)
	if incoming := n.attachments.in.AttachmentStatus; incoming.ID != "" {
		status.IncomingFile = &incoming
	}
	if outgoing := n.attachments.out.AttachmentStatus; outgoing.ID != "" {
		status.OutgoingFile = &outgoing
	}
	if n.presence != nil {
		status.Presence = "searching"
	} else if n.searchEnded {
		status.Presence = "timeout"
	}
	n.mu.Unlock()
	for range maxEvents {
		select {
		case message := <-n.events:
			if message.delivery != nil {
				status.Delivery = append(status.Delivery, *message.delivery)
			} else {
				status.Messages = append(status.Messages, message.text)
			}
		default:
			return status
		}
	}
	return status
}

func (n *Node) Close() {
	n.mu.Lock()
	if n.closed {
		n.mu.Unlock()
		return
	}
	n.closed = true
	n.attachments.clear()
	n.cancel()
	_ = n.listener.Close()
	for conn := range n.pending {
		_ = conn.Close()
	}
	active := n.active
	child := n.routeChild
	n.routeChild = nil
	n.mu.Unlock()
	if child != nil {
		_ = child.Close()
	}
	if active != nil {
		_ = active.Close()
	}
	n.wg.Wait()
	n.finder.Wait()
	n.identity.Zeroize()
	crypto.Zeroize(n.prekey[:])
}
