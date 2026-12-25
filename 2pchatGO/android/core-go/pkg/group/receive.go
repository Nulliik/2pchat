package group

import (
	"errors"
	"slices"
	"strings"
)

var (
	// ErrRefused: the event is not true, or not for this group.
	ErrRefused = errors.New("refused")
	// ErrEquivocation: its author signed another event for the same place.
	ErrEquivocation = errors.New("equivocation")
	ErrFrozen       = errors.New("frozen")
	// ErrFull: there is no room to keep the event until it can be read.
	ErrFull = errors.New("full")
)

const (
	MaxSkew        = 5 * 60 * 1000 // ms
	maxGap         = 4096
	maxHeldAuthor  = 200
	maxHeldGroup   = 2000
	maxHeldUnknown = 50
	maxEmoji       = 64
)

// Outcome says what became of a received event.
type Outcome struct {
	// Stored: it is in the log or was before; the sender may be told so.
	Stored bool
	// New: it was not in the log before.
	New  bool
	Held bool
}

// Receive judges an event that a member brought, its own or that of another. It
// returns the changes to store and apply.
func (s *State) Receive(e Event, via string, now int64) (Outcome, []Change, error) {
	if e.GroupID != s.ID {
		return Outcome{}, nil, ErrRefused
	}
	if e.Tombstone {
		return s.receiveTombstone(e, via, now)
	}
	if entry := s.Entries[e.ID]; entry != nil {
		return s.receiveAgain(e, entry, via, now)
	}
	if s.Frozen != nil {
		return Outcome{}, nil, ErrFrozen
	}
	who := s.People[e.Device]
	if who == nil || who.Key() == nil {
		// Someone who joined by a control event that is not here yet. Nothing can be
		// verified, so few are kept, by who brought them.
		joining := s.Me() != nil && s.Me().Status == Joining
		if s.canonical(e.Head) && !joining && (who == nil || who.Status != Invited) {
			return Outcome{}, nil, ErrRefused
		}
		return s.hold(e, via)
	}
	if e.Fingerprint != who.Fingerprint || e.Verify(who.Key()) != nil {
		return Outcome{}, nil, ErrRefused
	}
	return s.judge(e, who, via, now)
}

// judge decides about an event whose author stands by every field.
func (s *State) judge(e Event, who *Person, via string, now int64) (Outcome, []Change, error) {
	a := s.peek(e.Device)
	if id, taken := a.slots[e.Sequence]; taken && id != e.ID {
		return Outcome{}, s.suspect(e.Device), ErrEquivocation
	}
	for _, held := range s.Held {
		if held.Device == e.Device && held.Sequence == e.Sequence && held.ID != e.ID && held.Verify(who.Key()) == nil {
			return Outcome{}, s.suspect(e.Device), ErrEquivocation
		}
	}
	if e.Sequence > max(a.contig, a.last)+maxGap || e.Sequence <= a.base && e.Device != s.Local {
		return Outcome{}, nil, ErrRefused
	}
	if id := a.slots[e.Sequence-1]; id != "" && id != e.Previous {
		return Outcome{}, s.suspect(e.Device), ErrEquivocation
	}
	if id := a.slots[e.Sequence+1]; id != "" && s.Entries[id].Event.Previous != e.ID {
		return Outcome{}, s.suspect(e.Device), ErrEquivocation
	}
	if e.Clock.Physical > now+MaxSkew {
		return Outcome{}, nil, ErrRefused
	}
	if !s.canonical(e.Head) {
		if s.forked(e) {
			return s.skip(e)
		}
		return s.hold(e, via)
	}
	me := s.Me()
	if me != nil && me.Status == Joining && !s.bootstrap(e) {
		return s.hold(e, via)
	}
	if !who.In(e.Epoch) {
		return Outcome{}, nil, ErrRefused
	}
	if e.Epoch > s.Epoch {
		return s.hold(e, via)
	}
	secret := s.Keys[e.Epoch].Secret
	if secret == nil && e.Epoch < s.Cleared {
		return s.skip(e)
	}
	if secret == nil {
		return s.hold(e, via)
	}
	content, err := e.Open(secret)
	if err != nil || e.Expires != 0 && e.Expires < now {
		return s.skip(e)
	}
	if e.Kind.Control() {
		return s.receiveControl(e, who, content, via)
	}
	ok, wait := s.permitted(e, who, content)
	switch {
	case wait:
		return s.hold(e, via)
	case !ok:
		return s.skip(e)
	}
	return s.place(e)
}

