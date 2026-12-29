// Package engine owns one profile identity and every peer session of that
// profile for the lifetime of the application, independent of any screen.
//
// Security invariants:
//   - Inbound handshakes are accepted only from a saved contact or from a
//     fingerprint the user verified for pairing; the responder rejects others
//     before revealing its identity (session.WithPeerValidator). A member of a
//     group who is not a contact is accepted over Tor only (members.go). While
//     the user lets the device be found by its search address, a stranger is
//     accepted over that route as a request, of which nothing passes until the
//     user accepts it (discover.go).
//   - Outbound handshakes pin the expected fingerprint.
//   - Endpoints pass the route's address-class checks (preview.DialerFor).
//   - Addresses received from a peer are accepted only from its authenticated
//     session, and over an overlay only for that overlay (addresses.go).
//
// The wire format is unchanged: handshake v3, packet v4 and the chat, control
// and endpoint_update frames of the Kotlin client.
package engine

import (
	"context"
	"crypto/ed25519"
	"encoding/base64"
	"errors"
	"net"
	"sync"
	"sync/atomic"
	"time"

	"twopchat/core/pkg/crypto"
	"twopchat/core/pkg/preview"
	"twopchat/core/pkg/session"
)

type Route = preview.Route

const (
	Direct = preview.Direct
	Mesh   = preview.Mesh
	Onion  = preview.Onion
)

var (
	ErrClosed  = errors.New("closed")
	ErrRoute   = errors.New("route")
	ErrPeer    = errors.New("peer")
	ErrOffline = errors.New("offline")
	ErrSend    = errors.New("send")
)

const (
	handshakeTimeout  = 20 * time.Second
	pairingTTL        = 10 * time.Minute
	maxEndpoints      = 16
	maxEndpointLength = 300
)

// Config controls timing; zero values select production defaults.
type Config struct {
	// StateDir keeps the listening ports between runs. Empty keeps ports in
	// memory only.
	StateDir string
	// Keepalive overrides the per-route ping interval and lost-session silence.
	Keepalive func(Route) (time.Duration, time.Duration)
	// Backoff overrides the reconnect delay after a number of failed attempts.
	Backoff func(attempt int) time.Duration
	// TypingTTL is how long a received typing state lasts without a refresh.
	TypingTTL time.Duration
	// Tick is the reconnect scheduler period.
	Tick time.Duration
	// OfflineGrace delays the offline event after a session ends, so a session
	// replaced by a simultaneous dial or a quick reconnect does not flicker.
	// Negative disables the delay.
	OfflineGrace time.Duration
	// AvatarDelay is how long a profile with a picture waits after a session
	// began, longer on overlays.
	AvatarDelay time.Duration
	// ReplaceAfter is the age from which a session gives way to a new inbound
	// one from the same peer. A peer dials only without a session, so an older
	// one is half-open; a younger one may come from simultaneous dials.
	ReplaceAfter time.Duration
	// Groups announces the group capabilities from the start; see OpenGroups.
	Groups bool
}

// Engine is safe for concurrent use.
type Engine struct {
	Fingerprint string

	cfg       Config
	identity  *crypto.IdentityKeyPair
	prekey    *crypto.X25519PrivateKey
	prekeyPub *crypto.X25519PublicKey
	ctx       context.Context
	cancel    context.CancelFunc
	wg        sync.WaitGroup
	bus       *bus

	mu      sync.Mutex
	closed  bool
	routes  map[Route]*routeState
	peers   map[string]*peer
	pairing map[string]time.Time
	waiting []*inbound     // without a proof yet, the oldest first
	local   []string       // own addresses exchanged with connected peers
	proxy   string         // the user's SOCKS5 proxy for Direct, or empty
	allowed map[Route]bool // see SetRoutes; nil allows all
	// upgrades: see SetUpgrades.
	upgrades bool
	mapping  *portMapping
	lookup   *publicLookup // see SetPublicLookup

	prekeyGeneration int
	handshakes       map[[crypto.KeySize]byte]bool // ephemeral keys seen with the prekey
	// See discover.go.
	discover  map[Route]*announcer
	searching map[Route]addressSearch
	declined  map[string]time.Time
	blocked   map[string]bool // see SetBlocked

	files fileTable

	profile    Profile // shown to contacts
	profileSet bool    // SetProfile was called
	profileKey []byte
	shared     map[string]string // peer to profile, both hashed with profileKey

	members    map[string]bool              // see members.go
	signing    map[string]ed25519.PublicKey // of contacts; see identity.go
	signingKey []byte                       // seals them on the disk; nil without groups
	updates    updates
	speech     speechDownloads
	// torGroups are members of groups whose frames go over Tor only. Their sessions
	// stay there.
	torGroups map[string]bool

	traffic   traffic
	linkSlots chan struct{} // see linkpreview.go

	groupHub atomic.Pointer[groups] // see groups.go
	groupsOn atomic.Bool
	// groupAuto: see SetGroupAutoReceive.
	groupAuto atomic.Int64
}

