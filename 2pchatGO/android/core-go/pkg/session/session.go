package session

import (
	"crypto/ed25519"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"strings"
	"sync"
	"sync/atomic"
	"time"
	"twopchat/core/pkg/crypto"
	"twopchat/core/pkg/protocol"
	"twopchat/core/pkg/transport"
)

const (
	DefaultAckTimeout = 5 * time.Second
	TorAckTimeout     = 12 * time.Second
	// Yggdrasil runs over a mesh overlay plus the Android user-space TCP shim.
	// A transient mesh route gap (peer device sleep, Android Doze, route
	// flap, large-packet black-holing) stops ACKs for minutes on both
	// directions. The user-space shim retransmits unacknowledged segments
	// indefinitely at a capped RTO, so a frame written into the stream is
	// delivered as soon as the route recovers; the Go ACK budget must
	// outlast the gap or the session is torn down while the mesh is still
	// recovering. Total budget: 15s * (1 + 1.5 + 2.25 + 3.375 + 5.0625 +
	// 7.59375) = ~312s (~5.2 minutes). A genuinely unreachable peer still
	// closes after this budget and the outbox re-sends queued messages on
	// the next successful dial.
	YggdrasilAckTimeout     = 15 * time.Second
	DefaultMaxRetries       = 2
	YggdrasilMaxRetries     = 5
	DefaultHandshakeTimeout = 30 * time.Second
	MessageQueueCapacity    = 256
	MaxReceivedIDsHistory   = 4096
)

var (
	ErrSessionClosed   = errors.New("session is closed")
	ErrHandshakeFailed = errors.New("X3DH handshake failed")
	ErrAckTimeout      = errors.New("ACK for message not received")
	// ErrPayloadTooLarge rejects a frame before the ratchet advances, because
	// the receiver closes the connection on any frame above MaxFrameSize.
	ErrPayloadTooLarge = errors.New("payload exceeds frame limit")
)

// maxPlaintextFrame is the largest plaintext whose encrypted packet still fits
// the receiver's frame limit.
// Packet layout: version and flags bytes, obfuscated header, SecretBox nonce
// and ciphertext, authentication tag.
const maxPlaintextFrame = transport.MaxFrameSize - (2 + crypto.ObfuscatedHeaderLen +
	crypto.SecretBoxNonceSize + crypto.SecretBoxOverhead + crypto.PacketTagLen)

// Session represents an active, authenticated, and encrypted P2P connection over net.Conn.
type Session struct {
	// Set by Manager after outbound authentication, before session registration.
	verifiedDialEndpoint string
	conn                 net.Conn
	initiator            bool
	localIdentity        *crypto.IdentityKeyPair
	localPrekeyPriv      *crypto.X25519PrivateKey
	localPrekeyPub       *crypto.X25519PublicKey

	peerFingerprint string
	peerIdentityPub *crypto.X25519PublicKey
	peerVerifyPub   ed25519.PublicKey

	drState      *crypto.SessionState
	messageQueue chan map[string]any
	inbox        *inbox
	lastFrameAt  int64
	closeReason  atomic.Value

	keepaliveInterval time.Duration
	keepaliveIdle     time.Duration
	// lastReadAt is when the last bytes came, also of a frame that is not whole
	// yet: a large frame may take long on a slow link.
	lastReadAt int64
	patient    bool

	acks      *ackQueue
	confirmed chan struct{} // closed by the first authenticated frame
	confirm   sync.Once

	// rtt is the shortest acknowledgement time of a small frame lately: a
	// frame that waited behind file chunks measures the queue, not the path.
	// Samples go to the current period; the previous one is still counted.
	rttMu      sync.Mutex
	rttCur     time.Duration
	rttPrev    time.Duration
	rttStarted time.Time

	pendingAcksMu sync.Mutex
	pendingAcks   map[string]chan bool
	// ackWaits: when each written frame's first acknowledgement is due; see
	// Stalled.
	ackWaits map[string]ackWait

	receivedIDsMu sync.Mutex
	receivedIDs   map[string]bool
	receivedOrder []string

	sendMu                sync.RWMutex
	isTorTransport        bool
	isYggdrasilTransport  bool
	isRelayTransport      bool
	closeOnce             sync.Once
	closeChan             chan struct{}
	online                int32
	counter               uint64
	receivedCount         uint64
	userMessagesExchanged uint64
	createdAt             time.Time

	ackTimeout time.Duration
	maxRetries int

	peerValidator     func(peerFingerprint string) error
	replayGuard       func(ephemeral []byte) error
	localCapabilities protocol.Declaration
	protocolMu        sync.RWMutex
	negotiated        *protocol.NegotiatedSession
	remoteDeclaration string
}

// SessionOption configures a Session during construction.
type SessionOption func(*Session)

// WithPeerValidator sets a callback that validates the remote peer's identity before
// the responder sends its reply handshake frame. If the validator returns an error,
// the handshake is aborted immediately and the connection is closed without disclosing
// the local identity (SEC-03).
func WithPeerValidator(v func(peerFingerprint string) error) SessionOption {
	return func(s *Session) {
		s.peerValidator = v
	}
}

// WithReplayGuard sets a callback that sees the ephemeral key of an inbound
// handshake after its signatures and its peer were checked, and before the
// reply. The first frame carries no freshness of its own: a recording of it is
// as valid as the original, so an ephemeral key must be taken once only.
func WithReplayGuard(guard func(ephemeral []byte) error) SessionOption {
	return func(s *Session) { s.replayGuard = guard }
}

