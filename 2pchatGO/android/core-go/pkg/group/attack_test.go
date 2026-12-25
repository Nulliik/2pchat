package group

import (
	"encoding/json"
	"slices"
	"testing"
)

// grave is a tombstone, with what makes others believe it: the author's next event
// and a deletion, all made by a member.
func (p *peer) grave(kind Kind, id string, epoch int64, head string, clock Clock) (events []Event) {
	p.t.Helper()
	n, previous := p.s.NextOwn, p.s.LastOwn
	at := func(n int64, previous string) func(*Event) {
		return func(e *Event) { e.Sequence, e.Previous = n, previous }
	}
	first := p.forge(Message, Fields{"text": "1"}, "", at(n, previous))
	g := Event{GroupID: p.s.ID, ID: id, Epoch: epoch, Kind: kind, Device: p.device(), Sequence: n + 1, Previous: first.ID, Head: head, Clock: clock, Tombstone: true}
	next := p.forge(Message, Fields{"text": "2"}, "", at(n+2, id))
	del := p.forge(Delete, Fields{"target_event_id": id, "target_author_device_id": p.device(), "target_author_sequence": n + 1,
		"target_previous_author_event": first.ID, "target_hlc_physical_ms": clock.Physical, "target_hlc_logical": clock.Logical}, id, at(n+3, next.ID))
	return []Event{first, next, del, g}
}

// A member makes a grave for its own control event and then shows the event.
func TestUnearthedEventsAreJudged(t *testing.T) {
	for _, what := range []string{"owner", "remove", "role", "message"} {
		all := newGroup(t, 3)
		a, victim := all[1], all[2]
		owner := all[0].device()
		far := func(e *Event) { e.Sequence, e.Previous = a.s.NextOwn+100, sum("x") }
		var x Event
		switch what {
		case "owner":
			me, old := a.s.Me(), a.s.People[a.s.Owner]
			tr, err := Transition{GroupID: a.s.ID, PreviousAnchor: a.s.anchor(), Sequence: 1, PreviousHead: a.s.Head,
				OldFingerprint: me.Fingerprint, OldDevice: me.Device, NewFingerprint: old.Fingerprint, NewDevice: old.Device, NewKey: old.SigningKey,
				Created: a.now, Nonce: randomHex()}.Sign(a.Signer)
			if err != nil {
				t.Fatal(err)
			}
			x = a.forge(OwnershipTransferred, Fields{"member_device_id": a.device(), "owner_transition": tr.Fields()}, tr.ID(), far)
		case "remove":
			x = a.forge(MemberRemoved, Fields{"member_device_id": owner, "status": "BANNED", "next_epoch": a.s.Epoch + 1}, "", far)
		case "role":
			x = a.forge(RoleChanged, Fields{"member_device_id": a.device(), "role": "ADMINISTRATOR", "permissions": int64(DefaultPermissions(Administrator))}, "", far)
		case "message":
			x = a.forge(Message, Fields{"text": "see me"}, "", far)
		}
		head := victim.s.Head
		for _, e := range append(a.grave(Message, x.ID, x.Epoch, x.Head, x.Clock), x) {
			_, _ = victim.take(e, a)
		}
		s := victim.s
		if s.Owner != owner || s.People[owner].Status != Active || s.Head != head || s.People[a.device()].Role != Member || s.Frozen != nil {
			t.Fatal(what, "counted")
		}
		if e := s.Entries[x.ID]; e == nil || e.Grave || e.Event.Sequence != x.Sequence {
			t.Fatal(what, "is not in its place")
		}
		if what == "message" != slices.Contains(victim.texts(), "see me") {
			t.Fatal(what, victim.texts())
		}
		for i, id := range s.Order {
			if slices.Index(s.Order, id) != i || !s.Entries[id].Event.Kind.Timeline() {
				t.Fatal(what, "order")
			}
		}
		if s.Cursors()[a.device()] != a.s.NextOwn { // the first of grave is there
			t.Fatal(what, "cursor", s.Cursors()[a.device()])
		}
		victim.reopen()
	}
}