// Open starts an engine for the identity derived from seed. The caller owns
// seed and clears it after Open returns.
func Open(seed []byte, cfg Config) (*Engine, error) {
	id, err := crypto.IdentityKeyPairFromSeed(seed)
	if err != nil {
		return nil, err
	}
	priv, pub, err := crypto.GenerateX25519Keypair()
	if err != nil {
		id.Zeroize()
		return nil, err
	}
	if cfg.Keepalive == nil {
		cfg.Keepalive = preview.KeepaliveFor
	}
	if cfg.Backoff == nil {
		cfg.Backoff = defaultBackoff
	}
	if cfg.TypingTTL <= 0 {
		cfg.TypingTTL = 6 * time.Second
	}
	if cfg.Tick <= 0 {
		cfg.Tick = time.Second
	}
	if cfg.OfflineGrace == 0 {
		cfg.OfflineGrace = 1500 * time.Millisecond
	}
	if cfg.AvatarDelay == 0 {
		cfg.AvatarDelay = 2 * time.Second
	}
	if cfg.ReplaceAfter <= 0 {
		cfg.ReplaceAfter = handshakeTimeout
	}
	ctx, cancel := context.WithCancel(context.Background())
	e := &Engine{
		Fingerprint: id.Fingerprint(), cfg: cfg, identity: id, prekey: priv, prekeyPub: pub,
		ctx: ctx, cancel: cancel, bus: newBus(),
		routes: make(map[Route]*routeState), peers: make(map[string]*peer), pairing: make(map[string]time.Time),
		handshakes: make(map[[crypto.KeySize]byte]bool), linkSlots: make(chan struct{}, maxLinkFetches),
		files: fileTable{in: map[string]*inboundFile{}, out: map[string]*outboundFile{}, slots: map[string]chan struct{}{}},
	}
	e.loadShared()
	e.signing = map[string]ed25519.PublicKey{}
	e.groupsOn.Store(cfg.Groups)
	e.wg.Add(1)
	go e.schedule()
	return e, nil
}

// Close stops listeners, sessions and dials, then clears key material.
func (e *Engine) Close() {
	e.mu.Lock()
	if e.closed {
		e.mu.Unlock()
		return
	}
	e.closed = true
	e.cancel()
	var sessions []*session.Session
	for _, p := range e.peers {
		if p.session != nil {
			sessions = append(sessions, p.session)
		}
		p.stopTyping()
		p.files.Clear()
	}
	routes := e.routes
	e.routes = map[Route]*routeState{}
	e.mu.Unlock()
	for _, r := range routes {
		_ = r.listener.Close()
		if r.child != nil {
			_ = r.child.Close()
		}
	}
	for _, r := range routes {
		if r.finder != nil {
			r.finder.Wait()
		}
	}
	for _, s := range sessions {
		_ = s.Close()
	}
	e.wg.Wait()
	e.closeFiles()
	e.hub().close()
	e.identity.Zeroize()
	crypto.Zeroize(e.prekey[:])
	crypto.Zeroize(e.profileKey)
}

func (e *Engine) sessionOptions(route Route) []session.SessionOption {
	interval, idle := e.cfg.Keepalive(route)
	return []session.SessionOption{
		session.WithPatience(),
		session.WithCapabilities(e.capabilities()),
		session.WithTorTransport(route == Onion),
		session.WithYggdrasilTransport(route == Mesh),
		session.WithKeepalive(interval, idle),
	}
}

// trusted reports whether an inbound handshake from fingerprint may complete
// over route.
func (e *Engine) trusted(fingerprint string, route Route) error {
	e.mu.Lock()
	defer e.mu.Unlock()
	return e.trustedLocked(fingerprint, route)
}

func (e *Engine) trustedLocked(fingerprint string, route Route) error {
	if e.closed {
		return ErrClosed
	}
	if !e.permittedLocked(fingerprint, route) {
		return ErrPeer
	}
	if p := e.peers[fingerprint]; p != nil && p.contact {
		return nil
	}
	if e.pairingLocked(fingerprint) || e.members[fingerprint] || e.requestableLocked(fingerprint, route) {
		return nil
	}
	return ErrPeer
}

// validFingerprint accepts the canonical Base64 form of a 32-byte X25519 key,
// matching preview.Node.Pin.
func validFingerprint(fingerprint string) bool {
	decoded, err := base64.StdEncoding.Strict().DecodeString(fingerprint)
	return err == nil && len(decoded) == 32 && base64.StdEncoding.EncodeToString(decoded) == fingerprint
}

func closeQuietly(conn net.Conn) { _ = conn.Close() }