// WithPatience keeps waiting for an acknowledgement while bytes still arrive:
// the stream is reliable, and repeating a frame that is on its way only delays
// it further. A silent link is given up as before.
func WithPatience() SessionOption {
	return func(s *Session) { s.patient = true }
}

// WithTorTransport sets whether the session is operating over Tor transport.
func WithTorTransport(isTor bool) SessionOption {
	return func(s *Session) {
		s.isTorTransport = isTor
		if isTor {
			s.ackTimeout = TorAckTimeout
		}
	}
}

// WithRelayTransport marks a session established through a Blind Relay.
// It changes transport classification only; session security and protocol behavior are unchanged.
func WithRelayTransport(isRelay bool) SessionOption {
	return func(s *Session) {
		s.isRelayTransport = isRelay
	}
}

// WithYggdrasilTransport applies the loss-tolerant acknowledgement budget to
// a session whose endpoint was classified as Yggdrasil. It changes only
// liveness timing; the X3DH/Double-Ratchet and endpoint-policy checks remain
// identical to direct transport.
func WithYggdrasilTransport(isYggdrasil bool) SessionOption {
	return func(s *Session) {
		s.isYggdrasilTransport = isYggdrasil
		if isYggdrasil {
			s.ackTimeout = YggdrasilAckTimeout
			s.maxRetries = YggdrasilMaxRetries
		}
	}
}

// HandshakeJSON matches the 2PChat protocol V3 handshake wire frame.
type HandshakeJSON struct {
	Type            string `json:"type"`
	Version         int    `json:"version"`
	Role            string `json:"role"`
	IdentityPub     string `json:"identityPub"`
	VerifyPub       string `json:"verifyPub"`
	SignedPrekeyPub string `json:"signedPrekeyPub"`
	PrekeySignature string `json:"prekeySignature"`
	Signature       string `json:"signature"`
	EphemeralPub    string `json:"ephPub,omitempty"`
}

// NewSession creates and initializes an encrypted Session over an existing net.Conn.
func NewSession(
	conn net.Conn,
	initiator bool,
	localId *crypto.IdentityKeyPair,
	prekeyPriv *crypto.X25519PrivateKey,
	prekeyPub *crypto.X25519PublicKey,
	expectedFingerprint string,
	timeout time.Duration,
	opts ...SessionOption,
) (*Session, error) {
	if timeout <= 0 {
		timeout = DefaultHandshakeTimeout
	}

	initAckTimeout := DefaultAckTimeout
	if conn != nil && conn.RemoteAddr() != nil {
		remote := strings.ToLower(conn.RemoteAddr().String())
		if strings.Contains(remote, ".onion") {
			initAckTimeout = TorAckTimeout
		}
	}

	s := &Session{
		conn:              conn,
		initiator:         initiator,
		localIdentity:     localId,
		localPrekeyPriv:   prekeyPriv,
		localPrekeyPub:    prekeyPub,
		closeChan:         make(chan struct{}),
		messageQueue:      make(chan map[string]any, MessageQueueCapacity),
		inbox:             newInbox(),
		pendingAcks:       make(map[string]chan bool),
		ackWaits:          make(map[string]ackWait),
		receivedIDs:       make(map[string]bool),
		receivedOrder:     make([]string, 0, MaxReceivedIDsHistory),
		acks:              newAckQueue(),
		confirmed:         make(chan struct{}),
		ackTimeout:        initAckTimeout,
		maxRetries:        DefaultMaxRetries,
		createdAt:         time.Now(),
		localCapabilities: protocol.LocalCapabilities(),
	}
	for _, opt := range opts {
		if opt != nil {
			opt(s)
		}
	}
	if err := s.localCapabilities.Validate(); err != nil {
		_ = conn.Close()
		return nil, err
	}
	atomic.StoreInt32(&s.online, 1)

	// Set deadline for handshake
	_ = conn.SetDeadline(time.Now().Add(timeout))

	if err := s.performHandshake(expectedFingerprint); err != nil {
		_ = conn.Close()
		return nil, fmt.Errorf("%w: %v", ErrHandshakeFailed, err)
	}

	// Reset deadline for normal bidirectional streaming
	_ = conn.SetDeadline(time.Time{})

	s.touch()
	go s.forward()
	go s.sendAcks()
	go s.readerLoop()
	if s.keepaliveInterval > 0 {
		go s.keepalive()
	}
	return s, nil
}

func (s *Session) performHandshake(expectedFingerprint string) error {
	if s.initiator {
		return s.performInitiatorHandshake(expectedFingerprint)
	}
	return s.performResponderHandshake(expectedFingerprint)
}

