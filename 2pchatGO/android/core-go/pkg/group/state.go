package group

import (
	"crypto/ed25519"
	"encoding/base64"
	"maps"
	"slices"
	"strings"
)

// Joining is the state of this device between its answer to an invite and the
// roster of the owner. No frame carries it.
const Joining Status = "JOINING"

// Interval is a membership: the epochs from Joined to before Removed.
type Interval struct{ Joined, Removed int64 } // Removed is 0 while it lasts

func (i Interval) covers(epoch int64) bool {
	return epoch >= i.Joined && (i.Removed == 0 || epoch < i.Removed)
}

// Person is a member, also a former one.
type Person struct {
	Device, Fingerprint, Name string
	SigningKey                string // empty until the owner named it
	Role                      Role
	Permissions               Permission
	Status                    Status
	Intervals                 []Interval
	InvitedAt                 int64 // ms
	// Suspect is set when the person signed two events for one place.
	Suspect bool
	// Of one who left: the last event the owner knew of then, and what it was.
	Until int64   `json:",omitempty"`
	Was   *Rights `json:",omitempty"`
}

// Rights of a person.
type Rights struct {
	Role        Role
	Permissions Permission
	Status      Status
}

// former returns a person who left as it was when it made an event, or nil.
func (p *Person) former(sequence int64) *Person {
	if p.Was == nil || sequence > p.Until {
		return nil
	}
	q := *p
	q.Role, q.Permissions, q.Status = p.Was.Role, p.Was.Permissions, p.Was.Status
	return &q
}

func (p *Person) participates() bool {
	return p != nil && (p.Status == Active || p.Status == Restricted)
}

// In reports whether the person was a member in an epoch.
func (p *Person) In(epoch int64) bool {
	return slices.ContainsFunc(p.Intervals, func(i Interval) bool { return i.covers(epoch) })
}

// joined returns the epoch in which the present or last membership began.
func (p *Person) joined() int64 {
	if len(p.Intervals) == 0 {
		return 0
	}
	return p.Intervals[len(p.Intervals)-1].Joined
}

// Key returns the signing key, or nil.
func (p *Person) Key() ed25519.PublicKey {
	if b, ok := unbase64(p.SigningKey); ok && len(b) == ed25519.PublicKeySize {
		return b
	}
	return nil
}

func (p *Person) open(epoch int64) {
	if n := len(p.Intervals); n == 0 || p.Intervals[n-1].Removed != 0 {
		p.Intervals = append(p.Intervals, Interval{Joined: epoch})
	}
}

func (p *Person) close(epoch int64) {
	if n := len(p.Intervals); n > 0 && p.Intervals[n-1].Removed == 0 {
		p.Intervals[n-1].Removed = epoch
	}
}

// may reports whether a person has a permission.
func (p *Person) may(need Permission) bool {
	if !p.participates() {
		return false
	}
	if p.Role == Owner {
		return true
	}
	rights := p.Permissions
	if p.Role == Member && p.Status == Active {
		rights |= InviteMembers // as in Kotlin, for groups made before it was a right
	}
	return rights&need == need
}

func rank(role Role) int {
	switch role {
	case Owner:
		return 4
	case Administrator:
		return 3
	case Moderator:
		return 2
	case Member:
		return 1
	}
	return 0
}

// above reports whether a may act on b.
func (p *Person) above(target *Person) bool {
	return target != nil && p.Device != target.Device && target.Role != Owner && rank(p.Role) > rank(target.Role)
}

// Verdict of an event that has its place in the log.
type Verdict string

const (
	Accepted Verdict = "accepted"
	// Skipped events are signed and in their place, but mean nothing here: their
	// author had no right, or left before they came. They are kept so that the
	// log has no gap and can be passed on.
	Skipped Verdict = "skipped"
)

// Entry is an event of the log.
type Entry struct {
	Event   Event
	Verdict Verdict
	// Grave: only the tombstone is known; see receiveTombstone.
	Grave bool
	// Buried: deleted, the content is gone.
	Buried bool
	// Forgotten: cleared on this device only. It is not passed on.
	Forgotten bool
}

// author is the log of one device.
type author struct {
	base   int64 // what came before it is not asked for
	slots  map[int64]string
	contig int64 // all up to it is here
	last   int64 // highest here
}

func (a *author) add(sequence int64, id string) {
	a.slots[sequence] = id
	a.last = max(a.last, sequence)
	for a.slots[a.contig+1] != "" {
		a.contig++
	}
}

// remove takes back a place that was wrongly filled.
func (a *author) remove(sequence int64) {
	delete(a.slots, sequence)
	a.contig = min(a.contig, max(a.base, sequence-1))
	a.last = a.base
	for n := range a.slots {
		a.last = max(a.last, n)
	}
}

