package session

import (
	"context"
	crand "crypto/rand"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
	"twopchat/core/pkg/crypto"
	"twopchat/core/pkg/diagnostics"
	"twopchat/core/pkg/discovery"
	"twopchat/core/pkg/protocol"
	"twopchat/core/pkg/transport"
)

// EventCallbacks defines JNI/Kotlin callback hooks for networking events.
type EventCallbacks struct {
	// Only an authenticated outbound route can report success. Incoming socket
	// source ports and relay endpoints are never advertised as reusable routes.
	OnEndpointResult func(peerFP, endpoint string, success bool)
	// seq is a monotonic event sequence issued under a single mutex at
	// emission time. Receivers MUST treat seq==0 as unordered and reject
	// any event whose seq is not greater than the last accepted seq.
	OnPeerConnected    func(peerFP, endpoint string, seq uint64)
	OnPeerDisconnected func(peerFP, reason string, seq uint64)
	OnMessageReceived  func(peerFP string, payload []byte, messageID string)
	OnError            func(code int, message string)
	OnFileProgress     func(peerFP string, messageID string, transferred int64, total int64, speedKbps float64)
}

const (
	maxConcurrentHandshakes = 16
	ipRateLimitWindow       = 5 * time.Second
	maxHandshakesPerWindow  = 10
)

type ipRateLimiter struct {
	mu      sync.Mutex
	history map[string][]time.Time
}

func newIPRateLimiter() *ipRateLimiter {
	return &ipRateLimiter{
		history: make(map[string][]time.Time),
	}
}

func (l *ipRateLimiter) allow(ip string) bool {
	if ip == "" || ip == "127.0.0.1" || ip == "::1" || ip == "localhost" {
		return true
	}
	l.mu.Lock()
	defer l.mu.Unlock()

	now := time.Now()
	cutoff := now.Add(-ipRateLimitWindow)

	timestamps := l.history[ip]
	valid := timestamps[:0]
	for _, t := range timestamps {
		if t.After(cutoff) {
			valid = append(valid, t)
		}
	}

	if len(valid) >= maxHandshakesPerWindow {
		l.history[ip] = valid
		return false
	}

	l.history[ip] = append(valid, now)
	if len(l.history) > 1024 {
		for k, v := range l.history {
			if len(v) == 0 || v[len(v)-1].Before(cutoff) {
				delete(l.history, k)
			}
		}
	}
	return true
}

// Manager manages P2P listening, outbound dialing, active sessions, and connection arbitration.
type Manager struct {
	diagnostics      diagnostics.Collector
	mu               sync.RWMutex
	eventSeqMu       sync.Mutex
	eventSeq         uint64
	policy           transport.NetworkPolicy
	identity         *crypto.IdentityKeyPair
	prekeyPriv       *crypto.X25519PrivateKey
	prekeyPub        *crypto.X25519PublicKey
	dialer           *transport.AdaptiveDialer
	listener         *transport.AsyncListener
	sessions         map[string]*Session
	peerEndp         map[string]string
	peerNames        map[string]string
	peerPolicies     map[string]transport.NetworkPolicy
	callbacksMu      sync.RWMutex
	callbacks        EventCallbacks
	fileTransferMgr  *transport.FileTransferManager
	storageDir       string
	nickname         string
	fingerprint      string
	onionAddress     string
	handshakeSem     chan struct{}
	rateLimiter      *ipRateLimiter
	capabilities     protocol.Declaration
	announceProtocol bool
}

// nextEventSeq returns the next monotonic sequence number for connection
// events. The dedicated mutex gives a total order to events emitted from
// concurrent goroutines even when their JNI delivery order is scrambled.
func (m *Manager) nextEventSeq() uint64 {
	m.eventSeqMu.Lock()
	defer m.eventSeqMu.Unlock()
	m.eventSeq++
	return m.eventSeq
}

// NewManager creates a new network session Manager.
func NewManager(
	id *crypto.IdentityKeyPair,
	prekeyPriv *crypto.X25519PrivateKey,
	prekeyPub *crypto.X25519PublicKey,
	torProxy string,
	proxyEnabled bool,
	callbacks EventCallbacks,
	profiles ...protocol.Declaration,
) *Manager {
	dialer := transport.NewAdaptiveDialer(torProxy, proxyEnabled, 10*time.Second)
	m := &Manager{
		policy:       transport.PolicySpeed,
		identity:     id,
		prekeyPriv:   prekeyPriv,
		prekeyPub:    prekeyPub,
		dialer:       dialer,
		listener:     transport.NewAsyncListener(),
		sessions:     make(map[string]*Session),
		peerEndp:     make(map[string]string),
		peerNames:    make(map[string]string),
		peerPolicies: make(map[string]transport.NetworkPolicy),
		callbacks:    callbacks,
		fingerprint:  crypto.Fingerprint(id.Public.Bytes()),
		handshakeSem: make(chan struct{}, maxConcurrentHandshakes),
		rateLimiter:  newIPRateLimiter(),
		capabilities: protocol.LocalCapabilities(),
	}
	if len(profiles) > 0 {
		m.capabilities = profiles[0].Clone()
		m.announceProtocol = true
	}
	m.fileTransferMgr = transport.NewFileTransferManager(func(peerFP, msgID string, transferred, total int64, speed float64) {
		callbacks := m.callbacksSnapshot()
		if callbacks.OnFileProgress != nil {
			callbacks.OnFileProgress(peerFP, msgID, transferred, total, speed)
		}
	})
	return m
}

func (m *Manager) callbacksSnapshot() EventCallbacks {
	m.callbacksMu.RLock()
	defer m.callbacksMu.RUnlock()
	return m.callbacks
}