func (s *Session) performInitiatorHandshake(expectedFingerprint string) error {
	eph, err := crypto.GenerateIdentityKeyPair()
	if err != nil {
		return fmt.Errorf("failed to generate ephemeral keypair: %w", err)
	}
	defer crypto.Zeroize(eph.Private.Bytes())

	prekeySig := crypto.SignPreKey(s.localIdentity.Signing, s.localPrekeyPub)

	toSign := append([]byte(crypto.X3DHHandshakeContext), []byte("init")...)
	toSign = append(toSign, s.localIdentity.Public.Bytes()...)
	toSign = append(toSign, s.localIdentity.Verify...)
	toSign = append(toSign, s.localPrekeyPub.Bytes()...)
	toSign = append(toSign, eph.Public.Bytes()...)
	sessionSig := ed25519.Sign(s.localIdentity.Signing, toSign)

	initPayload := &HandshakeJSON{
		Type:            "handshake",
		Version:         crypto.HandshakeVersion,
		Role:            "init",
		IdentityPub:     base64.StdEncoding.EncodeToString(s.localIdentity.Public.Bytes()),
		VerifyPub:       base64.StdEncoding.EncodeToString(s.localIdentity.Verify),
		SignedPrekeyPub: base64.StdEncoding.EncodeToString(s.localPrekeyPub.Bytes()),
		PrekeySignature: base64.StdEncoding.EncodeToString(prekeySig),
		Signature:       base64.StdEncoding.EncodeToString(sessionSig),
		EphemeralPub:    base64.StdEncoding.EncodeToString(eph.Public.Bytes()),
	}

	rawInit, err := json.Marshal(initPayload)
	if err != nil {
		return fmt.Errorf("failed to marshal init handshake: %w", err)
	}

	if err := transport.WriteFrame(s.conn, rawInit); err != nil {
		return fmt.Errorf("failed to write init handshake frame: %w", err)
	}

	rawReply, err := transport.ReadFrame(s.conn, transport.MaxHandshakeSize)
	if err != nil {
		return fmt.Errorf("failed to read reply handshake frame: %w", err)
	}

	var replyPayload HandshakeJSON
	if err := json.Unmarshal(rawReply, &replyPayload); err != nil {
		return fmt.Errorf("failed to unmarshal reply handshake JSON: %w", err)
	}

	if replyPayload.Type != "handshake" || replyPayload.Role != "reply" || replyPayload.Version != crypto.HandshakeVersion {
		return fmt.Errorf("invalid reply handshake packet: role=%s, version=%d", replyPayload.Role, replyPayload.Version)
	}

	remoteIdBytes, err := base64.StdEncoding.DecodeString(replyPayload.IdentityPub)
	if err != nil {
		return fmt.Errorf("failed to decode remote IdentityPub: %w", err)
	}
	remoteVerifyBytes, err := base64.StdEncoding.DecodeString(replyPayload.VerifyPub)
	if err != nil {
		return fmt.Errorf("failed to decode remote VerifyPub: %w", err)
	}
	if len(remoteVerifyBytes) != ed25519.PublicKeySize {
		return fmt.Errorf("invalid remote VerifyPub size: expected %d, got %d", ed25519.PublicKeySize, len(remoteVerifyBytes))
	}
	remotePrekeyBytes, err := base64.StdEncoding.DecodeString(replyPayload.SignedPrekeyPub)
	if err != nil {
		return fmt.Errorf("failed to decode remote SignedPrekeyPub: %w", err)
	}
	remotePrekeySig, err := base64.StdEncoding.DecodeString(replyPayload.PrekeySignature)
	if err != nil {
		return fmt.Errorf("failed to decode remote PrekeySignature: %w", err)
	}
	remoteSessionSig, err := base64.StdEncoding.DecodeString(replyPayload.Signature)
	if err != nil {
		return fmt.Errorf("failed to decode remote Signature: %w", err)
	}
	if len(remotePrekeySig) != ed25519.SignatureSize || len(remoteSessionSig) != ed25519.SignatureSize {
		return fmt.Errorf("invalid remote handshake signature size: prekey=%d session=%d", len(remotePrekeySig), len(remoteSessionSig))
	}

	remoteIdPub, err := crypto.X25519PublicKeyFromBytes(remoteIdBytes)
	if err != nil {
		return fmt.Errorf("invalid remote identity key: %w", err)
	}
	remotePrekeyPub, err := crypto.X25519PublicKeyFromBytes(remotePrekeyBytes)
	if err != nil {
		return fmt.Errorf("invalid remote signed prekey: %w", err)
	}

	// Verify signatures
	toVerifyPrekey := append([]byte(crypto.SignedPrekeyContext), remotePrekeyBytes...)
	if !ed25519.Verify(remoteVerifyBytes, toVerifyPrekey, remotePrekeySig) {
		return errors.New("invalid remote prekey signature")
	}

	toVerifySession := append([]byte(crypto.X3DHHandshakeContext), []byte("reply")...)
	toVerifySession = append(toVerifySession, remoteIdBytes...)
	toVerifySession = append(toVerifySession, remoteVerifyBytes...)
	toVerifySession = append(toVerifySession, remotePrekeyBytes...)
	if !ed25519.Verify(remoteVerifyBytes, toVerifySession, remoteSessionSig) {
		return errors.New("invalid remote session signature")
	}

	s.peerFingerprint = crypto.Fingerprint(remoteIdBytes)
	if expectedFingerprint != "" && s.peerFingerprint != expectedFingerprint {
		return fmt.Errorf("peer fingerprint mismatch: expected %s, got %s", expectedFingerprint, s.peerFingerprint)
	}

	s.peerIdentityPub = remoteIdPub
	s.peerVerifyPub = remoteVerifyBytes

	bundle := &crypto.PreKeyBundle{
		IdentityPub:       remoteIdPub,
		IdentityVerifyPub: remoteVerifyBytes,
		SignedPrekeyPub:   remotePrekeyPub,
		SignedPrekeySig:   remotePrekeySig,
	}

	drState, err := crypto.InitializeSessionFromPreKey(s.localIdentity, bundle, eph)
	if err != nil {
		return fmt.Errorf("InitializeSessionFromPreKey failed: %w", err)
	}
	s.drState = drState
	return nil
}