func (a *author) raise(base int64) {
	if base <= a.base {
		return
	}
	a.base = base
	a.contig = max(a.contig, base)
	a.last = max(a.last, base)
	for a.slots[a.contig+1] != "" {
		a.contig++
	}
}

// EpochKey is the secret of an epoch.
type EpochKey struct {
	Secret []byte
	Head   string // control event that began it, or empty
}

// Frozen says why nothing is applied any more.
type Frozen struct {
	Reason string
	Events []Event // signed proof, if any
}

const (
	FrozenFork  = "fork"  // two control events after one
	FrozenEpoch = "epoch" // an epoch no client can follow
	FrozenKey   = "key"   // another key for a known identity
)

// Info are the settings of a group.
type Info struct {
	Title, About        string
	Avatar, Wallpaper   string // Base64
	Dim                 int64
	Blur                bool
	AdminsOnly, TorOnly bool
}

// Issued is an invite this device gave as the owner.
type Issued struct {
	Device, Head string
	Epoch        int64
	Created      int64
}

// State is all that is known of one group. It changes only by Apply, so that a
// log of changes gives the same state again.
type State struct {
	ID          string
	Local       string // device
	Owner       string // device
	Info        Info
	Epoch       int64
	Head        string
	People      map[string]*Person
	Lineage     []Transition
	Keys        map[int64]EpochKey
	Entries     map[string]*Entry
	Order       []string // accepted messages of the timeline
	Held        map[string]Event
	heldVia     map[string]string
	Issued      map[string]Issued
	Pages       map[int64]RosterPage
	Frozen      *Frozen
	Pinned      string
	Clock       Clock
	NextOwn     int64 // sequence of the next event of this device
	LastOwn     string
	Executed    map[string]bool // proposals that became control events
	Responded   string          // invite that this device answered
	Cleared     int64           // the secrets of epochs before it were cleared
	authors     map[string]*author
	heads       map[string]string // of the chain; each to the one before it
	children    map[string]string // control event to the one after it
	targets     map[string][]string
	heldByActor map[string]int
	reads       map[string]string    // by device: the last message it has read
	onions      map[string]OnionNote // by device
	begun       map[int64]string     // control event that began an epoch
	heirs       Heirs
	// Returning: the owner was away for so long that a successor may have taken
	// over. Until the members say otherwise it does not change the group. It is not
	// stored.
	Returning bool
}

func newState() *State {
	return &State{
		People: map[string]*Person{}, Keys: map[int64]EpochKey{}, Entries: map[string]*Entry{}, Held: map[string]Event{},
		heldVia: map[string]string{}, Issued: map[string]Issued{}, Pages: map[int64]RosterPage{}, NextOwn: 1, Executed: map[string]bool{},
		authors: map[string]*author{}, heads: map[string]string{}, children: map[string]string{}, targets: map[string][]string{},
		heldByActor: map[string]int{}, reads: map[string]string{}, onions: map[string]OnionNote{},
		begun: map[int64]string{},
	}
}

func (s *State) author(device string) *author {
	a := s.authors[device]
	if a == nil {
		a = &author{slots: map[int64]string{}}
		s.authors[device] = a
	}
	return a
}

// peek returns the log of a device without making one.
func (s *State) peek(device string) *author {
	if a := s.authors[device]; a != nil {
		return a
	}
	return &author{}
}

// Me returns this device.
func (s *State) Me() *Person { return s.People[s.Local] }

// IsMember reports whether this device is a member whose roster is here.
func (s *State) IsMember() bool { return s.Me().participates() }

// IsOwner reports whether this device is the owner.
func (s *State) IsOwner() bool { return s.Local == s.Owner && s.Me().participates() }

// Participants returns the devices of the members, sorted.
func (s *State) Participants() []string {
	var out []string
	for _, d := range slices.Sorted(maps.Keys(s.People)) {
		if s.People[d].participates() {
			out = append(out, d)
		}
	}
	return out
}

// ByFingerprint returns the person of a fingerprint.
func (s *State) ByFingerprint(fingerprint string) *Person { return s.People[DeviceID(fingerprint)] }

// Cursors returns for every author up to where its events are here.
func (s *State) Cursors() map[string]int64 {
	out := make(map[string]int64, len(s.People))
	for d := range s.People {
		out[d] = 0
		if a := s.authors[d]; a != nil {
			out[d] = a.contig
		}
	}
	return out
}