// SetCallbacks atomically replaces the immutable callback bundle. Callers may
// update JNI hooks while networking is active without racing dispatch loops.
func (m *Manager) SetCallbacks(callbacks EventCallbacks) {
	m.callbacksMu.Lock()
	m.callbacks = callbacks
	m.callbacksMu.Unlock()
}

// StartListener starts the dual-stack TCP listener adhering to the active NetworkPolicy.
func (m *Manager) StartListener(port int) error {
	m.mu.RLock()
	policy := m.policy
	m.mu.RUnlock()
	return m.listener.StartWithPolicy(port, policy, func(conn net.Conn) {
		m.handleIncomingConnection(conn)
	})
}

// StopListener stops the TCP listener.
func (m *Manager) StopListener() error {
	return m.listener.Stop()
}

// ApplyPolicy updates the active network policy and immediately terminates any
// live sessions whose transport is no longer permitted by the new policy (Б1),
// as well as rebinding the inbound listener to 127.0.0.1 if strict mode is active.
func (m *Manager) ApplyPolicy(p transport.NetworkPolicy) {
	m.mu.Lock()
	m.policy = p
	if m.dialer != nil {
		m.dialer.SetPolicy(p)
	}

	var toClose []*Session
	for peerFP, sess := range m.sessions {
		endpoint := m.peerEndp[peerFP]
		effectivePolicy := p
		if peerPolicy, ok := m.peerPolicies[peerFP]; ok {
			effectivePolicy = p.Intersect(peerPolicy)
		}
		class := classifySessionClass(sess, endpoint)
		if !effectivePolicy.Allows(class) {
			toClose = append(toClose, sess)
		}
	}
	listener := m.listener
	m.mu.Unlock()

	for _, sess := range toClose {
		_ = sess.Close()
	}

	if listener != nil && listener.IsRunning() {
		_ = listener.RebindWithPolicy(p, func(conn net.Conn) {
			m.handleIncomingConnection(conn)
		})
	}
}

func classifySessionClass(sess *Session, endpoint string) transport.TransportClass {
	if sess != nil && sess.IsTorTransport() {
		return transport.TransportTor
	}
	if sess != nil && sess.IsYggdrasilTransport() {
		return transport.TransportYggdrasil
	}
	host, _, err := net.SplitHostPort(endpoint)
	if err == nil && host == "127.0.0.2" {
		return transport.TransportYggdrasil
	}
	class, err := transport.ClassifyEndpoint(endpoint)
	if err != nil {
		return transport.TransportInvalid
	}
	return class
}

// SetPeerPolicy stores a contact-specific NetworkPolicy keyed by peer fingerprint.
// A zero-value policy clears the contact-specific override, inheriting global policy.
// Immediately closes an existing session if it violates the newly configured policy.
func (m *Manager) SetPeerPolicy(peerFP string, p transport.NetworkPolicy) {
	m.mu.Lock()
	cleanFP := strings.TrimSpace(peerFP)
	var violatingSess *Session
	if cleanFP != "" {
		if p == (transport.NetworkPolicy{}) {
			delete(m.peerPolicies, cleanFP)
		} else {
			m.peerPolicies[cleanFP] = p
			effectivePolicy := m.policy.Intersect(p)
			if sess, ok := m.sessions[cleanFP]; ok && sess != nil {
				endpoint := m.peerEndp[cleanFP]
				class := classifySessionClass(sess, endpoint)
				if !effectivePolicy.Allows(class) {
					violatingSess = sess
				}
			}
		}
	}
	m.mu.Unlock()

	if violatingSess != nil {
		_ = violatingSess.Close()
	}
}

// GetPeerPolicy returns the contact-specific NetworkPolicy for peerFP, or false if not explicitly set.
func (m *Manager) GetPeerPolicy(peerFP string) (transport.NetworkPolicy, bool) {
	m.mu.RLock()
	defer m.mu.RUnlock()
	p, ok := m.peerPolicies[strings.TrimSpace(peerFP)]
	return p, ok
}

// GetPolicy returns the current network policy enforced by the manager.
func (m *Manager) GetPolicy() transport.NetworkPolicy {
	m.mu.RLock()
	defer m.mu.RUnlock()
	return m.policy
}

// SetTorProxy updates the Tor SOCKS5 proxy configuration.
func (m *Manager) SetTorProxy(enabled bool, addr string) {
	m.dialer.SetTorProxy(enabled, addr)
}

// SetYggdrasilConfig updates the Yggdrasil routing mode and SOCKS5 proxy configuration.
func (m *Manager) SetYggdrasilConfig(mode string, proxyAddr string) {
	m.dialer.SetYggdrasilConfig(transport.YggdrasilMode(mode), proxyAddr)
}

// SetHolePuncher configures the HolePuncher for simultaneous TCP open.
func (m *Manager) SetHolePuncher(hp *transport.HolePuncher) {
	if m.dialer != nil {
		m.dialer.SetHolePuncher(hp)
	}
}

// SetRelayEndpoints configures Blind Relay endpoints for fallback connectivity.
func (m *Manager) SetRelayEndpoints(endpoints []string) {
	if m.dialer != nil {
		m.dialer.SetRelayEndpoints(endpoints)
	}
}

// SetOnionAddress sets the local Tor v3 .onion hidden service hostname and purges obsolete routes.
func (m *Manager) SetOnionAddress(addr string) {
	m.mu.Lock()
	defer m.mu.Unlock()
	newAddr := strings.TrimSpace(addr)
	if m.onionAddress != "" && m.onionAddress != newAddr {
		for fp, ep := range m.peerEndp {
			if strings.Contains(ep, m.onionAddress) {
				delete(m.peerEndp, fp)
			}
		}
	}
	m.onionAddress = newAddr
}

// GetOnionAddress returns the configured local Tor v3 .onion hostname.
func (m *Manager) GetOnionAddress() string {
	m.mu.RLock()
	defer m.mu.RUnlock()
	return m.onionAddress
}