func (s *Session) performResponderHandshake(expectedFingerprint string) error {
	rawInit, err := transport.ReadFrame(s.conn, transport.MaxHandshakeSize)
	if err != nil {
		return fmt.Errorf("failed to read init handshake frame: %w", err)
	}

	var initPayload HandshakeJSON
	if err := json.Unmarshal(rawInit, &initPayload); err != nil {
		return fmt.Errorf("failed to unmarshal init handshake JSON: %w", err)
	}

	if initPayload.Type != "handshake" || initPayload.Role != "init" || initPayload.Version != crypto.HandshakeVersion {
		return fmt.Errorf("responder expected init handshake, got role=%s, version=%d", initPayload.Role, initPayload.Version)
	}

	remoteIdBytes, err := base64.StdEncoding.DecodeString(initPayload.IdentityPub)
	if err != nil {
		return fmt.Errorf("failed to decode initiator IdentityPub: %w", err)
	}
	remoteVerifyBytes, err := base64.StdEncoding.DecodeString(initPayload.VerifyPub)
	if err != nil {
		return fmt.Errorf("failed to decode initiator VerifyPub: %w", err)
	}
	if len(remoteVerifyBytes) != ed25519.PublicKeySize {
		return fmt.Errorf("invalid initiator VerifyPub size: expected %d, got %d", ed25519.PublicKeySize, len(remoteVerifyBytes))
	}
	remotePrekeyBytes, err := base64.StdEncoding.DecodeString(initPayload.SignedPrekeyPub)
	if err != nil {
		return fmt.Errorf("failed to decode initiator SignedPrekeyPub: %w", err)
	}
	remotePrekeySig, err := base64.StdEncoding.DecodeString(initPayload.PrekeySignature)
	if err != nil {
		return fmt.Errorf("failed to decode initiator PrekeySignature: %w", err)
	}
	remoteSessionSig, err := base64.StdEncoding.DecodeString(initPayload.Signature)
	if err != nil {
		return fmt.Errorf("failed to decode initiator Signature: %w", err)
	}
	remoteEphBytes, err := base64.StdEncoding.DecodeString(initPayload.EphemeralPub)
	if err != nil {
		return fmt.Errorf("failed to decode initiator EphemeralPub: %w", err)
	}
	if len(remotePrekeySig) != ed25519.SignatureSize || len(remoteSessionSig) != ed25519.SignatureSize {
		return fmt.Errorf("invalid initiator handshake signature size: prekey=%d session=%d", len(remotePrekeySig), len(remoteSessionSig))
	}

	// Verify signatures
	toVerifyPrekey := append([]byte(crypto.SignedPrekeyContext), remotePrekeyBytes...)
	if !ed25519.Verify(remoteVerifyBytes, toVerifyPrekey, remotePrekeySig) {
		return errors.New("invalid remote prekey signature")
	}

	toVerifySession := append([]byte(crypto.X3DHHandshakeContext), []byte("init")...)
	toVerifySession = append(toVerifySession, remoteIdBytes...)
	toVerifySession = append(toVerifySession, remoteVerifyBytes...)
	toVerifySession = append(toVerifySession, remotePrekeyBytes...)
	toVerifySession = append(toVerifySession, remoteEphBytes...)
	if !ed25519.Verify(remoteVerifyBytes, toVerifySession, remoteSessionSig) {
		return errors.New("invalid remote session signature")
	}

	remoteIdPub, err := crypto.X25519PublicKeyFromBytes(remoteIdBytes)
	if err != nil {
		return fmt.Errorf("invalid remote identity public key: %w", err)
	}
	remoteEphPub, err := crypto.X25519PublicKeyFromBytes(remoteEphBytes)
	if err != nil {
		return fmt.Errorf("invalid remote ephemeral public key: %w", err)
	}

	s.peerFingerprint = crypto.Fingerprint(remoteIdBytes)
	if expectedFingerprint != "" && s.peerFingerprint != expectedFingerprint {
		return fmt.Errorf("peer fingerprint mismatch: expected %s, got %s", expectedFingerprint, s.peerFingerprint)
	}

	// SEC-03: Pre-reply peer policy validation.
	// Prevents post-handshake identity disclosure ("отказ после раскрытия")
	// over unauthorized transports.
	if s.peerValidator != nil {
		if err := s.peerValidator(s.peerFingerprint); err != nil {
			return fmt.Errorf("peer policy rejected initiator %s before reply: %w", s.peerFingerprint, err)
		}
	}
	if s.replayGuard != nil {
		if err := s.replayGuard(remoteEphBytes); err != nil {
			return fmt.Errorf("replayed handshake: %w", err)
		}
	}

	// Send reply only after validating initiator's identity against expectedFingerprint and peerValidator (SEC-03)
	prekeySig := crypto.SignPreKey(s.localIdentity.Signing, s.localPrekeyPub)

	toSign := append([]byte(crypto.X3DHHandshakeContext), []byte("reply")...)
	toSign = append(toSign, s.localIdentity.Public.Bytes()...)
	toSign = append(toSign, s.localIdentity.Verify...)
	toSign = append(toSign, s.localPrekeyPub.Bytes()...)
	sessionSig := ed25519.Sign(s.localIdentity.Signing, toSign)

	replyPayload := &HandshakeJSON{
		Type:            "handshake",
		Version:         crypto.HandshakeVersion,
		Role:            "reply",
		IdentityPub:     base64.StdEncoding.EncodeToString(s.localIdentity.Public.Bytes()),
		VerifyPub:       base64.StdEncoding.EncodeToString(s.localIdentity.Verify),
		SignedPrekeyPub: base64.StdEncoding.EncodeToString(s.localPrekeyPub.Bytes()),
		PrekeySignature: base64.StdEncoding.EncodeToString(prekeySig),
		Signature:       base64.StdEncoding.EncodeToString(sessionSig),
	}

	rawReply, err := json.Marshal(replyPayload)
	if err != nil {
		return fmt.Errorf("failed to marshal reply handshake: %w", err)
	}

	if err := transport.WriteFrame(s.conn, rawReply); err != nil {
		return fmt.Errorf("failed to write reply handshake frame: %w", err)
	}

	s.peerIdentityPub = remoteIdPub
	s.peerVerifyPub = remoteVerifyBytes

	drState, err := crypto.RespondToPreKeyInit(
		s.localIdentity,
		s.localPrekeyPriv,
		nil,
		remoteIdPub,
		remoteEphPub,
	)
	if err != nil {
		return fmt.Errorf("RespondToPreKeyInit failed: %w", err)
	}
	s.drState = drState
	return nil
}