func (s *State) place(e Event) (Outcome, []Change, error) {
	return Outcome{Stored: true, New: true}, []Change{{Place: &Place{Event: e.Fields(), Verdict: Accepted}}}, nil
}

func (s *State) skip(e Event) (Outcome, []Change, error) {
	return Outcome{Stored: true, New: true}, []Change{{Place: &Place{Event: e.Fields(), Verdict: Skipped}}}, nil
}

func (s *State) hold(e Event, via string) (Outcome, []Change, error) {
	if _, ok := s.Held[e.ID]; ok {
		return Outcome{Held: true}, nil, nil
	}
	who, limit := s.holder(e, via), maxHeldAuthor
	if strings.HasPrefix(who, "via ") {
		limit = maxHeldUnknown
	}
	if len(s.Held) >= maxHeldGroup || s.heldByActor[who] >= limit {
		return Outcome{}, nil, ErrFull
	}
	return Outcome{Held: true}, []Change{{Hold: &Hold{Event: e.Fields(), Via: via}}}, nil
}

func (s *State) suspect(device string) []Change {
	if p := s.People[device]; p == nil || p.Suspect {
		return nil
	}
	return []Change{{Suspect: device}}
}

// receiveAgain handles an event whose ID is known. The ID covers everything but
// the signature.
func (s *State) receiveAgain(e Event, was *Entry, via string, now int64) (Outcome, []Change, error) {
	if !was.Grave {
		return Outcome{Stored: true}, nil, nil
	}
	who := s.People[e.Device]
	if who == nil || e.Fingerprint != who.Fingerprint || e.Verify(who.Key()) != nil {
		return Outcome{}, nil, ErrRefused
	}
	if told(was.Event, e) {
		return Outcome{Stored: true}, nil, nil
	}
	// The tombstone was a lie about this event. The real one is judged as any other,
	// and who vouched for the lie with a signed successor is known for it.
	if s.Frozen != nil {
		return Outcome{}, nil, ErrFrozen
	}
	out, changes, err := s.judge(e, who, via, now)
	for i, c := range changes {
		if c.Place != nil {
			changes[i] = Change{Unearth: c.Place}
			if was.Event.Device != e.Device {
				changes = append(changes, s.suspect(was.Event.Device)...)
			}
			break
		}
	}
	return out, changes, err
}

// told reports whether a tombstone said the truth about an event.
func told(grave, e Event) bool {
	return grave.Device == e.Device && grave.Sequence == e.Sequence && grave.Kind == e.Kind && grave.Epoch == e.Epoch && grave.Previous == e.Previous &&
		grave.Head == e.Head && grave.Clock == e.Clock && grave.Target == e.Target
}

// bootstrap reports whether an event may come before the roster does: that which
// makes this device a member, or removes it.
func (s *State) bootstrap(e Event) bool {
	if e.Device != s.Owner || e.Head != s.Head || e.Kind != MemberAdded && e.Kind != MemberRemoved {
		return false
	}
	f, err := e.Open(s.Keys[e.Epoch].Secret)
	if err != nil {
		return false
	}
	c, err := parseControl(e.Kind, f)
	return err == nil && c.device == s.Local && (c.kind == MemberRemoved || c.status == Active)
}

// forked reports whether the head of an event is known and lost.
func (s *State) forked(e Event) bool {
	entry := s.Entries[e.Head]
	return entry != nil && entry.Event.Kind.Control()
}

func (s *State) receiveControl(e Event, by *Person, content Fields, via string) (Outcome, []Change, error) {
	if e.Head != s.Head {
		// Another control event after the same one. From the owner that is a fork,
		// which no one can heal; from others it just came too late.
		next := s.Entries[s.children[e.Head]]
		if next == nil || next.Event.Epoch != e.Epoch || !s.forks(e, by, content, next.Event) {
			return s.skip(e)
		}
		return Outcome{}, []Change{{Freeze: &Freeze{FrozenFork, []Fields{next.Event.Fields(), e.Fields()}}}}, ErrFrozen
	}
	if e.Epoch != s.Epoch {
		return s.skip(e)
	}
	c, err := parseControl(e.Kind, content)
	if err == nil {
		if _, wait := s.claimed(by, c, e); wait {
			return s.hold(e, via)
		}
	}
	if errors.Is(err, ErrSuite) && by.Device == s.Owner {
		return Outcome{}, []Change{{Freeze: &Freeze{FrozenEpoch, []Fields{e.Fields()}}}}, ErrFrozen
	}
	if err != nil || !s.allowed(by, c, e) {
		return s.skip(e)
	}
	if c.next != 0 && c.next != e.Epoch+1 || c.alien {
		if c.kind == MemberAdded || c.kind == MemberRemoved {
			return s.skip(e) // as every client does
		}
		return Outcome{}, []Change{{Freeze: &Freeze{FrozenEpoch, []Fields{e.Fields()}}}}, ErrFrozen
	}
	if c.kind == MemberAdded && c.status == Active {
		if p := s.People[c.device]; p != nil && p.SigningKey != "" && p.SigningKey != c.key {
			return Outcome{}, []Change{{Freeze: &Freeze{FrozenKey, []Fields{e.Fields()}}}}, ErrFrozen
		}
		if c.device == s.Local && c.key != s.Me().SigningKey {
			return Outcome{}, []Change{{Freeze: &Freeze{FrozenKey, []Fields{e.Fields()}}}}, ErrFrozen
		}
	}
	return s.place(e)
}