// SetNickname sets the local user nickname for outgoing messages.
func (m *Manager) SetNickname(nick string) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.nickname = nick
}

// SetIdentity dynamically updates the local identity and prekeys used for handshakes.
func (m *Manager) SetIdentity(id *crypto.IdentityKeyPair, prekeyPriv *crypto.X25519PrivateKey, prekeyPub *crypto.X25519PublicKey) {
	m.mu.Lock()
	defer m.mu.Unlock()

	if id != nil {
		m.identity = id
		m.fingerprint = crypto.Fingerprint(id.Public.Bytes())
	}
	if prekeyPriv != nil {
		m.prekeyPriv = prekeyPriv
	}
	if prekeyPub != nil {
		m.prekeyPub = prekeyPub
	}
}

// Port returns the bound listening port.
func (m *Manager) Port() int {
	return m.listener.Port()
}

// Fingerprint returns the local identity fingerprint.
func (m *Manager) Fingerprint() string {
	return m.fingerprint
}

func (m *Manager) handleIncomingConnection(conn net.Conn) {
	// 1. IP Rate Limiting Check
	remoteAddr := conn.RemoteAddr().String()
	host, _, err := net.SplitHostPort(remoteAddr)
	if err != nil {
		host = remoteAddr
	}
	if !m.rateLimiter.allow(host) {
		_ = conn.Close()
		callbacks := m.callbacksSnapshot()
		if callbacks.OnError != nil {
			callbacks.OnError(1, fmt.Sprintf("Incoming connection rejected: rate limit exceeded for %s", host))
		}
		return
	}

	// 2. Concurrency Semaphore Guard
	select {
	case m.handshakeSem <- struct{}{}:
		defer func() { <-m.handshakeSem }()
	default:
		_ = conn.Close()
		callbacks := m.callbacksSnapshot()
		if callbacks.OnError != nil {
			callbacks.OnError(1, "Incoming connection rejected: handshake concurrency limit reached")
		}
		return
	}

	// 3. Pre-handshake socket deadline guard (prevents slowloris DoS)
	_ = conn.SetDeadline(time.Now().Add(30 * time.Second))

	m.mu.RLock()
	onion := m.onionAddress
	globalPolicy := m.policy
	m.mu.RUnlock()

	endpoint := conn.RemoteAddr().String()
	inboundClass, isTor := classifyInboundTransport(endpoint, onion)
	isYggdrasil := inboundClass == transport.TransportYggdrasil

	// 4. Pre-handshake global transport policy guard (SEC-03)
	// If global policy rejects this transport class (e.g. Tor Strict mode rejects clearnet connections),
	// drop immediately without reading frames or executing handshake.
	if !globalPolicy.Allows(inboundClass) {
		_ = conn.Close()
		callbacks := m.callbacksSnapshot()
		if callbacks.OnError != nil {
			callbacks.OnError(2, fmt.Sprintf("Incoming connection from %s rejected: transport class %s is denied by global policy", endpoint, inboundClass))
		}
		return
	}

	// 5. Pre-reply peer policy validator callback (SEC-03)
	// As soon as initiator's fingerprint is extracted in responder handshake,
	// verify peer's transport policy BEFORE sending our identity in the reply frame!
	peerValidator := func(peerFP string) error {
		m.mu.RLock()
		peerPolicy, hasPeerPolicy := m.peerPolicies[peerFP]
		m.mu.RUnlock()

		effectivePolicy := globalPolicy
		if hasPeerPolicy {
			effectivePolicy = effectivePolicy.Intersect(peerPolicy)
		}

		if !effectivePolicy.Allows(inboundClass) {
			return fmt.Errorf("transport class %s is denied by policy for peer %s", inboundClass, peerFP)
		}
		return nil
	}

	sess, err := NewSession(
		conn,
		false, // responder
		m.identity,
		m.prekeyPriv,
		m.prekeyPub,
		"", // accept any valid key during incoming connection
		30*time.Second,
		WithPeerValidator(peerValidator),
		WithTorTransport(isTor),
		WithYggdrasilTransport(isYggdrasil),
		WithCapabilities(m.capabilities),
	)
	if err != nil {
		callbacks := m.callbacksSnapshot()
		if callbacks.OnError != nil {
			errCode := 1
			if strings.Contains(err.Error(), "denied by policy") {
				errCode = 2
			}
			callbacks.OnError(errCode, fmt.Sprintf("Incoming connection from %s rejected: %v", endpoint, err))
		}
		return
	}

	peerFP := sess.PeerFingerprint()
	// Tracker responses are untrusted and may include our own stale Yggdrasil
	// endpoint. A self-session has no valid P2P meaning and can race the real
	// contact session for the same listener/virtual-TCP resources.
	if peerFP == m.fingerprint {
		_ = sess.Close()
		callbacks := m.callbacksSnapshot()
		if callbacks.OnError != nil {
			callbacks.OnError(1, "incoming self-connection rejected")
		}
		return
	}
	m.RegisterSession(sess, peerFP, endpoint, false)
}

// classifyInboundTransport preserves the provenance of connections bridged by
// the Android Yggdrasil user-space stack. That stack is the only producer of
// 127.0.0.2: it binds that local source address before forwarding an already
// received mesh stream to the core listener. It is intentionally distinct from
// 127.0.0.1 (Tor's local onion-service proxy) and is never advertised or dialed.
func classifyInboundTransport(endpoint, onion string) (transport.TransportClass, bool) {
	isTor := onion != "" && (strings.HasPrefix(endpoint, "127.0.0.1:") || strings.HasPrefix(endpoint, "[::1]:"))
	if isTor {
		return transport.TransportTor, true
	}
	host, _, err := net.SplitHostPort(endpoint)
	if err == nil && host == "127.0.0.2" {
		return transport.TransportYggdrasil, false
	}
	class, _ := transport.ClassifyEndpoint(endpoint)
	return class, false
}