func (s *Session) readerLoop() {
	var closeReason string
	defer func() {
		if reason, ok := s.closeReason.Load().(string); ok {
			closeReason = reason
		}
		s.emitOffline(closeReason)
		_ = s.Close()
	}()

	for {
		rawFrame, err := transport.ReadFrame(activityReader{s}, transport.MaxFrameSize)
		if err != nil {
			closeReason = err.Error()
			return
		}

		plaintext, err := s.drState.DecryptMessage(rawFrame)
		if err != nil {
			continue
		}
		s.touch()
		atomic.AddUint64(&s.receivedCount, 1)
		s.confirm.Do(func() {
			if s.confirmed != nil {
				close(s.confirmed)
			}
		})
		if s.localCapabilities.MinSupportedVersion > 1 && s.NegotiatedProtocol() == nil {
			pending, err := DecodeMessage(plaintext)
			if err != nil || (pending["type"] != string(TypeIdentityInfo) && pending["type"] != string(TypeAck)) {
				closeReason = protocol.ErrIncompatible.Error()
				return
			}
		}

		// File chunks have their own stable ID derived from file_id/index. Parse
		// them before the legacy Go 0x02 reliable-binary wrapper.
		if len(plaintext) > 0 && (plaintext[0] == transport.FileChunkFrameTypeV2 || plaintext[0] == transport.LegacyPythonFileChunkFrameTypeV1) {
			fileChunk, decodeErr := transport.DecodeFileChunkFrame(plaintext)
			if decodeErr == nil {
				msgID, idErr := transport.FileChunkAckID(fileChunk.FileID, fileChunk.ChunkIndex)
				if idErr != nil {
					continue
				}

				format := transport.FileChunkFormatV2
				if fileChunk.VersionType == transport.LegacyPythonFileChunkFrameTypeV1 {
					format = transport.LegacyFileChunkFormatV1
				}
				msgMap := map[string]any{
					"type":         string(TypeFileChunk),
					"id":           msgID,
					"file_id":      base64.StdEncoding.EncodeToString(fileChunk.FileID),
					"chunk_index":  int(fileChunk.ChunkIndex),
					"chunk_format": format,
					"payload":      fileChunk.Payload,
				}
				if !s.deliverCounted(msgID, msgMap) {
					closeReason = errInboxOverflow
					return
				}
				continue
			}
		}

		if len(plaintext) > 0 && plaintext[0] == 0x02 {
			if len(plaintext) >= 3 {
				idLen := int(binary.BigEndian.Uint16(plaintext[1:3]))
				if len(plaintext) >= 3+idLen {
					msgID := string(plaintext[3 : 3+idLen])
					payload := plaintext[3+idLen:]
					msgMap := map[string]any{
						"type":    "binary",
						"id":      msgID,
						"payload": payload,
					}
					if !s.deliverCounted(msgID, msgMap) {
						closeReason = errInboxOverflow
						return
					}
					continue
				}
			}
		}

		msgMap, err := DecodeMessage(plaintext)
		if err != nil {
			continue
		}

		msgType, _ := msgMap["type"].(string)
		if isUserMessageType(msgType) {
			atomic.AddUint64(&s.userMessagesExchanged, 1)
		}
		if strings.HasPrefix(msgType, "group_") {
			if err := protocol.CheckMessage(plaintext, s.NegotiatedProtocol()); err != nil {
				continue
			}
		}
		if msgType == string(TypeIdentityInfo) {
			if err := s.acceptCapabilities(plaintext); err != nil {
				closeReason = err.Error()
				return
			}
		}

		if msgType == string(TypeAck) {
			ackID, _ := msgMap["ack_id"].(string)
			if ackID == "" {
				ackID, _ = msgMap["id"].(string)
			}
			if ackID != "" {
				s.pendingAcksMu.Lock()
				if ch, exists := s.pendingAcks[ackID]; exists {
					select {
					case ch <- true:
					default:
					}
				}
				s.pendingAcksMu.Unlock()
			}
			continue
		}

		// Send ACK for messages carrying an ID
		msgID, ok := msgMap["id"].(string)
		if !ok || msgID == "" {
			msgID, _ = msgMap["message_id"].(string)
		}
		if !s.deliver(msgID, msgMap) {
			closeReason = errInboxOverflow
			return
		}
	}
}