// A moderator says that a control event of the owner was a message it deleted.
func TestGraveCannotHideAControlEvent(t *testing.T) {
	all := newGroup(t, 4)
	owner, mod, victim, other := all[0], all[1], all[2], all[3]
	owner.tell(owner.do(owner.s.SetRole(owner.Signer, mod.device(), Moderator, "", owner.now)), mod, victim, other)
	info := owner.s.Info
	info.Title = "New"
	update := owner.do(owner.s.Update(owner.Signer, info, false, false, "", owner.now))
	after := owner.say("after")
	lie := update.Bury()
	lie.Kind = Message
	del := mod.forge(Delete, Fields{"target_event_id": update.ID, "target_author_device_id": update.Device, "target_author_sequence": update.Sequence,
		"target_previous_author_event": update.Previous, "target_hlc_physical_ms": update.Clock.Physical, "target_hlc_logical": update.Clock.Logical}, update.ID, nil)
	for _, e := range []Event{after, del, lie, update} {
		_, _ = victim.take(e, mod)
	}
	if victim.s.Info.Title != "New" || victim.s.Head != owner.s.Head || !slices.Equal(victim.texts(), []string{"after"}) {
		t.Fatal(victim.s.Info.Title, victim.texts(), len(victim.s.Held))
	}
	victim.reopen()
}

// Nobody signs the clock of a tombstone.
func TestTombstoneCannotSetTheClock(t *testing.T) {
	all := newGroup(t, 3)
	a, victim := all[1], all[2]
	for _, e := range a.grave(Message, sum("nothing"), a.s.Epoch, a.s.Head, Clock{1 << 50, 0}) {
		_, _ = victim.take(e, a)
	}
	if victim.s.Clock.Physical > victim.now+MaxSkew {
		t.Fatal(victim.s.Clock)
	}
	victim.say("hello")
	all = newGroup(t, 3)
	a, victim = all[1], all[2]
	for _, e := range a.grave(Message, sum("other"), a.s.Epoch+1, a.s.Head, a.s.Clock) {
		if out, _ := victim.take(e, a); e.Tombstone && out.Stored {
			t.Fatal("of an epoch to come")
		}
	}
}

// Who has no right to make a control event cannot stop the group with one.
func TestMembersCannotFork(t *testing.T) {
	update := Fields{"title": "x", "description": ""}
	all := newGroup(t, 4)
	owner, b, m, victim := all[0], all[1], all[2], all[3]
	before := owner.s.Head
	owner.tell(owner.do(owner.s.Transfer(owner.Signer, b.device(), owner.now)), b, m, victim)
	for _, p := range []*peer{m, owner} { // a member, and the owner of before
		x := p.forge(GroupUpdated, update, "", func(e *Event) { e.Head = before })
		if out, err := victim.take(x, p); err != nil || !out.Stored || victim.s.Frozen != nil || victim.s.Info.Title == "x" {
			t.Fatal(out, err, victim.s.Frozen)
		}
	}
	r := m.forge(MemberRemoved, Fields{"member_device_id": b.device(), "status": "LEFT", "next_epoch": m.s.Epoch + 1}, "",
		func(e *Event) { e.Head, e.Sequence, e.Previous = before, e.Sequence+1, sum("x") })
	if _, _ = victim.take(r, m); victim.s.Frozen != nil {
		t.Fatal("frozen")
	}
	// The owner of before is an administrator now.
	r = owner.forge(MemberRemoved, Fields{"member_device_id": m.device(), "status": "LEFT", "next_epoch": owner.s.Epoch + 1}, "",
		func(e *Event) { e.Head, e.Sequence, e.Previous = before, e.Sequence+2, sum("x") })
	if _, _ = victim.take(r, owner); victim.s.Frozen != nil || victim.s.Entries[r.ID] == nil {
		t.Fatal("frozen by the owner of before")
	}

	// After an administrator of Kotlin removed someone.
	all = newGroup(t, 5)
	owner, b, m, victim = all[0], all[1], all[2], all[3]
	owner.tell(owner.do(owner.s.SetRole(owner.Signer, b.device(), Administrator, "", owner.now)), b, m, victim)
	head := m.s.Head
	remove := b.forge(MemberRemoved, Fields{"member_device_id": all[4].device(), "status": "LEFT", "next_epoch": b.s.Epoch + 1}, "", nil)
	if out, err := victim.take(remove, b); err != nil || !out.New || victim.s.Head != remove.ID {
		t.Fatal(out, err)
	}
	for i, kind := range []Kind{GroupUpdated, MemberRemoved} {
		f := Fields{"title": "x", "description": "", "member_device_id": b.device(), "status": "LEFT", "next_epoch": m.s.Epoch + 1}
		x := m.forge(kind, f, "", func(e *Event) {
			e.Head = head
			if i > 0 {
				e.Sequence, e.Previous = e.Sequence+int64(i)*5, sum("x")
			}
		})
		if _, _ = victim.take(x, m); victim.s.Frozen != nil {
			t.Fatal(kind, "froze")
		}
	}
	// Another epoch than that of the event it competes with.
	x := b.forge(MemberRemoved, Fields{"member_device_id": m.device(), "status": "LEFT", "next_epoch": b.s.Epoch}, "",
		func(e *Event) { e.Head, e.Epoch, e.Sequence, e.Previous = head, b.s.Epoch-1, e.Sequence+3, sum("x") })
	if _, _ = victim.take(x, b); victim.s.Frozen != nil {
		t.Fatal("froze by another epoch")
	}
	// Two administrators may divide it.
	x = owner.forge(GroupUpdated, update, "", func(e *Event) { e.Head = head })
	if _, _ = victim.take(x, owner); victim.s.Frozen == nil {
		t.Fatal("a fork of the owner is not seen")
	}
}