// ConnectPeer dials a remote peer endpoint and establishes an encrypted X3DH session.
// Handles single endpoints as well as comma-separated candidate lists (e.g. LAN, IPv6, and .onion).
func (m *Manager) ConnectPeer(endpoint, expectedFingerprint string) (*Session, error) {
	return m.connectPeerInternal(endpoint, expectedFingerprint, nil)
}

// ConnectPeerWithPolicy connects to a peer enforcing an intersection of global policy and contact policy.
func (m *Manager) ConnectPeerWithPolicy(endpoint, expectedFingerprint string, contactPolicy transport.NetworkPolicy) (*Session, error) {
	if expectedFingerprint != "" {
		m.SetPeerPolicy(expectedFingerprint, contactPolicy)
	}
	return m.connectPeerInternal(endpoint, expectedFingerprint, &contactPolicy)
}

// remainingCandidates excludes an endpoint whose authenticated handshake did
// not complete. Tracker and discovery endpoints are only reachability hints:
// an EOF, malformed response, or key mismatch on one candidate must not
// prevent a later Yggdrasil/Tor candidate from proving the expected identity.
func remainingCandidates(candidates []string, attempted string) []string {
	remaining := make([]string, 0, len(candidates)-1)
	for _, candidate := range candidates {
		if candidate != attempted {
			remaining = append(remaining, candidate)
		}
	}
	return remaining
}