func (s *Session) sendAck(msgID string) error {
	ack := NewAckMessage(msgID)
	data, err := EncodeMessage(ack)
	if err != nil {
		return err
	}
	return s.sendEncryptedFrame(data)
}

func (s *Session) sendEncryptedFrame(plaintext []byte) error {
	s.sendMu.Lock()
	defer s.sendMu.Unlock()

	if atomic.LoadInt32(&s.online) == 0 {
		return ErrSessionClosed
	}
	if len(plaintext) > maxPlaintextFrame {
		return ErrPayloadTooLarge
	}

	ciphertext, err := s.drState.EncryptMessage(plaintext)
	if err != nil {
		return err
	}

	return transport.WriteFrame(s.conn, ciphertext)
}

// SendReliable sends a wire message payload and waits for the peer's ACK with retry backoff.
func (s *Session) SendReliable(msg map[string]any) (string, error) {
	if s.localCapabilities.MinSupportedVersion > 1 && s.NegotiatedProtocol() == nil && msg["type"] != string(TypeIdentityInfo) {
		return "", protocol.ErrIncompatible
	}
	if msg["type"] == string(TypeIdentityInfo) {
		// len(msg) is bounded by protocol message field count (O(10) keys);
		// +1 is safe and cannot overflow. CodeQL size-overflow does not apply.
		copyMsg := make(map[string]any, len(msg)+1) // lgtm[go/integer-overflow-conversion]
		for k, v := range msg {
			copyMsg[k] = v
		}
		copyMsg["protocol"] = s.localCapabilities.Clone()
		msg = copyMsg
	}
	msgID, _ := msg["id"].(string)
	if msgID == "" {
		c := atomic.AddUint64(&s.counter, 1)
		msgID = fmt.Sprintf("%d-%d", time.Now().UnixNano(), c)
		msg["id"] = msgID
	}

	raw, err := EncodeMessage(msg)
	if err != nil {
		return "", err
	}
	if err := protocol.CheckMessage(raw, s.NegotiatedProtocol()); err != nil {
		return "", err
	}
	msgType, _ := msg["type"].(string)
	if isUserMessageType(msgType) {
		atomic.AddUint64(&s.userMessagesExchanged, 1)
	}
	return s.sendReliablePlaintext(msgID, raw)
}

// maxPatience bounds how long WithPatience waits for one acknowledgement.
const maxPatience = 5 * time.Minute

// overlayRate is a pessimistic throughput of Tor and Yggdrasil paths.
const overlayRate = 8 << 10 // bytes per second

// transferAllowance is the extra time a large frame needs on a slow overlay.
// The stream itself is reliable: repeating a file chunk that is still on its
// way only delays its acknowledgement further.
func (s *Session) transferAllowance(size int) time.Duration {
	if !s.patient && !s.IsTorTransport() && !s.IsYggdrasilTransport() {
		return 0
	}
	return time.Duration(size) * time.Second / overlayRate
}

func (s *Session) sendReliablePlaintext(msgID string, raw []byte) (string, error) {
	ackChan := make(chan bool, 1)
	s.pendingAcksMu.Lock()
	s.pendingAcks[msgID] = ackChan
	s.pendingAcksMu.Unlock()

	defer func() {
		s.pendingAcksMu.Lock()
		delete(s.pendingAcks, msgID)
		delete(s.ackWaits, msgID)
		s.pendingAcksMu.Unlock()
	}()

	quiet := s.AckTimeout()
	if quiet <= 0 {
		quiet = DefaultAckTimeout
	}
	delay := quiet + s.transferAllowance(len(raw))
	limit := time.Now().Add(maxPatience)
	var written time.Time
	for attempt := 0; attempt <= s.maxRetries; attempt++ {
		if err := s.sendEncryptedFrame(raw); err != nil {
			if errors.Is(err, ErrPayloadTooLarge) {
				return "", err
			}
			// A write failure means the socket is no longer a usable liveness
			// signal. Close it so Manager removes the session and the Android
			// presence indicator cannot remain falsely online.
			_ = s.Close()
			return "", err
		}
		if attempt == 0 {
			written = time.Now()
			// From the end of the write: a frame that waited behind a large
			// one on a slow link is not late yet.
			s.pendingAcksMu.Lock()
			if s.ackWaits == nil {
				s.ackWaits = make(map[string]ackWait)
			}
			s.ackWaits[msgID] = ackWait{due: time.Now().Add(delay), quiet: quiet}
			s.pendingAcksMu.Unlock()
		}

		for waiting := true; waiting; {
			select {
			case <-s.closeChan:
				return "", ErrSessionClosed
			case <-ackChan:
				if attempt == 0 && len(raw) <= rttProbeSize {
					s.noteRTT(time.Since(written))
				}
				return msgID, nil
			case <-time.After(delay):
				waiting = s.patient && s.readSince(delay) && time.Now().Before(limit)
			}
		}
		if attempt < s.maxRetries {
			delay = time.Duration(float64(delay) * 1.5)
		}
	}

	// Pings use the same acknowledged channel as messages. If all ACK retries
	// are exhausted, TCP may be half-open; closing forces OnPeerDisconnected
	// and lets the relay reconnect instead of showing a stale green presence.
	_ = s.Close()
	return "", ErrAckTimeout
}

// rttProbeSize bounds the frames whose acknowledgement time counts as a
// round trip: a larger one also measures its own transmission.
const rttProbeSize = 4 << 10

