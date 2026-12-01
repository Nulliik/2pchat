package group

import (
	"cmp"
	"crypto/ed25519"
	"math"

	"twopchat/core/pkg/crypto"
)

// Kind says what an event does.
type Kind string

const (
	Message              Kind = "message"
	Poll                 Kind = "poll"
	PollVote             Kind = "poll_vote"
	Media                Kind = "media"
	Reply                Kind = "reply"
	Edit                 Kind = "edit"
	Delete               Kind = "delete"
	ReactionAdd          Kind = "reaction_add"
	ReactionRemove       Kind = "reaction_remove"
	Pin                  Kind = "pin"
	Unpin                Kind = "unpin"
	ReadReceipt          Kind = "read_receipt"
	Typing               Kind = "typing"
	GroupUpdated         Kind = "group_updated"
	MemberAdded          Kind = "member_added"
	MemberRemoved        Kind = "member_removed"
	RemovalProposed      Kind = "member_removal_proposed"
	RoleChanged          Kind = "role_changed"
	MemberRestricted     Kind = "member_restricted"
	OwnershipTransferred Kind = "ownership_transferred"
	System               Kind = "system"
)

var kinds = map[Kind]bool{
	Message: true, Poll: true, PollVote: true, Media: true, Reply: true, Edit: true, Delete: true,
	ReactionAdd: true, ReactionRemove: true, Pin: true, Unpin: true, ReadReceipt: true, Typing: true,
	GroupUpdated: true, MemberAdded: true, MemberRemoved: true, RemovalProposed: true, RoleChanged: true,
	MemberRestricted: true, OwnershipTransferred: true, System: true,
}

// Control reports whether an event changes the group itself and takes part in the
// chain of control events.
func (k Kind) Control() bool {
	switch k {
	case GroupUpdated, MemberAdded, MemberRemoved, RoleChanged, MemberRestricted, OwnershipTransferred:
		return true
	}
	return false
}

// Clock is a hybrid logical clock.
type Clock struct {
	Physical int64 // ms
	Logical  int64
}

const maxLogical = 1_000_000

// Tick returns the clock of an event made at now after one with clock c.
func (c Clock) Tick(now int64) Clock {
	switch {
	case now > c.Physical:
		return Clock{now, 0}
	case c.Logical < maxLogical:
		return Clock{c.Physical, c.Logical + 1}
	case c.Physical < math.MaxInt64:
		return Clock{c.Physical + 1, 0}
	}
	return c
}

func (c Clock) Compare(o Clock) int {
	return cmp.Or(cmp.Compare(c.Physical, o.Physical), cmp.Compare(c.Logical, o.Logical))
}

// Event is group_event_v1.
type Event struct {
	GroupID     string
	ID          string
	Epoch       int64
	Kind        Kind
	Fingerprint string // of the author
	Device      string // of the author
	SigningKey  string // of the author, Base64
	Sequence    int64
	Previous    string // event of the author before this one, or empty
	Head        string // last control event the author knew, or empty
	Clock       Clock
	Target      string // or empty
	Nonce       string
	Ciphertext  string
	Signature   string
	Expires     int64 // ms, or 0
	// Tombstone marks the place of a deleted event. It carries no content and no
	// signature, so nothing in it is proven.
	Tombstone bool
}

// ParseEvent reads an event and checks that its ID is that of its content. The
// signature is still to be verified.
func ParseEvent(f Fields) (Event, error) {
	r := &reader{f: f}
	r.frame(TypeEvent)
	e := Event{
		GroupID: r.token("group_id"), ID: r.hash("event_id"), Epoch: r.positive("epoch"), Kind: Kind(r.str("kind")),
		Device: r.hash("author_device_id"), Sequence: r.positive("author_sequence"),
		Previous: r.optionalHash("previous_author_event"), Head: r.optionalHash("control_head"),
		Clock: Clock{r.positive("hlc_physical_ms"), r.optionalInteger("hlc_logical")}, Target: r.optionalHash("target_event_id"),
		Expires: r.optionalInteger("expires_at_ms"), Tombstone: r.flag("is_tombstoned"),
	}
	r.check(e.Clock.Logical <= maxLogical)
	// The first event of an author has none before it, and only that one.
	r.check((e.Sequence == 1) == (e.Previous == ""))
	if e.Tombstone {
		// What is left of the author's identity is not needed.
		e.Expires = 0
		if err := r.err(); err != nil {
			return Event{}, err
		}
		if !kinds[e.Kind] {
			return Event{}, ErrKind
		}
		return e, nil
	}
	e.Fingerprint, e.SigningKey = r.key32("author_fingerprint"), r.key32("author_signing_key")
	r.check(e.Device == DeviceID(e.Fingerprint))
	e.Nonce = r.data("nonce", crypto.GroupAEADNonceSize)
	e.Ciphertext = r.bounded("ciphertext", 16, MaxPlaintext+16)
	e.Signature = r.data("signature", ed25519.SignatureSize)
	if err := r.err(); err != nil {
		return Event{}, err
	}
	// Kotlin takes an event without a suite for v1.
	if s := r.optional("crypto_suite"); r.failed {
		return Event{}, ErrFrame
	} else if s != "" && s != Suite {
		return Event{}, ErrSuite
	}
	if !kinds[e.Kind] {
		return Event{}, ErrKind
	}
	if e.ID != sum(e.canonical()) {
		return Event{}, ErrFrame
	}
	return e, nil
}