// Since returns the events of an author after a sequence that a person may have.
func (s *State) Since(device string, after int64, reader *Person, limit int) (out []Event, more bool) {
	a := s.authors[device]
	if a == nil || reader == nil {
		return nil, false
	}
	var sequences []int64
	for n := range a.slots {
		if n > after {
			sequences = append(sequences, n)
		}
	}
	slices.Sort(sequences)
	for _, n := range sequences {
		e := s.Entries[a.slots[n]]
		if e == nil || e.Forgotten || !reader.In(e.Event.Epoch) {
			continue
		}
		if len(out) == limit {
			return out, true
		}
		if e.Buried || e.Grave {
			t := e.Event.Bury()
			if p := s.People[device]; p != nil {
				t.Fingerprint, t.SigningKey = p.Fingerprint, p.SigningKey
			}
			out = append(out, t)
		} else {
			out = append(out, e.Event)
		}
	}
	return out, false
}

// Content opens an event of the log.
func (s *State) Content(id string) Fields {
	e := s.Entries[id]
	if e == nil || e.Buried || e.Grave || e.Forgotten {
		return nil
	}
	f, err := e.Event.Open(s.Keys[e.Event.Epoch].Secret)
	if err != nil {
		return nil
	}
	return f
}

// canonical reports whether a control event is on the chain. Before the first one
// the head is empty.
func (s *State) canonical(head string) bool {
	_, ok := s.heads[head]
	return ok
}

// Change is one step of the state. Exactly one field is set.
type Change struct {
	Create  *Create     `json:"create,omitempty"`
	Place   *Place      `json:"place,omitempty"`
	Hold    *Hold       `json:"hold,omitempty"`
	Drop    string      `json:"drop,omitempty"` // held event
	Key     *KeyChange  `json:"key,omitempty"`
	Page    Fields      `json:"page,omitempty"`   // roster page of the owner
	Roster  *Roster     `json:"roster,omitempty"` // the pages are complete
	Issue   *IssueOf    `json:"issue,omitempty"`
	Join    *Create     `json:"join,omitempty"` // again, or with a newer invite
	Freeze  *Freeze     `json:"freeze,omitempty"`
	Suspect string      `json:"suspect,omitempty"` // device
	Unearth *Place      `json:"unearth,omitempty"` // the original of a grave
	Forget  *ForgetText `json:"forget,omitempty"`
	Left    bool        `json:"left,omitempty"` // only the counter stays
	// Restore and Fill stand for changes that were cleared.
	Restore *Snapshot `json:"restore,omitempty"`
	Fill    *Filled   `json:"fill,omitempty"`
}

// Create begins a group, as the owner or from an invite.
type Create struct {
	ID, Local, Owner string
	Info             Info
	Epoch            int64
	Head             string
	People           []Person
	Lineage          []Fields
	Secret           []byte
	Cursors          map[string]int64
	InviteID         string
}

// Place puts an event in the log.
type Place struct {
	Event   Fields
	Verdict Verdict
	Grave   bool
}

// Hold keeps an event until what it needs is here.
type Hold struct {
	Event Fields
	Via   string // device that brought it
}

// KeyChange adds the secret of an epoch.
type KeyChange struct {
	Epoch  int64
	Secret []byte
	Head   string
}

// Roster completes joining.
type Roster struct {
	Head  string
	Epoch int64
}

// IssueOf records an invite given.
type IssueOf struct {
	ID string
	Issued
}

// Freeze stops the group.
type Freeze struct {
	Reason string
	Events []Fields
}

// ForgetText clears the messages, but neither the chain of control events nor the
// counter of this device.
type ForgetText struct{}