// What was said before someone left is there for those who were away.
func TestWordsOfWhoLeftRemain(t *testing.T) {
	all := newGroup(t, 4)
	owner, b, c, d := all[0], all[1], all[2], all[3]
	first, second := b.say("one"), b.say("two")
	for _, e := range []Event{first, second} {
		_, _ = owner.take(e, b)
		_, _ = d.take(e, b)
	}
	head, epoch, secret := b.s.Head, b.s.Epoch, b.s.Keys[b.s.Epoch].Secret
	removed := owner.do(owner.s.Remove(owner.Signer, b.device(), true, "", owner.now))
	owner.tell(removed, c, d)
	for _, e := range []Event{first, second} {
		if out, err := c.take(e, owner); err != nil || !out.Stored {
			t.Fatal(out, err)
		}
	}
	// It still has the secret, and dates events back.
	previous, n := second.ID, second.Sequence+1
	for _, kind := range []Kind{Message, System} {
		raw, _ := json.Marshal(Fields{"text": "back then", "onion": "x"})
		e, err := Event{GroupID: c.s.ID, Epoch: epoch, Kind: kind, Fingerprint: b.fingerprint, Sequence: n, Previous: previous, Head: head, Clock: Clock{c.now, 0}}.Seal(b.Signer, secret, raw)
		if err != nil {
			t.Fatal(err)
		}
		previous, n = e.ID, n+1
		for _, p := range []*peer{c, d} {
			if out, _ := p.take(e, b); out.Stored && p.s.Entries[e.ID].Verdict != Skipped {
				t.Fatal("counts")
			}
		}
	}
	for _, p := range []*peer{c, d} {
		if !slices.Equal(p.texts(), []string{"one", "two"}) {
			t.Fatal(p.name, p.texts())
		}
		if w := p.s.People[b.device()]; w.participates() || w.Permissions != 0 || w.Role != bannedRole {
			t.Fatalf("%+v", w)
		}
		p.reopen()
	}
	// Nor has it any right left by which it could ask for something.
	if len(owner.s.Proposals()) != 0 {
		t.Fatal("proposals")
	}
}

// Clearing the history keeps what the group needs to go on.
func TestForgetKeepsTheGroupGoing(t *testing.T) {
	all := newGroup(t, 3)
	owner, b, c := all[0], all[1], all[2]
	b.now++
	e := b.do(b.s.Emit(b.Signer, System, Fields{"onion": "x.onion:1"}, "", b.now))
	for _, p := range []*peer{owner, c} {
		_, _ = p.take(e, b)
	}
	owner.admit(newPeer(t, 9), b, c)
	// The chain went on, and the secret is still on its way.
	update := owner.do(owner.s.Invite(owner.Signer, newPeer(t, 10).fingerprint, "X", "", owner.now))
	if _, err := c.take(update, owner); err != nil {
		t.Fatal(err)
	}
	c.commit(Change{Forget: &ForgetText{}})
	again, err := Open([]Change{{Restore: c.s.snapshot()}})
	if err != nil {
		t.Fatal(err)
	}
	for changes := range c.s.contents() {
		for _, change := range changes {
			raw, _ := json.Marshal(change)
			var read Change
			if json.Unmarshal(raw, &read) != nil || again.Apply(read) != nil {
				t.Fatal("restore")
			}
		}
	}
	for _, s := range []*State{c.s, again} {
		c.s = s
		if s.Onion(b.device()) != "x.onion:1" {
			t.Error("the address is lost")
		}
		k, err := owner.s.MakeKey(owner.Signer, c.device(), owner.s.Epoch, owner.now)
		if err != nil {
			t.Fatal(err)
		}
		if _, changes, err := s.ReceiveKey(k, owner.device()); err != nil || len(changes) != 1 {
			t.Error("the secret is not taken: ", err)
		}
		forged := k
		forged.Epoch++
		forged, _ = forged.Sign(owner.Signer)
		if _, changes, err := s.ReceiveKey(forged, owner.device()); err == nil && len(changes) > 0 {
			t.Error("of an epoch that did not begin")
		}
	}
}