func (m *Manager) connectPeerInternal(endpoint, expectedFingerprint string, contactPolicy *transport.NetworkPolicy) (*Session, error) {
	if expectedFingerprint != "" && expectedFingerprint == m.fingerprint {
		return nil, errors.New("refusing self-connection")
	}
	if expectedFingerprint != "" {
		m.mu.RLock()
		existing, ok := m.sessions[expectedFingerprint]
		m.mu.RUnlock()
		if ok && existing != nil && existing.IsOnline() {
			return existing, nil
		}
	}

	// Count a completed outbound operation, not the asynchronous JNI request or
	// reuse of an already-online session. Only fixed categories cross this boundary.
	observation := m.diagnostics.Begin()
	var observationStarted time.Time
	if observation.Active() {
		observationStarted = time.Now()
	}
	observationKind := diagnostics.Unknown
	observationOutcome := diagnostics.Rejected
	defer func() {
		if observation.Active() {
			m.diagnostics.Finish(observation, observationKind, observationOutcome, time.Since(observationStarted))
		}
	}()

	if expectedFingerprint != "" && m.IsPeerOnline(expectedFingerprint) {
		m.mu.RLock()
		s, exists := m.sessions[expectedFingerprint]
		m.mu.RUnlock()
		if exists && s != nil && s.IsOnline() {
			return s, nil
		}
	}

	rawEndpoints := strings.Split(endpoint, ",")
	m.mu.RLock()
	effectivePolicy := m.policy
	if contactPolicy != nil && *contactPolicy != (transport.NetworkPolicy{}) {
		effectivePolicy = effectivePolicy.Intersect(*contactPolicy)
	} else if expectedFingerprint != "" {
		if storedPolicy, ok := m.peerPolicies[expectedFingerprint]; ok {
			effectivePolicy = effectivePolicy.Intersect(storedPolicy)
		}
	}
	m.mu.RUnlock()

	subnets, _ := discovery.GetLocalSubnets()
	if flag.Lookup("test.v") != nil || os.Getenv("GO_TEST") == "1" {
		_, loopbackNet, _ := net.ParseCIDR("127.0.0.0/8")
		_, loopbackNet6, _ := net.ParseCIDR("::1/128")
		subnets = append(subnets, loopbackNet, loopbackNet6)
	}
	candidates, filterErr := discovery.FilterCandidates(effectivePolicy, rawEndpoints, subnets)
	if filterErr != nil || len(candidates) == 0 {
		return nil, fmt.Errorf("no valid permitted endpoints provided: %w", filterErr)
	}
	if observation.Active() {
		observationKind = m.diagnosticCandidateKind(candidates)
	}
	observationOutcome = diagnostics.DialFailed

	hasTor := false
	for _, ep := range candidates {
		class, _ := transport.ClassifyEndpoint(ep)
		if class == transport.TransportTor {
			hasTor = true
			break
		}
	}

	timeout := 15 * time.Second
	if hasTor {
		timeout = transport.DefaultTorDialTimeout
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()

	var conn net.Conn
	var winEndpoint string
	var err error
	relayFallbackUsed := false
	dialCandidate := func(c context.Context, ep string) (net.Conn, error) {
		conn, dialErr := m.dialer.DialContext(c, "tcp", ep)
		if dialErr != nil && ctx.Err() == nil && !errors.Is(c.Err(), context.Canceled) &&
			!errors.Is(dialErr, transport.ErrPolicyDenied) && !errors.Is(dialErr, syscall.ENETDOWN) &&
			!errors.Is(dialErr, syscall.ENETUNREACH) && expectedFingerprint != "" {
			if callback := m.callbacksSnapshot().OnEndpointResult; callback != nil {
				callback(expectedFingerprint, ep, false)
			}
		}
		return conn, dialErr
	}

	if len(candidates) == 1 {
		winEndpoint = candidates[0]
		conn, err = dialCandidate(ctx, winEndpoint)
	} else {
		prober := discovery.NewFastTieredProber()
		conn, winEndpoint, err = prober.ProbeFast(ctx, candidates, dialCandidate)
	}

	// 1. If direct dialing failed, attempt TCP Hole Punching if hole puncher is configured
	if err != nil && m.dialer != nil && ctx.Err() == nil {
		if hp := m.dialer.GetHolePuncher(); hp != nil {
			var directCandidates []string
			for _, c := range candidates {
				if class, _ := transport.ClassifyEndpoint(c); class.IsDirect() {
					directCandidates = append(directCandidates, c)
				}
			}
			if len(directCandidates) > 0 {
				punchConn, punchErr := hp.Punch(ctx, directCandidates, 3, 300*time.Millisecond)
				if punchErr == nil && punchConn != nil {
					conn = punchConn
					winEndpoint = punchConn.RemoteAddr().String()
					err = nil
				}
			}
		}
	}

	// 2. If hole punching also failed, attempt Blind Relay fallback
	if err != nil && m.dialer != nil && len(m.dialer.GetRelayEndpoints()) > 0 && ctx.Err() == nil {
		var sessionID [16]byte
		_, _ = crand.Read(sessionID[:])
		relayConn, relayEP, relayErr := m.dialer.DialWithRelayFallback(
			ctx,
			nil, // already tried direct
			expectedFingerprint,
			sessionID,
			1*time.Second,
		)
		if relayErr == nil && relayConn != nil {
			conn = relayConn
			winEndpoint = relayEP
			err = nil
			relayFallbackUsed = true
		}
	}

	if err != nil {
		if diagnosticTimeout(err) {
			observationOutcome = diagnostics.Timeout
		}
		return nil, fmt.Errorf("failed to dial endpoints %v: %w", candidates, err)
	}
	if observation.Active() {
		observationKind = m.diagnosticCandidateKind([]string{winEndpoint})
		if relayFallbackUsed {
			observationKind = diagnostics.Unknown
		}
	}
	observationOutcome = diagnostics.HandshakeFailed

	endpointClass, _ := transport.ClassifyEndpoint(winEndpoint)
	sess, err := NewSession(
		conn,
		true, // initiator
		m.identity,
		m.prekeyPriv,
		m.prekeyPub,
		expectedFingerprint,
		30*time.Second,
		WithYggdrasilTransport(endpointClass == transport.TransportYggdrasil),
		WithRelayTransport(relayFallbackUsed),
		WithCapabilities(m.capabilities),
	)
	if err != nil {
		_ = conn.Close()
		// A candidate list is a set of independent routes for the same pinned
		// peer, not a fallback chain that is trusted after its first TCP success.
		// Keep the expected fingerprint unchanged and try every remaining route;
		// NewSession still rejects every identity that does not match that pin.
		if expectedFingerprint != "" {
			if callback := m.callbacksSnapshot().OnEndpointResult; callback != nil {
				callback(expectedFingerprint, winEndpoint, false)
			}
			if remaining := remainingCandidates(candidates, winEndpoint); len(remaining) > 0 {
				return m.connectPeerInternal(strings.Join(remaining, ","), expectedFingerprint, contactPolicy)
			}
		}
		if diagnosticTimeout(err) {
			observationOutcome = diagnostics.Timeout
		}
		return nil, fmt.Errorf("initiator handshake failed with %s: %w", winEndpoint, err)
	}
	if !relayFallbackUsed {
		sess.verifiedDialEndpoint = winEndpoint
	}

	if class, _ := transport.ClassifyEndpoint(winEndpoint); class == transport.TransportTor {
		sess.SetTorTransport(true)
	}

	peerFP := sess.PeerFingerprint()
	if peerFP == m.fingerprint {
		_ = sess.Close()
		return nil, errors.New("refusing self-connection")
	}
	observationOutcome = diagnostics.Success
	m.RegisterSession(sess, peerFP, winEndpoint, true)
	return sess, nil
}

// RegisterSession handles tie-breaking and registers the active session.
func (m *Manager) RegisterSession(newSess *Session, peerFP, endpoint string, initiator bool) {
	m.mu.Lock()

	existing, exists := m.sessions[peerFP]
	if exists && existing.IsOnline() {
		// Tie-breaking applies ONLY to simultaneous connection collisions, where both sessions
		// were initiated within a very tight collision window (< 2 seconds) and neither
		// has exchanged user messages yet.
		// If the existing session is already established beyond the collision window,
		// or has already exchanged messages, the existing session is canonical and healthy:
		// reject the redundant new session.
		isSimultaneousCollision := time.Since(existing.createdAt) < 2*time.Second &&
			time.Since(newSess.createdAt) < 2*time.Second &&
			!existing.HasExchangedMessages() &&
			!newSess.HasExchangedMessages()

		if !isSimultaneousCollision {
			m.mu.Unlock()
			go func() { _ = newSess.Close() }()
			return
		}

		// Tie-breaking: the peer with lexicographically smaller fingerprint keeps outbound dial
		preferInitiator := m.fingerprint < peerFP
		existingIsPreferred := existing.initiator == preferInitiator
		newIsPreferred := initiator == preferInitiator

		if existingIsPreferred || !newIsPreferred {
			// Reject new duplicate connection
			m.mu.Unlock()
			go func() { _ = newSess.Close() }()
			return
		}

		// Replace existing with new preferred connection
		go func() { _ = existing.Close() }()
	}

	m.sessions[peerFP] = newSess
	m.peerEndp[peerFP] = endpoint
	onConnCb := m.callbacksSnapshot().OnPeerConnected
	nick := m.nickname
	localFP := m.fingerprint
	port := m.listener.Port()
	m.mu.Unlock()

	if onConnCb != nil {
		onConnCb(peerFP, endpoint, m.nextEventSeq())
	}
	if newSess.verifiedDialEndpoint != "" {
		if callback := m.callbacksSnapshot().OnEndpointResult; callback != nil {
			callback(peerFP, newSess.verifiedDialEndpoint, true)
		}
	}

	// Automatic identity_info exchange upon session establishment (full parity with Python discovery_bridge.py)
	if nick != "" || m.announceProtocol {
		go func() {
			identityMsg := map[string]any{
				"type":        string(TypeIdentityInfo),
				"nickname":    nick,
				"fingerprint": localFP,
				"listen_port": port,
			}
			_, _ = newSess.SendReliable(identityMsg)
		}()
	}

	go m.dispatchSessionMessages(newSess, peerFP)
}

func (m *Manager) dispatchSessionMessages(s *Session, peerFP string) {
	disconnectedNotified := false
	defer func() {
		m.mu.Lock()
		wasActive := false
		if current, ok := m.sessions[peerFP]; ok && current == s {
			delete(m.sessions, peerFP)
			wasActive = true
		}
		m.mu.Unlock()

		callbacks := m.callbacksSnapshot()
		if wasActive && !disconnectedNotified && callbacks.OnPeerDisconnected != nil {
			callbacks.OnPeerDisconnected(peerFP, "connection terminated", m.nextEventSeq())
		}
	}()

	lastRouteSuccess := time.Now()
	for msg := range s.Messages() {
		// Messages() contains authenticated session payloads. Sample long-lived
		// routes without writing metadata for every heartbeat or file fragment.
		if s.verifiedDialEndpoint != "" && time.Since(lastRouteSuccess) >= 5*time.Minute {
			lastRouteSuccess = time.Now()
			if callback := m.callbacksSnapshot().OnEndpointResult; callback != nil {
				callback(peerFP, s.verifiedDialEndpoint, true)
			}
		}
		msgType, _ := msg["type"].(string)

		if msgType == string(TypeIdentityInfo) {
			nick, _ := msg["nickname"].(string)
			claimedFP, _ := msg["fingerprint"].(string)
			nick = strings.TrimSpace(nick)
			if claimedFP == "" {
				claimedFP = peerFP
			}
			if nick != "" {
				m.UpdatePeerNameMapping(peerFP, nick)
				m.UpdatePeerNameMapping(claimedFP, nick)
			}
			raw, err := EncodeMessage(msg)
			callbacks := m.callbacksSnapshot()
			if err == nil && callbacks.OnMessageReceived != nil {
				msgID, _ := msg["id"].(string)
				callbacks.OnMessageReceived(peerFP, raw, msgID)
			}
			continue
		}

		if msgType == string(TypeStatus) {
			if state, _ := msg["state"].(string); state == "offline" {
				reason, _ := msg["reason"].(string)
				m.mu.Lock()
				wasActive := false
				if current, ok := m.sessions[peerFP]; ok && current == s {
					delete(m.sessions, peerFP)
					wasActive = true
				}
				m.mu.Unlock()

				if wasActive {
					disconnectedNotified = true
					callbacks := m.callbacksSnapshot()
					if callbacks.OnPeerDisconnected != nil {
						callbacks.OnPeerDisconnected(peerFP, reason, m.nextEventSeq())
					}
				}
				return
			}
			continue
		}

		if msgType == string(TypeAck) {
			continue
		}

		if msgType == string(TypeFileMeta) {
			fileIDB64, _ := msg["file_id"].(string)
			fileID, decodeErr := base64.StdEncoding.DecodeString(fileIDB64)
			if decodeErr != nil || len(fileID) != transport.FileIDSize {
				continue
			}
			transferKey := base64.RawURLEncoding.EncodeToString(fileID)
			rawMeta, encodeErr := EncodeMessage(msg)
			if encodeErr != nil {
				continue
			}
			m.mu.RLock()
			storageDir := m.storageDir
			m.mu.RUnlock()
			if storageDir == "" {
				storageDir = os.TempDir()
			}
			downloadsDir := filepath.Join(storageDir, "config", "downloads")
			if _, receiveErr := m.fileTransferMgr.ReceiveChunk(
				peerFP,
				transferKey,
				base64.StdEncoding.EncodeToString(rawMeta),
				downloadsDir,
			); receiveErr != nil {
				continue
			}

			fileNameStr := firstNonEmptyString(msg["file_name"], "")
			offer := map[string]any{
				"type":       "file_offer",
				"message_id": firstNonEmptyString(msg["message_id"], msg["id"], fileIDB64),
				"file_name":  fileNameStr,
				"size":       msg["file_size"],
				"caption":    firstNonEmptyString(msg["caption"], ""),
				"emoji":      firstNonEmptyString(msg["emoji"], ""),
				"mime":       guessMimeType(fileNameStr),
			}
			if albumID, ok := msg["album_id"].(string); ok && albumID != "" {
				var aCount int
				switch v := msg["album_count"].(type) {
				case float64:
					aCount = int(v)
				case int:
					aCount = v
				case int64:
					aCount = int(v)
				}
				var aIdx int = -1
				switch v := msg["album_index"].(type) {
				case float64:
					aIdx = int(v)
				case int:
					aIdx = v
				case int64:
					aIdx = int(v)
				}
				if aCount >= 2 && aCount <= 100 && aIdx >= 0 && aIdx < aCount {
					offer["album_id"] = albumID
					offer["album_index"] = aIdx
					offer["album_count"] = aCount
				}
			}
			rawOffer, err := json.Marshal(offer)
			callbacks := m.callbacksSnapshot()
			if err == nil && callbacks.OnMessageReceived != nil {
				messageID, _ := offer["message_id"].(string)
				callbacks.OnMessageReceived(peerFP, rawOffer, messageID)
			}
			continue
		}

		if msgType == string(TypeFileChunk) {
			msgID, _ := msg["message_id"].(string)
			if msgID == "" {
				msgID, _ = msg["id"].(string)
			}
			if payloadBytes, ok := msg["payload"].([]byte); ok {
				fileIDB64, _ := msg["file_id"].(string)
				fileID, decodeErr := base64.StdEncoding.DecodeString(fileIDB64)
				if decodeErr != nil || len(fileID) != transport.FileIDSize {
					continue
				}
				msgID = base64.RawURLEncoding.EncodeToString(fileID)
				m.mu.RLock()
				storageDir := m.storageDir
				m.mu.RUnlock()
				if storageDir == "" {
					storageDir = os.TempDir()
				}
				downloadsDir := filepath.Join(storageDir, "config", "downloads")
				assembled, err := m.fileTransferMgr.ReceiveChunkBytes(peerFP, msgID, payloadBytes, downloadsDir)
				if err != nil {
					continue
				}
				m.publishReceivedFile(peerFP, assembled)
				continue
			}
			payloadStr, ok := msg["payload"].(string)
			if !ok {
				continue
			}
			m.mu.RLock()
			storageDir := m.storageDir
			m.mu.RUnlock()
			if storageDir == "" {
				storageDir = os.TempDir()
			}
			downloadsDir := filepath.Join(storageDir, "config", "downloads")
			assembled, err := m.fileTransferMgr.ReceiveChunk(peerFP, msgID, payloadStr, downloadsDir)
			if err != nil {
				continue
			}
			m.publishReceivedFile(peerFP, assembled)
			continue
		}

		if msgType == "binary" {
			if payloadBytes, ok := msg["payload"].([]byte); ok {
				msgID, _ := msg["id"].(string)
				callbacks := m.callbacksSnapshot()
				if callbacks.OnMessageReceived != nil {
					callbacks.OnMessageReceived(peerFP, payloadBytes, msgID)
				}
				continue
			}
		}

		raw, err := EncodeMessage(msg)
		callbacks := m.callbacksSnapshot()
		if err == nil && callbacks.OnMessageReceived != nil {
			msgID, _ := msg["id"].(string)
			callbacks.OnMessageReceived(peerFP, raw, msgID)
		}
	}
}

func (m *Manager) publishReceivedFile(peerFP string, assembled *transport.AssembledFile) {
	if assembled == nil {
		return
	}
	fileMsg := map[string]any{
		"type":       "file",
		"message_id": assembled.MessageID,
		"file_path":  assembled.FilePath,
		"file_name":  assembled.FileName,
		"caption":    assembled.Caption,
		"emoji":      assembled.Emoji,
		"size":       assembled.FileSize,
		"mime":       guessMimeType(assembled.FileName),
	}
	if assembled.AlbumID != "" && assembled.AlbumCount >= 2 && assembled.AlbumIndex >= 0 && assembled.AlbumIndex < assembled.AlbumCount {
		fileMsg["album_id"] = assembled.AlbumID
		fileMsg["album_index"] = assembled.AlbumIndex
		fileMsg["album_count"] = assembled.AlbumCount
	}
	rawFileMsg, err := json.Marshal(fileMsg)
	callbacks := m.callbacksSnapshot()
	if err == nil && callbacks.OnMessageReceived != nil {
		callbacks.OnMessageReceived(peerFP, rawFileMsg, assembled.MessageID)
	}
}

// SetStorageDir updates the base application storage directory for files/downloads.
func (m *Manager) SetStorageDir(dir string) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.storageDir = dir
}