// rttMemory is the length of one sampling period. The round trip is the
// shortest sample of the current and the previous period: a route that
// changed is noticed within two periods, and without samples it is unknown.
const rttMemory = 2 * time.Minute

// rttRotate starts a new period when the current one is over; with rttMu.
func (s *Session) rttRotate(now time.Time) {
	switch age := now.Sub(s.rttStarted); {
	case age < rttMemory:
	case age < 2*rttMemory:
		s.rttPrev, s.rttCur, s.rttStarted = s.rttCur, 0, s.rttStarted.Add(rttMemory)
	default:
		s.rttPrev, s.rttCur, s.rttStarted = 0, 0, now
	}
}

func (s *Session) noteRTT(d time.Duration) {
	if d <= 0 {
		return
	}
	s.rttMu.Lock()
	defer s.rttMu.Unlock()
	s.rttRotate(time.Now())
	if s.rttCur == 0 || d < s.rttCur {
		s.rttCur = d
	}
}

// RTT is the shortest recent time from writing a small reliable frame to
// its acknowledgement, or 0 when nothing was measured lately.
func (s *Session) RTT() time.Duration {
	s.rttMu.Lock()
	defer s.rttMu.Unlock()
	s.rttRotate(time.Now())
	switch {
	case s.rttCur == 0:
		return s.rttPrev
	case s.rttPrev == 0:
		return s.rttCur
	}
	return min(s.rttCur, s.rttPrev)
}

// ackWait is when a frame's acknowledgement is due, and how long the peer may
// stay silent before a late one counts.
type ackWait struct {
	due   time.Time
	quiet time.Duration
}

// Stalled reports whether an acknowledgement is overdue while nothing at all
// arrived from the peer for the frame's ACK timeout. The session is still open
// and its sends go on retrying, but the peer is likely out of reach: asleep,
// on another network, or behind a gap in the overlay.
func (s *Session) Stalled() bool {
	now := time.Now()
	quiet := time.Duration(-1)
	s.pendingAcksMu.Lock()
	for _, wait := range s.ackWaits {
		if now.After(wait.due) && (quiet < 0 || wait.quiet < quiet) {
			quiet = wait.quiet
		}
	}
	s.pendingAcksMu.Unlock()
	return quiet >= 0 && !s.readSince(quiet)
}

// SendReliableFileChunk sends the shared binary-v2 file envelope and waits for
// the ACK ID derived from its file ID and chunk index.
func (s *Session) SendReliableFileChunk(fileID []byte, chunkIndex uint32, payload []byte) (string, error) {
	if s.localCapabilities.MinSupportedVersion > 1 && s.NegotiatedProtocol() == nil {
		return "", protocol.ErrIncompatible
	}
	msgID, err := transport.FileChunkAckID(fileID, chunkIndex)
	if err != nil {
		return "", err
	}
	frame, err := transport.EncodeFileChunkFrame(fileID, chunkIndex, payload)
	if err != nil {
		return "", err
	}
	atomic.AddUint64(&s.userMessagesExchanged, 1)
	return s.sendReliablePlaintext(msgID, frame)
}

// SendReliableBinary sends an arbitrary binary wire message payload and waits for the peer's ACK.
func (s *Session) SendReliableBinary(payload []byte) (string, error) {
	if s.localCapabilities.MinSupportedVersion > 1 && s.NegotiatedProtocol() == nil {
		return "", protocol.ErrIncompatible
	}
	msgID := fmt.Sprintf("%d-%d", time.Now().UnixNano(), atomic.AddUint64(&s.counter, 1))

	// Construct binary packet: [0x02 Magic] [2 bytes ID Len] [ID Bytes] [Payload Bytes]
	idBytes := []byte(msgID)
	frame := make([]byte, 1+2+len(idBytes)+len(payload))
	frame[0] = 0x02
	binary.BigEndian.PutUint16(frame[1:3], uint16(len(idBytes)))
	copy(frame[3:3+len(idBytes)], idBytes)
	copy(frame[3+len(idBytes):], payload)

	ackChan := make(chan bool, 1)
	s.pendingAcksMu.Lock()
	s.pendingAcks[msgID] = ackChan
	s.pendingAcksMu.Unlock()

	defer func() {
		s.pendingAcksMu.Lock()
		delete(s.pendingAcks, msgID)
		s.pendingAcksMu.Unlock()
	}()

	delay := s.AckTimeout()
	if delay <= 0 {
		delay = DefaultAckTimeout
	}
	atomic.AddUint64(&s.userMessagesExchanged, 1)
	for attempt := 0; attempt <= s.maxRetries; attempt++ {
		if err := s.sendEncryptedFrame(frame); err != nil {
			return "", err
		}

		select {
		case <-s.closeChan:
			return "", ErrSessionClosed
		case <-ackChan:
			return msgID, nil
		case <-time.After(delay):
			if attempt < s.maxRetries {
				delay = time.Duration(float64(delay) * 1.5)
			}
		}
	}

	return "", ErrAckTimeout
}

// SendChat sends a chat message reliably over the Double Ratchet channel.
func (s *Session) SendChat(body, nickname string) (string, error) {
	trimmed := strings.TrimSpace(body)
	if strings.HasPrefix(trimmed, "{") && strings.HasSuffix(trimmed, "}") {
		var rawMap map[string]any
		if err := json.Unmarshal([]byte(trimmed), &rawMap); err == nil && rawMap["type"] != nil {
			return s.SendReliable(rawMap)
		}
	}

	c := atomic.AddUint64(&s.counter, 1)
	msgID := fmt.Sprintf("%d-%d", time.Now().UnixNano(), c)
	msg := NewChatMessage(msgID, body, nickname)

	var msgMap map[string]any
	raw, _ := json.Marshal(msg)
	_ = json.Unmarshal(raw, &msgMap)

	return s.SendReliable(msgMap)
}