func (e Event) canonical() string {
	return lines(crypto.GroupSignatureDomain, version, e.GroupID, e.Epoch, string(e.Kind), e.Fingerprint, e.Device, e.SigningKey,
		e.Sequence, e.Previous, e.Head, e.Clock.Physical, e.Clock.Logical, e.Target, e.Nonce, e.Ciphertext, Suite, e.Expires)
}

func (e Event) aad() []byte {
	return []byte(crypto.GroupAADContextV1 + lines(e.GroupID, e.Epoch, string(e.Kind), e.Device, e.Sequence, e.Head))
}

// Verify checks the signature with the author's key from the roster.
func (e Event) Verify(key ed25519.PublicKey) error {
	if e.Tombstone {
		return ErrSignature
	}
	return verify(key, e.SigningKey, e.canonical(), e.Signature)
}

// Open decrypts the content. Verify comes first.
func (e Event) Open(secret []byte) (Fields, error) {
	if e.Tombstone {
		return nil, ErrFrame
	}
	plain, err := crypto.GroupDecrypt(secret, e.aad(), e.Nonce, e.Ciphertext)
	if err != nil || len(plain) > MaxPlaintext {
		return nil, ErrFrame
	}
	defer crypto.Zeroize(plain)
	return Decode(plain)
}

// Fields returns the frame.
func (e Event) Fields() Fields {
	f := Fields{
		"type": TypeEvent, "version": version, "group_id": e.GroupID, "event_id": e.ID, "epoch": e.Epoch, "kind": string(e.Kind),
		"author_fingerprint": e.Fingerprint, "author_device_id": e.Device, "author_signing_key": e.SigningKey,
		"author_sequence": e.Sequence, "previous_author_event": orNil(e.Previous), "control_head": orNil(e.Head),
		"hlc_physical_ms": e.Clock.Physical, "hlc_logical": e.Clock.Logical, "target_event_id": orNil(e.Target),
		"nonce": e.Nonce, "ciphertext": e.Ciphertext, "signature": e.Signature, "crypto_suite": Suite,
	}
	if e.Expires > 0 {
		f["expires_at_ms"] = e.Expires
	}
	if e.Tombstone {
		f["is_tombstoned"] = true
	}
	return f
}

// Seal encrypts content, names the event and signs it. The caller has filled in
// everything else.
func (e Event) Seal(s Signer, secret, content []byte) (Event, error) {
	if e.Tombstone || len(content) > MaxPlaintext || !kinds[e.Kind] {
		return Event{}, ErrFrame
	}
	e.SigningKey, e.Device = s.Public(), DeviceID(e.Fingerprint)
	var err error
	if e.Nonce, e.Ciphertext, err = crypto.GroupEncrypt(secret, e.aad(), content); err != nil {
		return Event{}, ErrFrame
	}
	e.ID = sum(e.canonical())
	if e.Signature, err = s.sign(e.canonical()); err != nil {
		return Event{}, ErrSignature
	}
	// Nothing leaves that could not be read again.
	return ParseEvent(e.Fields())
}

// Bury returns what is left of a deleted event.
func (e Event) Bury() Event {
	return Event{GroupID: e.GroupID, ID: e.ID, Epoch: e.Epoch, Kind: e.Kind, Fingerprint: e.Fingerprint, Device: e.Device,
		SigningKey: e.SigningKey, Sequence: e.Sequence, Previous: e.Previous, Head: e.Head, Clock: e.Clock, Target: e.Target, Tombstone: true}
}

// Compare orders the timeline.
func (e Event) Compare(o Event) int {
	return cmp.Or(e.Clock.Compare(o.Clock), cmp.Compare(e.Device, o.Device), cmp.Compare(e.Sequence, o.Sequence), cmp.Compare(e.ID, o.ID))
}