// Apply makes a change that was decided before. It fails only on a damaged log.
func (s *State) Apply(c Change) error {
	switch {
	case c.Create != nil:
		return s.applyCreate(*c.Create, false)
	case c.Join != nil:
		return s.applyCreate(*c.Join, true)
	case c.Place != nil:
		e, err := ParseEvent(c.Place.Event)
		if err != nil {
			return err
		}
		return s.applyPlace(e, *c.Place)
	case c.Unearth != nil:
		e, err := ParseEvent(c.Unearth.Event)
		if err != nil {
			return err
		}
		if was := s.Entries[e.ID]; was != nil {
			s.author(was.Event.Device).remove(was.Event.Sequence)
			delete(s.Entries, e.ID)
			s.Order = slices.DeleteFunc(s.Order, func(id string) bool { return id == e.ID })
		}
		return s.applyPlace(e, *c.Unearth)
	case c.Hold != nil:
		e, err := ParseEvent(c.Hold.Event)
		if err != nil {
			return err
		}
		if _, ok := s.Held[e.ID]; !ok {
			s.Held[e.ID] = e
			s.heldVia[e.ID] = c.Hold.Via
			s.heldByActor[s.holder(e, c.Hold.Via)]++
		}
	case c.Drop != "":
		s.unhold(c.Drop)
	case c.Key != nil:
		if _, ok := s.Keys[c.Key.Epoch]; !ok {
			s.Keys[c.Key.Epoch] = EpochKey{c.Key.Secret, c.Key.Head}
		}
	case c.Page != nil:
		p, err := ParseRosterPage(c.Page)
		if err != nil {
			return err
		}
		s.Pages[p.Page] = p
	case c.Roster != nil:
		s.applyRoster()
	case c.Issue != nil:
		s.Issued[c.Issue.ID] = c.Issue.Issued
	case c.Freeze != nil:
		if s.Frozen == nil {
			s.Frozen = &Frozen{Reason: c.Freeze.Reason}
			for _, f := range c.Freeze.Events {
				if e, err := ParseEvent(f); err == nil {
					s.Frozen.Events = append(s.Frozen.Events, e)
				}
			}
		}
	case c.Suspect != "":
		if p := s.People[c.Suspect]; p != nil {
			p.Suspect = true
		}
	case c.Forget != nil:
		s.applyForget()
	case c.Restore != nil:
		return s.restore(*c.Restore)
	case c.Fill != nil:
		return s.fill(*c.Fill)
	case c.Left:
		s.applyLeft()
	default:
		return ErrFrame
	}
	return nil
}

func (s *State) applyCreate(c Create, again bool) error {
	if !again {
		s.ID, s.Local = c.ID, c.Local
	}
	s.Owner, s.Info, s.Epoch, s.Head, s.Responded = c.Owner, c.Info, c.Epoch, c.Head, c.InviteID
	if again {
		// The old roster is not trusted until the owner sends the new one.
		for d, p := range s.People {
			if d != c.Owner && d != s.Local && p.participates() {
				p.Status, p.Role, p.Permissions = Left, leftRole, 0
				p.close(c.Epoch)
			}
		}
		clear(s.Pages)
		for id := range s.Held {
			s.unhold(id)
		}
		s.heads, s.children = map[string]string{}, map[string]string{}
		s.heirs = Heirs{}
		s.Frozen = nil
	}
	s.heads[c.Head] = ""
	for _, p := range c.People {
		p.Intervals = slices.Clone(p.Intervals)
		if old := s.People[p.Device]; old != nil {
			p.Intervals = append(slices.Clone(old.Intervals), p.Intervals...)
			if old.Intervals != nil && old.Intervals[len(old.Intervals)-1].Removed == 0 {
				p.Intervals = old.Intervals
			}
			if old.SigningKey != "" {
				p.SigningKey = old.SigningKey
			}
		}
		s.People[p.Device] = &p
	}
	s.Lineage = nil
	for _, f := range c.Lineage {
		t, err := ParseTransition(f)
		if err != nil {
			return err
		}
		s.Lineage = append(s.Lineage, t)
	}
	s.Keys[c.Epoch] = EpochKey{c.Secret, c.Head}
	for d, n := range c.Cursors {
		s.author(d).raise(n)
	}
	if n := c.Cursors[s.Local]; n >= s.NextOwn {
		// The events before are lost here. Others know the one at n, so the next
		// place is left free rather than filled with a wrong reference.
		s.NextOwn = n + 2
		s.LastOwn = sum("lost\x00" + s.ID)
	}
	return nil
}

// Timeline reports whether an event is shown as a message.
func (k Kind) Timeline() bool { return k == Message || k == Reply || k == Poll || k == Media }

func (s *State) applyPlace(e Event, p Place) error {
	s.unhold(e.ID)
	if s.Entries[e.ID] != nil {
		return nil
	}
	entry := &Entry{Event: e, Verdict: p.Verdict, Grave: p.Grave, Buried: p.Grave}
	s.Entries[e.ID] = entry
	s.author(e.Device).add(e.Sequence, e.ID)
	if e.Device == s.Local && e.Sequence >= s.NextOwn {
		s.NextOwn, s.LastOwn = e.Sequence+1, e.ID
	}
	if p.Verdict != Accepted {
		return nil
	}
	if s.Clock.Compare(e.Clock) < 0 {
		s.Clock = e.Clock
	}
	if e.Kind.Control() {
		return s.applyControl(e)
	}
	if e.Target != "" {
		s.targets[e.Target] = append(s.targets[e.Target], e.ID)
	}
	switch {
	case e.Kind.Timeline():
		i, _ := slices.BinarySearchFunc(s.Order, e, func(id string, e Event) int { return s.Entries[id].Event.Compare(e) })
		s.Order = slices.Insert(s.Order, i, e.ID)
		for _, id := range s.targets[e.ID] {
			switch by := s.Entries[id].Event; {
			case by.Kind == Delete && names(s.Content(id), e, true):
				entry.bury()
			case by.Kind == ReadReceipt:
				s.noteRead(by)
			}
		}
	case e.Kind == Delete:
		if target := s.Entries[e.Target]; target != nil {
			target.bury()
		}
		s.repin()
	case e.Kind == System:
		s.noteOnion(e)
		s.noteHeir(e)
	case e.Kind == ReadReceipt:
		s.noteRead(e)
	case e.Kind == Pin || e.Kind == Unpin:
		s.repin()
	}
	return nil
}