func (s *Session) emitOffline(reason string) {
	// A local Close is silent as before; a recorded reason (keepalive,
	// inbox overflow) is reported even though Close already ran.
	_, recorded := s.closeReason.Load().(string)
	if atomic.CompareAndSwapInt32(&s.online, 1, 0) || recorded {
		status := StatusMessage{
			Type:      TypeStatus,
			State:     "offline",
			Timestamp: time.Now().Unix(),
			Reason:    reason,
		}
		var msgMap map[string]any
		raw, _ := json.Marshal(status)
		_ = json.Unmarshal(raw, &msgMap)
		s.inbox.finish(msgMap)
		return
	}
	s.inbox.finish(nil)
}

// Messages returns the read-only channel of incoming decrypted messages.
func (s *Session) Messages() <-chan map[string]any {
	return s.messageQueue
}

// PeerFingerprint returns the remote peer's verified fingerprint.
func (s *Session) PeerFingerprint() string {
	return s.peerFingerprint
}

// PeerVerifyKey returns the Ed25519 key that signed the peer's handshake. The
// session does not prove that it belongs to the fingerprint: the key is not part
// of the key agreement, so it can be replaced on the way. See engine/identity.go.
func (s *Session) PeerVerifyKey() ed25519.PublicKey {
	return append(ed25519.PublicKey(nil), s.peerVerifyPub...)
}

// Confirmed is closed when the first authenticated frame arrived: only then
// did the peer prove that it has the keys of this session and is there now.
func (s *Session) Confirmed() <-chan struct{} { return s.confirmed }

// Done is closed when the session ends.
func (s *Session) Done() <-chan struct{} { return s.closeChan }

// IsOnline returns true if the session is currently connected.
func (s *Session) IsOnline() bool {
	return atomic.LoadInt32(&s.online) == 1
}

// isUserMessageType reports whether a wire message type represents application/user payload
// rather than protocol control/handshake/status messages.
func isUserMessageType(msgType string) bool {
	switch WireMessageType(msgType) {
	case TypeIdentityInfo, TypeIdentityProbe, TypeAck, TypeStatus, TypeHandshake:
		return false
	default:
		return true
	}
}

// HasExchangedMessages returns true if this session has transmitted or received any user/application messages.
func (s *Session) HasExchangedMessages() bool {
	return atomic.LoadUint64(&s.userMessagesExchanged) > 0
}

// Close gracefully closes the session and underlying TCP connection.
func (s *Session) Close() error {
	var err error
	s.closeOnce.Do(func() {
		atomic.StoreInt32(&s.online, 0)
		if s.closeChan != nil {
			close(s.closeChan)
		}
		if s.drState != nil {
			s.drState.Zeroize()
		}
		if s.conn != nil {
			err = s.conn.Close()
		}
	})
	return err
}

// SetAckTimeout updates the ACK timeout duration for reliable message transmission.
func (s *Session) SetAckTimeout(d time.Duration) {
	s.sendMu.Lock()
	defer s.sendMu.Unlock()
	if d > 0 {
		s.ackTimeout = d
	}
}

// AckTimeout returns the configured ACK timeout duration.
func (s *Session) AckTimeout() time.Duration {
	s.sendMu.Lock()
	defer s.sendMu.Unlock()
	return s.ackTimeout
}

// IsTorTransport returns true if the session is configured for Tor transport.
func (s *Session) IsTorTransport() bool {
	s.sendMu.RLock()
	defer s.sendMu.RUnlock()
	return s.isTorTransport
}

// SetTorTransport configures the session to use Tor-optimized timeouts.
func (s *Session) SetTorTransport(isTor bool) {
	s.sendMu.Lock()
	defer s.sendMu.Unlock()
	s.isTorTransport = isTor
	if isTor {
		s.ackTimeout = TorAckTimeout
	} else {
		s.ackTimeout = DefaultAckTimeout
	}
}

// IsRelayTransport returns true if the session uses a Blind Relay tunnel.
func (s *Session) IsRelayTransport() bool {
	s.sendMu.RLock()
	defer s.sendMu.RUnlock()
	return s.isRelayTransport
}

// SetRelayTransport configures whether the session uses a Blind Relay tunnel.
func (s *Session) SetRelayTransport(isRelay bool) {
	s.sendMu.Lock()
	defer s.sendMu.Unlock()
	s.isRelayTransport = isRelay
}

// IsYggdrasilTransport returns true if the session is configured for Yggdrasil transport.
func (s *Session) IsYggdrasilTransport() bool {
	s.sendMu.RLock()
	defer s.sendMu.RUnlock()
	return s.isYggdrasilTransport
}

// SetYggdrasilTransport configures the session to use Yggdrasil-optimized timeouts.
func (s *Session) SetYggdrasilTransport(isYgg bool) {
	s.sendMu.Lock()
	defer s.sendMu.Unlock()
	s.isYggdrasilTransport = isYgg
	if isYgg {
		s.ackTimeout = YggdrasilAckTimeout
		s.maxRetries = YggdrasilMaxRetries
	} else {
		s.ackTimeout = DefaultAckTimeout
		s.maxRetries = DefaultMaxRetries
	}
}