// forks reports whether some may have followed a control event instead of the one
// that came first here. Only those who had the right to make one can divide a
// group: the owner, and administrators of the Kotlin client who remove someone.
func (s *State) forks(e Event, by *Person, content Fields, next Event) bool {
	if by.Device == s.Owner {
		return true
	}
	// A good claim divides those who heard of it from an owner who came back and
	// did not. After one, what the owner before did comes too late.
	if c, err := parseControl(e.Kind, content); err == nil {
		if ok, _ := s.claimed(by, c, e); ok {
			return true
		}
	}
	if _, ok := s.claim(next); ok {
		return false
	}
	owner := s.Owner // when next was made
	for id := s.Head; id != ""; id = s.heads[id] {
		if entry := s.Entries[id]; entry != nil && entry.Event.Kind == OwnershipTransferred {
			owner = entry.Event.Device
			if old, ok := s.claim(entry.Event); ok {
				owner = old
			}
		}
		if id == next.ID {
			break
		}
	}
	if next.Device == owner || by.Role != Administrator || e.Kind != MemberRemoved {
		return false
	}
	_, err := parseControl(e.Kind, content)
	return err == nil
}

// permitted judges a message, or what is done to one. wait means that something it
// refers to is not here yet.
func (s *State) permitted(e Event, by *Person, f Fields) (ok, wait bool) {
	if !by.participates() {
		// What it said before it left counts, as far as the owner knew of it then.
		// Nothing else tells old events from new.
		if by = by.former(e.Sequence); by == nil {
			return false, false
		}
	}
	text, _ := f["text"].(string)
	links := func(text string) bool { return by.may(PostLinks) || !hasLink(text) }
	posting := func(need Permission) bool {
		return by.may(need) && (!s.Info.AdminsOnly || by.Role == Owner || by.Role == Administrator)
	}
	target := s.Entries[e.Target]
	switch e.Kind {
	case Message, Reply:
		return posting(PostMessages) && strings.TrimSpace(text) != "" && links(text), false
	case Media:
		caption, _ := f["caption"].(string)
		return posting(PostMedia) && links(text) && links(caption), false
	case Poll:
		_, options, good := parsePoll(f)
		return posting(PostMessages) && good && len(options) > 0, false
	case PollVote:
		if target == nil {
			return false, true
		}
		_, options, good := parsePoll(s.Content(e.Target))
		n, whole := whole(f["option_id"])
		if !by.may(PostMessages) || target.Event.Kind != Poll || !good || !whole || n < 0 ||
			n >= int64(len(options)) || s.votedBy(e.Target, by.Device, e.Sequence) {
			return false, false
		}
		return true, false
	case Edit, Delete:
		if target == nil {
			return false, true
		}
		if target.Grave && e.Kind == Edit || !target.Event.Kind.Timeline() || target.Verdict != Accepted {
			return false, false
		}
		own, any := EditOwn, EditAny
		if e.Kind == Delete {
			own, any = DeleteOwn, DeleteAny
		}
		if target.Event.Device == by.Device {
			if !by.may(own) {
				return false, false
			}
		} else if !by.may(any) {
			// Kotlin also wants the present head, so that there it depends on the order
			// of arrival whether the same deletion counts.
			return false, false
		}
		if e.Kind == Edit {
			return target.Event.Kind != Poll && strings.TrimSpace(text) != "" && links(text), false
		}
		return names(f, target.Event, true), false
	case ReactionAdd, ReactionRemove:
		emoji, _ := f["emoji"].(string)
		return by.may(AddReactions) && e.Target != "" && emoji != "" && len(emoji) <= maxEmoji, false
	case Pin, Unpin:
		return by.may(PinMessages) && e.Target != "", false
	case ReadReceipt:
		return e.Target != "", false
	case System:
		if f["control_proposal"] != nil {
			p, good := parseProposal(System, f)
			return good && e.Head == s.Head && s.permits(by, p), false
		}
		return by.may(PostMessages), false
	case RemovalProposed:
		p, good := parseProposal(RemovalProposed, f)
		return good && e.Head == s.Head && s.permits(by, p), false
	}
	return false, false
}

