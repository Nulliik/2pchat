package group

import (
	"slices"
	"strconv"
	"strings"
	"time"
)

// An owner may name a successor, who may take the group over once the owner has
// said nothing for a time. The certificate is a Transition signed ahead: its nonce
// tells the days of silence, and it names no control event, as none is known yet.
// So invites prove a succession as they do any other change of owner.
//
// The owner names the successor in a System event and repeats it, which is a sign
// of life too. The successor claims the group with a control event of its own.
// Whether a claim is good depends only on what the owner said before it. An owner
// who comes back later gives way, or the members would be divided.

const (
	MinSilence = 7 // days
	MaxSilence = 180

	heirMark = "succession-v1-"
	maxHeirs = 64
	day      = int64(24 * time.Hour / time.Millisecond)
)

// Heir is what the owner said last about a successor, up to a next one.
type Heir struct {
	Clock       Clock
	Certificate Fields `json:",omitempty"` // nil if there is none
}

// Heirs are the successors that the present owner named, the oldest first.
type Heirs struct {
	List  []Heir `json:",omitempty"`
	Clock Clock  // of the last word about it
	Epoch int64  // in which it was said
}

// silence returns the days after which a transition signed ahead may be used, or 0
// for any other one.
func (t Transition) silence() int64 {
	rest, ok := strings.CutPrefix(t.Nonce, heirMark)
	text, _, found := strings.Cut(rest, "-")
	days, err := strconv.ParseInt(text, 10, 64)
	if !ok || !found || err != nil || days < MinSilence || days > MaxSilence {
		return 0
	}
	return days
}

// Appoint names the successor, or none if device is empty.
func (s *State) Appoint(k Signer, device string, days, now int64) (Event, []Change, error) {
	me, to := s.Me(), s.People[device]
	if !s.IsOwner() {
		return Event{}, nil, ErrDenied
	}
	if device == "" {
		return s.Emit(k, System, Fields{"successor": ""}, "", now)
	}
	if to == nil || device == s.Local || to.Status != Active || to.SigningKey == "" || days < MinSilence || days > MaxSilence || len(s.Lineage) >= MaxTransitions {
		return Event{}, nil, ErrDenied
	}
	t, err := Transition{GroupID: s.ID, PreviousAnchor: s.anchor(), Sequence: int64(len(s.Lineage) + 1),
		OldFingerprint: me.Fingerprint, OldDevice: me.Device, NewFingerprint: to.Fingerprint, NewDevice: to.Device, NewKey: to.SigningKey,
		Created: now, Nonce: heirMark + strconv.FormatInt(days, 10) + "-" + randomHex()[:32]}.Sign(k)
	if err != nil {
		return Event{}, nil, err
	}
	return s.Emit(k, System, Fields{"successor": t.Fields()}, "", now)
}

// RepeatHeir tells the members again who the successor is, and that the owner is
// there. If the successor is no member any more, it says that there is none.
func (s *State) RepeatHeir(k Signer, now int64) (Event, []Change, error) {
	t, ok := s.Successor()
	if !ok {
		return s.Appoint(k, "", 0, now)
	}
	return s.Emit(k, System, Fields{"successor": t.Fields()}, "", now)
}

// noteHeir keeps what the owner says about a successor.
func (s *State) noteHeir(e Event) {
	word, ok := s.Content(e.ID)["successor"]
	if !ok || e.Device != s.Owner {
		return
	}
	heir := Heir{Clock: e.Clock}
	if f, ok := word.(Fields); ok {
		t, err := ParseTransition(f)
		if err != nil || !s.appointed(t) {
			return
		}
		heir.Certificate = f
	}
	if s.heirs.Clock.Compare(e.Clock) < 0 {
		s.heirs.Clock, s.heirs.Epoch = e.Clock, e.Epoch
	}
	list := s.heirs.List
	i, _ := slices.BinarySearchFunc(list, heir.Clock, func(h Heir, c Clock) int { return h.Clock.Compare(c) })
	switch {
	case i > 0 && list[i-1].id() == heir.id():
		return
	case i < len(list) && list[i].id() == heir.id():
		list[i].Clock = heir.Clock
		return
	}
	list = slices.Insert(list, i, heir)
	s.heirs.List = list[max(0, len(list)-maxHeirs):]
}