func guessMimeType(fileName string) string {
	ext := strings.ToLower(filepath.Ext(fileName))
	switch ext {
	case ".jpg", ".jpeg":
		return "image/jpeg"
	case ".png":
		return "image/png"
	case ".webp":
		return "image/webp"
	case ".gif":
		return "image/gif"
	case ".mp4":
		return "video/mp4"
	case ".mov":
		return "video/quicktime"
	case ".ogg":
		return "audio/ogg"
	case ".m4a":
		return "audio/mp4"
	case ".mp3":
		return "audio/mpeg"
	case ".pdf":
		return "application/pdf"
	case ".zip":
		return "application/zip"
	case ".json":
		return "application/json"
	case ".txt":
		return "text/plain"
	default:
		return "application/octet-stream"
	}
}

// UpdatePeerNameMapping maps a peer's identity fingerprint to a nickname for fallback lookup.
func (m *Manager) UpdatePeerNameMapping(peerFP, nickname string) {
	peerFP = strings.TrimSpace(peerFP)
	nickname = strings.TrimSpace(nickname)
	if peerFP == "" || nickname == "" {
		return
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.peerNames == nil {
		m.peerNames = make(map[string]string)
	}
	m.peerNames[nickname] = peerFP
	m.peerNames[strings.ToLower(nickname)] = peerFP
	m.peerNames[peerFP] = nickname
}

// resolveSessionLocked finds an active online session matching peerFP, nickname, or 1-on-1 fallback.
// Caller MUST hold at least m.mu.RLock().
func (m *Manager) resolveSessionLocked(peerFP string) (*Session, bool) {
	peerFP = strings.TrimSpace(peerFP)
	if peerFP == "" && len(m.sessions) == 1 {
		for _, s := range m.sessions {
			if s != nil && s.IsOnline() {
				return s, true
			}
		}
	}
	if peerFP == "" {
		return nil, false
	}

	// 1. Direct fingerprint match
	if s, exists := m.sessions[peerFP]; exists && s.IsOnline() {
		return s, true
	}

	// 2. Nickname map lookup (exact match)
	if actualFP, ok := m.peerNames[peerFP]; ok {
		if s, exists := m.sessions[actualFP]; exists && s.IsOnline() {
			return s, true
		}
	}

	// 3. Nickname map lookup (case-insensitive)
	if actualFP, ok := m.peerNames[strings.ToLower(peerFP)]; ok {
		if s, exists := m.sessions[actualFP]; exists && s.IsOnline() {
			return s, true
		}
	}

	// 4. Fallback search by endpoint or matching nickname
	for fp, sess := range m.sessions {
		if sess.IsOnline() {
			if fp == peerFP || m.peerEndp[fp] == peerFP || strings.EqualFold(m.peerNames[fp], peerFP) {
				return sess, true
			}
		}
	}

	return nil, false
}

// SendMessage sends a text message to a connected peer.
func (m *Manager) SendMessage(peerFP, text string) (string, error) {
	m.mu.RLock()
	s, exists := m.resolveSessionLocked(peerFP)
	nick := m.nickname
	m.mu.RUnlock()

	if !exists || !s.IsOnline() {
		return "", errors.New("peer is not connected")
	}

	return s.SendChat(text, nick)
}

// SendMessageBinary sends a raw binary message payload to a connected peer.
func (m *Manager) SendMessageBinary(peerFP string, payload []byte) (string, error) {
	m.mu.RLock()
	s, exists := m.resolveSessionLocked(peerFP)
	m.mu.RUnlock()

	if !exists || !s.IsOnline() {
		return "", errors.New("peer is not connected")
	}

	return s.SendReliableBinary(payload)
}

// IsPeerOnline returns true if there is an active online session for peerFP or endpoint.
func (m *Manager) IsPeerOnline(peerFP string) bool {
	if m == nil {
		return false
	}
	m.mu.RLock()
	defer m.mu.RUnlock()

	s, exists := m.resolveSessionLocked(peerFP)
	return exists && s != nil && s.IsOnline()
}

// PeerStatesJSON returns a JSON array snapshot of every active session:
// fingerprint, endpoint, transport class, and online flag. Used by the
// Android reconciliation loop to repair presence state that was lost to
// event ordering races or missed callbacks.
func (m *Manager) PeerStatesJSON() string {
	type peerState struct {
		Fingerprint string `json:"fp"`
		Endpoint    string `json:"endpoint"`
		Transport   string `json:"transport"`
		Online      bool   `json:"online"`
	}
	if m == nil {
		return "[]"
	}
	m.mu.RLock()
	states := make([]peerState, 0, len(m.sessions))
	for fp, s := range m.sessions {
		if s == nil {
			continue
		}
		states = append(states, peerState{
			Fingerprint: fp,
			Endpoint:    m.peerEndp[fp],
			Transport:   transportClassForSession(s),
			Online:      s.IsOnline(),
		})
	}
	m.mu.RUnlock()

	raw, err := json.Marshal(states)
	if err != nil {
		return "[]"
	}
	return string(raw)
}

// transportClassForSession classifies the transport of an active session.
func transportClassForSession(s *Session) string {
	if s.IsRelayTransport() {
		return "relay"
	}
	if s.IsTorTransport() {
		return "tor"
	}
	return "direct"
}

// SendFile streams a local file to a connected peer in 256 KiB chunks.
// The return value describes the completed stream, not merely a queued job:
// Android uses it to set the visible transfer state and clean temporary media.
func (m *Manager) SendFile(peerFP, filePath, messageID, fileName, caption, emoji, albumID string, albumIndex, albumCount int) (string, error) {
	m.mu.RLock()
	s, exists := m.resolveSessionLocked(peerFP)
	m.mu.RUnlock()

	if !exists || !s.IsOnline() {
		return "", errors.New("peer is not connected")
	}

	if messageID == "" {
		messageID = fmt.Sprintf("file_%d", time.Now().UnixNano())
	}

	{
		var metadata *transport.FileMetadata
		var nextChunkIndex uint32
		err := m.fileTransferMgr.SendFileStream(
			context.Background(),
			peerFP,
			messageID,
			filePath,
			fileName,
			caption,
			emoji,
			func(payload []byte) error {
				if metadata == nil {
					decoded, err := transport.DecodeMetadataJSON(payload)
					if err != nil {
						return err
					}
					metadata = decoded
					metadata.Type = string(TypeFileMeta)
					metadata.ID = messageID
					metadata.MessageID = messageID
					metadata.ChunkSize = transport.DefaultChunkSize
					metadata.ChunkFormat = transport.FileChunkFormatV2
					metadata.AckWindow = transport.DefaultFileChunkAckWindow
					metadata.Timestamp = time.Now().Unix()
					if albumID != "" && albumCount >= 2 && albumIndex >= 0 && albumIndex < albumCount {
						metadata.AlbumID = albumID
						idx := albumIndex
						metadata.AlbumIndex = &idx
						metadata.AlbumCount = albumCount
					}
					rawMeta, err := metadata.EncodeMetadataJSON()
					if err != nil {
						return err
					}
					var metaMessage map[string]any
					if err := json.Unmarshal(rawMeta, &metaMessage); err != nil {
						return err
					}
					_, err = s.SendReliable(metaMessage)
					return err
				}
				var chunkIdx uint32
				if len(payload) >= crypto.SecretBoxNonceSize {
					chunkIdx = uint32(binary.BigEndian.Uint64(payload[transport.FileNoncePrefixSize:crypto.SecretBoxNonceSize]))
				} else {
					chunkIdx = atomic.AddUint32(&nextChunkIndex, 1) - 1
				}
				_, err := s.SendReliableFileChunk(metadata.FileID, chunkIdx, payload)
				return err
			},
		)
		if err != nil {
			return "", err
		}
	}

	return messageID, nil
}

func firstNonEmptyString(values ...any) string {
	for _, value := range values {
		if text, ok := value.(string); ok && strings.TrimSpace(text) != "" {
			return text
		}
	}
	return ""
}

// CancelFile cancels an active file transfer by messageID.
func (m *Manager) CancelFile(messageID string) bool {
	return m.fileTransferMgr.CancelTransfer(messageID)
}

// GetSession returns an active session for the peer if present.
func (m *Manager) GetSession(peerFP string) *Session {
	m.mu.RLock()
	defer m.mu.RUnlock()
	return m.sessions[peerFP]
}

// Close closes the manager, listener, and all active sessions.
func (m *Manager) Close() error {
	m.mu.Lock()
	defer m.mu.Unlock()

	_ = m.listener.Stop()
	for _, s := range m.sessions {
		_ = s.Close()
	}
	m.sessions = make(map[string]*Session)
	return nil
}