// names reports whether a deletion describes its target. One of an earlier client
// may say nothing about it.
func names(f Fields, target Event, loose bool) bool {
	if f["target_event_id"] == nil {
		return loose
	}
	r := &reader{f: f}
	return r.str("target_event_id") == target.ID && r.str("target_author_device_id") == target.Device &&
		r.integer("target_author_sequence") == target.Sequence && r.optional("target_previous_author_event") == target.Previous &&
		r.integer("target_hlc_physical_ms") == target.Clock.Physical && r.integer("target_hlc_logical") == target.Clock.Logical && !r.failed
}

func parsePoll(f Fields) (question string, options []string, ok bool) {
	question, _ = f["question"].(string)
	items, _ := f["options"].([]any)
	for _, item := range items {
		text, _ := item.(string)
		text = strings.TrimSpace(text)
		if text == "" || units(text) > 200 || slices.Contains(options, text) {
			return "", nil, false
		}
		options = append(options, text)
	}
	question = strings.TrimSpace(question)
	return question, options, question != "" && units(question) <= 500 && len(options) >= 2 && len(options) <= 10
}

// receiveTombstone handles the place of an event that was deleted before it came
// here. Nothing in it is signed. It counts only with a deletion that was signed by
// someone with the right, and with the author's next event, which names the ID of
// the one before it.
func (s *State) receiveTombstone(e Event, via string, now int64) (Outcome, []Change, error) {
	if entry := s.Entries[e.ID]; entry != nil {
		return Outcome{Stored: entry.Buried}, nil, nil
	}
	if s.Frozen != nil {
		return Outcome{}, nil, ErrFrozen
	}
	// Nobody signs the clock of a tombstone, and the clock here follows it.
	if !e.Kind.Timeline() && e.Kind != Edit || e.Clock.Physical > now+MaxSkew || e.Epoch > s.Epoch {
		return Outcome{}, nil, ErrRefused
	}
	author := s.People[e.Device]
	if author == nil || author.Key() == nil {
		return Outcome{}, nil, ErrRefused
	}
	a := s.peek(e.Device)
	if a.slots[e.Sequence] != "" || e.Sequence <= a.base {
		return Outcome{}, nil, ErrRefused
	}
	if next := s.follower(e, author); next == nil || next.Previous != e.ID {
		return Outcome{}, nil, ErrFull
	}
	if id := a.slots[e.Sequence-1]; id != "" && id != e.Previous || !author.In(e.Epoch) {
		return Outcome{}, nil, ErrRefused
	}
	for id, held := range s.Held {
		if held.Kind != Delete || held.Target != e.ID {
			continue
		}
		by := s.People[held.Device]
		if by == nil || held.Verify(by.Key()) != nil {
			continue
		}
		f, err := held.Open(s.Keys[held.Epoch].Secret)
		if err != nil || !names(f, e, false) || !by.In(held.Epoch) || !by.participates() || !s.canonical(held.Head) {
			continue
		}
		if by.Device == e.Device && !by.may(DeleteOwn) || by.Device != e.Device && !by.may(DeleteAny) {
			continue
		}
		return Outcome{Stored: true, New: true}, []Change{
			{Place: &Place{Event: e.Bury().Fields(), Verdict: Accepted, Grave: true}},
			{Place: &Place{Event: held.Fields(), Verdict: Accepted}},
			{Drop: id},
		}, nil
	}
	return Outcome{}, nil, ErrFull
}

// follower returns the author's event after e, if it is here and signed.
func (s *State) follower(e Event, author *Person) *Event {
	if next := s.Entries[s.peek(e.Device).slots[e.Sequence+1]]; next != nil {
		return &next.Event
	}
	for _, held := range s.Held {
		if held.Device == e.Device && held.Sequence == e.Sequence+1 && held.Verify(author.Key()) == nil {
			return &held
		}
	}
	return nil
}