func (h Heir) id() string {
	if h.Certificate == nil {
		return ""
	}
	t, _ := ParseTransition(h.Certificate)
	return t.ID()
}

// appointed reports whether the present owner signed a certificate in this tenure.
func (s *State) appointed(t Transition) bool {
	owner := s.People[s.Owner]
	return owner != nil && t.silence() > 0 && t.GroupID == s.ID && t.Sequence == int64(len(s.Lineage)+1) && t.PreviousAnchor == s.anchor() &&
		t.OldFingerprint == owner.Fingerprint && t.OldKey == owner.SigningKey && t.Verify(owner.Key()) == nil
}

// heirAt returns the last word about a successor up to a time.
func (s *State) heirAt(c Clock) (Heir, bool) {
	for _, h := range slices.Backward(s.heirs.List) {
		if h.Clock.Compare(c) <= 0 {
			return h, true
		}
	}
	return Heir{}, false
}

// Successor returns the certificate of the present successor.
func (s *State) Successor() (Transition, bool) {
	n := len(s.heirs.List)
	if n == 0 || s.heirs.List[n-1].Certificate == nil {
		return Transition{}, false
	}
	t, err := ParseTransition(s.heirs.List[n-1].Certificate)
	p := s.People[t.NewDevice]
	return t, err == nil && s.appointed(t) && p.participates() && p.SigningKey == t.NewKey
}

// HeirNamed reports whether the last word names a successor, even one who is no
// member any more, and when and in which epoch it was said.
func (s *State) HeirNamed() (named bool, at, epoch int64) {
	n := len(s.heirs.List)
	return n > 0 && s.heirs.List[n-1].Certificate != nil, s.heirs.Clock.Physical, s.heirs.Epoch
}

// heard returns when the owner spoke last up to a time.
func (s *State) heard(until int64) int64 {
	var last int64
	for _, id := range s.peek(s.Owner).slots {
		if at := s.Entries[id].Event.Clock.Physical; at <= until {
			last = max(last, at)
		}
	}
	return last
}

// Silence returns the days after which the successor may claim the group, and when
// that is.
func (s *State) Silence() (days, from int64) {
	t, ok := s.Successor()
	if !ok {
		return 0, 0
	}
	days = t.silence()
	return days, max(s.heard(maxInteger), s.heirs.Clock.Physical) + days*day
}

// Claim takes the group over from an owner who has been silent for long enough.
func (s *State) Claim(k Signer, now int64) (Event, []Change, error) {
	t, ok := s.Successor()
	if _, from := s.Silence(); !ok || t.NewDevice != s.Local || now < from {
		return Event{}, nil, ErrDenied
	}
	return s.Emit(k, OwnershipTransferred, Fields{"member_device_id": s.Local, "owner_transition": t.Fields()}, t.ID(), now)
}

// claimed judges a claim. wait means that the certificate is not known here yet.
func (s *State) claimed(by *Person, c control, e Event) (ok, wait bool) {
	t := c.transition
	if c.kind != OwnershipTransferred || by.Device == s.Owner || by.Status != Active || c.device != by.Device || c.alien || e.Target != t.ID() ||
		t.NewDevice != by.Device || t.NewKey != by.SigningKey || len(s.Lineage) >= MaxTransitions || !s.appointed(t) {
		return false, false
	}
	// It must be later than what its author said before.
	if before := s.Entries[e.Previous]; before != nil && before.Event.Clock.Compare(e.Clock) >= 0 {
		return false, false
	}
	heir, known := s.heirAt(e.Clock)
	if !known {
		return false, true
	}
	return heir.id() == t.ID() && e.Clock.Physical-s.heard(e.Clock.Physical) >= t.silence()*day, false
}

// claim reports whether a control event of the log was a claim.
func (s *State) claim(e Event) (old string, ok bool) {
	c, err := parseControl(e.Kind, s.Content(e.ID))
	return c.transition.OldDevice, err == nil && c.kind == OwnershipTransferred && c.transition.OldDevice != e.Device
}