// bury removes the content of a deleted event.
func (e *Entry) bury() { e.Event, e.Buried = e.Event.Bury(), true }

// repin finds the pinned message: that of the latest pin not undone.
func (s *State) repin() {
	var latest *Event
	s.Pinned = ""
	for _, ids := range s.targets {
		for _, id := range ids {
			e := s.Entries[id]
			if e.Event.Kind != Pin && e.Event.Kind != Unpin {
				continue
			}
			if target := s.Entries[e.Event.Target]; target != nil && target.Buried {
				continue
			}
			if latest == nil || latest.Compare(e.Event) < 0 {
				latest = &e.Event
			}
		}
	}
	if latest != nil && latest.Kind == Pin {
		s.Pinned = latest.Target
	}
}

func (s *State) holder(e Event, via string) string {
	if p := s.People[e.Device]; p != nil && p.SigningKey != "" {
		return e.Device
	}
	return "via " + via
}

func (s *State) unhold(id string) {
	if _, ok := s.Held[id]; !ok {
		return
	}
	// The holder may be known by another name now, so counts are made anew.
	delete(s.Held, id)
	delete(s.heldVia, id)
	clear(s.heldByActor)
	for id, e := range s.Held {
		s.heldByActor[s.holder(e, s.heldVia[id])]++
	}
}

func (s *State) applyRoster() {
	listed := map[string]bool{}
	for _, page := range s.Pages {
		for _, m := range page.Members {
			listed[m.Device] = true
			p := s.People[m.Device]
			if p == nil {
				p = &Person{Device: m.Device, Fingerprint: m.Fingerprint}
				s.People[m.Device] = p
			}
			p.Name, p.Role, p.Permissions, p.Status = CleanName(m.Name), m.Role, m.Permissions, m.Status
			if m.Status != Invited && p.SigningKey == "" {
				p.SigningKey = m.SigningKey
			}
			if p.participates() {
				if n := len(p.Intervals); n == 0 || p.Intervals[n-1].Removed != 0 {
					p.Intervals = append(p.Intervals, Interval{Joined: m.Joined})
				}
			}
			s.author(m.Device).raise(m.Sequence)
		}
	}
	clear(s.Pages)
}

func (s *State) applyForget() {
	for _, e := range s.Entries {
		if !e.Event.Kind.Control() && e.Event.Kind != System {
			e.bury()
			e.Forgotten = true
		}
	}
	for epoch := range s.Keys {
		if epoch < s.Epoch {
			delete(s.Keys, epoch)
		}
	}
	s.Cleared = s.Epoch
	s.Order, s.Pinned = nil, ""
	s.targets, s.reads = map[string][]string{}, map[string]string{}
}

// applyLeft leaves what is needed should this device ever come back.
func (s *State) applyLeft() {
	id, local, next, last := s.ID, s.Local, s.NextOwn, s.LastOwn
	me := s.Me()
	*s = *newState()
	s.ID, s.Local, s.NextOwn, s.LastOwn = id, local, next, last
	if me != nil {
		me.Status, me.Role, me.Permissions = Left, leftRole, 0
		s.People[local] = me
	}
}

// CleanName makes a name from a frame fit to be shown.
func CleanName(name string) string {
	name = strings.Join(strings.FieldsFunc(name, func(r rune) bool {
		return r < ' ' || r == 0x7f || r >= 0x80 && r < 0xa0 || r >= 0x200b && r <= 0x200f || r >= 0x2028 && r <= 0x202e || r >= 0x2060 && r <= 0x206f || r == 0xfeff
	}), " ")
	return strings.TrimSpace(name)
}

func pictureBytes(text string) ([]byte, bool) {
	if len(text) > base64.StdEncoding.EncodedLen(maxPicture) {
		return nil, false
	}
	b, ok := unbase64(text)
	return b, ok && len(b) > 0 && len(b) <= maxPicture
}