// Ready returns held events to be received again, in the order of their authors.
// Most will be held again at once; the caller repeats it while something changes.
func (s *State) Ready() []HeldEvent {
	out := make([]HeldEvent, 0, len(s.Held))
	for id, e := range s.Held {
		out = append(out, HeldEvent{e, s.heldVia[id]})
	}
	slices.SortFunc(out, func(a, b HeldEvent) int {
		if a.Event.Epoch != b.Event.Epoch {
			return int(min(max(a.Event.Epoch-b.Event.Epoch, -1), 1))
		}
		return a.Event.Compare(b.Event)
	})
	return out
}

// HeldEvent waits for something.
type HeldEvent struct {
	Event Event
	Via   string
}

// Retry receives a held event again. One that is refused now is dropped.
func (s *State) Retry(h HeldEvent, now int64) (Outcome, []Change, error) {
	outcome, changes, err := s.Receive(h.Event, h.Via, now)
	if err != nil && !errors.Is(err, ErrFull) && !errors.Is(err, ErrFrozen) {
		changes = append(changes, Change{Drop: h.Event.ID})
	}
	if outcome.Held {
		return outcome, nil, nil
	}
	return outcome, changes, err
}

// ReceiveKey judges the secret of an epoch that came over a session with a member.
func (s *State) ReceiveKey(k KeyPackage, from string) (held bool, changes []Change, err error) {
	sender := s.People[from]
	if k.GroupID != s.ID || k.Recipient != s.Local || k.Device != from || sender == nil || k.Fingerprint != sender.Fingerprint || k.Verify(sender.Key()) != nil {
		return false, nil, ErrRefused
	}
	secret, _ := unbase64(k.Secret)
	if known, ok := s.Keys[k.Epoch]; ok {
		if string(known.Secret) != string(secret) {
			return false, nil, ErrRefused
		}
		return false, nil, nil
	}
	control := s.Entries[k.Head]
	if control == nil {
		return true, nil, nil // the sender repeats it
	}
	if s.begun[k.Epoch] != k.Head || !s.canonical(k.Head) || control.Verdict != Accepted {
		return false, nil, ErrRefused
	}
	// An administrator of the Kotlin client may begin an epoch by removing someone.
	if from != s.Owner && (control.Event.Device != from || control.Event.Kind != MemberRemoved) {
		return false, nil, ErrRefused
	}
	if me := s.Me(); me == nil || !me.In(k.Epoch) {
		return false, nil, ErrRefused
	}
	return false, []Change{{Key: &KeyChange{k.Epoch, secret, k.Head}}}, nil
}

// ReceivePage judges a page of the roster from the owner.
func (s *State) ReceivePage(p RosterPage, from string, now int64) (held bool, changes []Change, err error) {
	owner, me := s.People[s.Owner], s.Me()
	if p.GroupID != s.ID || p.Recipient != s.Local || from != s.Owner || me == nil || owner == nil || p.Fingerprint != owner.Fingerprint ||
		p.Verify(owner.Key()) != nil || p.Created > now+MaxSkew {
		return false, nil, ErrRefused
	}
	if me.Status != Joining || p.Epoch < s.Epoch {
		return false, nil, nil // not needed
	}
	if p.Head != s.Head || p.Epoch != s.Epoch {
		return true, nil, nil
	}
	pages := map[int64]RosterPage{}
	for n, q := range s.Pages {
		if q.Head == p.Head && q.Epoch == p.Epoch && q.Created == p.Created && q.Pages == p.Pages {
			pages[n] = q
		}
	}
	pages[p.Page] = p
	changes = []Change{{Page: p.Fields()}}
	if int64(len(pages)) != p.Pages {
		return false, changes, nil
	}
	seen, activated, owners := map[string]bool{}, false, 0
	for _, q := range pages {
		for _, m := range q.Members {
			if seen[m.Device] {
				return false, nil, ErrRefused
			}
			seen[m.Device] = true
			if m.Role == Owner {
				owners++
			}
			if m.Device == s.Local {
				activated = m.Status == Active && m.SigningKey == me.SigningKey
			}
			if known := s.People[m.Device]; known != nil && known.SigningKey != "" && m.Status != Invited && known.SigningKey != m.SigningKey {
				return false, []Change{{Freeze: &Freeze{Reason: FrozenKey}}}, ErrFrozen
			}
		}
	}
	if !activated || owners != 1 {
		return false, nil, ErrRefused
	}
	return false, append(changes, Change{Roster: &Roster{p.Head, p.Epoch}}), nil
}
