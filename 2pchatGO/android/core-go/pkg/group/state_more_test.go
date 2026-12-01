package group

import (
	"errors"
	"fmt"
	"slices"
	"testing"
)

func TestChainOfAnAuthor(t *testing.T) {
	all := newGroup(t, 2)
	owner, b := all[0], all[1]
	one := b.say("one")
	if _, err := owner.take(one, b); err != nil {
		t.Fatal(err)
	}
	// The next names another event before it.
	bad := b.forge(Message, Fields{"text": "x"}, "", func(e *Event) { e.Previous = sum("other") })
	if _, err := owner.take(bad, b); !errors.Is(err, ErrEquivocation) || !owner.s.People[b.device()].Suspect {
		t.Fatal(err)
	}
	// One that comes before its known successor must be what that names.
	all = newGroup(t, 2)
	owner, b = all[0], all[1]
	first := b.say("first")
	second := b.say("second")
	if _, err := owner.take(second, b); err != nil {
		t.Fatal(err)
	}
	other := b.forge(Message, Fields{"text": "other"}, "", func(e *Event) { e.Sequence, e.Previous = 1, "" })
	if _, err := owner.take(other, b); !errors.Is(err, ErrEquivocation) {
		t.Fatal(err)
	}
	if out, err := owner.take(first, b); err != nil || !out.New {
		t.Fatal(out, err)
	}
	// Two for one place while both are only held.
	far := sum("far")
	h1 := b.forge(Message, Fields{"text": "1"}, "", func(e *Event) { e.Head = far })
	h2 := b.forge(Message, Fields{"text": "2"}, "", func(e *Event) { e.Head = far })
	if out, _ := owner.take(h1, b); !out.Held {
		t.Fatal(out)
	}
	if _, err := owner.take(h2, b); !errors.Is(err, ErrEquivocation) {
		t.Fatal(err)
	}
}

// The owner names another key for someone known.
func TestAnotherKeyFreezes(t *testing.T) {
	all := newGroup(t, 3)
	owner, b, c := all[0], all[1], all[2]
	eve := newPeer(t, 60)
	owner.tell(owner.do(owner.s.Remove(owner.Signer, c.device(), false, "", owner.now)), b, c)
	owner.tell(owner.do(owner.s.Invite(owner.Signer, c.fingerprint, "C", "", owner.now)), b)
	admit := owner.forge(MemberAdded, Fields{"member_device_id": c.device(), "fingerprint": c.fingerprint, "peer_name": "C", "signing_key": eve.Public(),
		"role": "MEMBER", "permissions": int64(DefaultPermissions(Member)), "status": "ACTIVE", "next_epoch": owner.s.Epoch + 1, "joined_epoch": owner.s.Epoch + 1}, c.device(), nil)
	if _, err := b.take(admit, owner); !errors.Is(err, ErrFrozen) || b.s.Frozen.Reason != FrozenKey || b.s.People[c.device()].SigningKey != c.Public() {
		t.Fatal(err)
	}
	// In a roster as well.
	d := newPeer(t, 61)
	all = newGroup(t, 2)
	owner, b = all[0], all[1]
	owner.admit(d, b)
	pages, err := owner.s.MakeRoster(owner.Signer, b.device(), owner.now)
	if err != nil {
		t.Fatal(err)
	}
	page := pages[0]
	for i := range page.Members {
		if page.Members[i].Device == d.device() {
			page.Members[i].SigningKey = eve.Public()
		}
	}
	page, err = page.Sign(owner.Signer)
	if err != nil {
		t.Fatal(err)
	}
	b.s.Me().Status = Joining
	if _, _, err := b.s.ReceivePage(page, owner.device(), b.now); !errors.Is(err, ErrFrozen) {
		t.Fatal(err)
	}
}

func TestNothingOfTheRemovedCounts(t *testing.T) {
	all := newGroup(t, 3)
	owner, b, c := all[0], all[1], all[2]
	e := owner.say("x")
	_, _ = b.take(e, owner)
	_, _ = c.take(e, owner)
	b.now++
	seen := b.do(b.s.Emit(b.Signer, ReadReceipt, Fields{"event_id": e.ID}, e.ID, b.now))
	owner.tell(owner.do(owner.s.Remove(owner.Signer, b.device(), false, "", owner.now)), b, c)
	if out, err := c.take(seen, owner); err != nil || c.s.Entries[seen.ID].Verdict != Skipped {
		t.Fatal(out, err)
	}
	// After its time nothing is even kept.
	late := b.forge(Message, Fields{"text": "x"}, "", func(e *Event) { e.Epoch = b.s.Epoch - 1 })
	_ = late
	b.s.Keys[b.s.Epoch] = EpochKey{Secret: owner.s.Keys[owner.s.Epoch].Secret}
	after := b.forge(Message, Fields{"text": "x"}, "", nil)
	if out, err := c.take(after, owner); err == nil || out.Stored {
		t.Fatal(out, err)
	}
}

func TestDeletionMustNameItsTarget(t *testing.T) {
	all := newGroup(t, 2)
	owner, b := all[0], all[1]
	e := b.say("x")
	other := b.say("y")
	_, _ = owner.take(e, b)
	_, _ = owner.take(other, b)
	for _, change := range []Fields{{"target_author_sequence": 9}, {"target_author_device_id": owner.device()}, {"target_hlc_logical": 77}, {"target_event_id": other.ID}} {
		f := Fields{"target_event_id": e.ID, "target_author_device_id": e.Device, "target_author_sequence": e.Sequence,
			"target_previous_author_event": "", "target_hlc_physical_ms": e.Clock.Physical, "target_hlc_logical": e.Clock.Logical}
		for k, v := range change {
			f[k] = v
		}
		del := b.forge(Delete, f, e.ID, nil)
		out, changes, err := owner.s.Receive(del, b.device(), owner.now)
		if err != nil || !out.Stored || changes[0].Place.Verdict != Skipped {
			t.Error(change, out, err)
		}
	}
	// One of an earlier client names nothing.
	del := b.forge(Delete, Fields{}, e.ID, nil)
	if _, changes, err := owner.s.Receive(del, b.device(), owner.now); err != nil || changes[0].Place.Verdict != Accepted {
		t.Error(err)
	}
}

// A tombstone needs the signed event after it and a deletion that names it.
func TestTombstonesAreProven(t *testing.T) {
	all := newGroup(t, 3)
	b, c := all[1], all[2]
	e := b.say("x")
	b.now++
	del := b.do(b.s.Erase(b.Signer, e.ID, b.now))
	next := b.say("y")
	if out, err := c.take(del, b); err != nil || !out.Held {
		t.Fatal(out, err)
	}
	_, _ = c.take(next, b)
	for what, change := range map[string]func(*Event){
		"id":       func(g *Event) { g.ID = sum("other") },
		"sequence": func(g *Event) { g.Sequence = 2; g.Previous = e.ID },
		"author":   func(g *Event) { g.Device = all[0].device() },
		"clock":    func(g *Event) { g.Clock.Logical++ },
		"control":  func(g *Event) { g.Kind = MemberRemoved },
		"stranger": func(g *Event) { g.Device = DeviceID(newKeys(t, 70).fingerprint) },
	} {
		g := e.Bury()
		change(&g)
		if out, err := c.take(g, all[0]); err == nil && out.New {
			t.Error(what)
		}
	}
	if out, err := c.take(e.Bury(), all[0]); err != nil || !out.New || !c.s.Entries[e.ID].Buried {
		t.Fatal(out, err)
	}
	c.reopen()
	if out, err := c.take(e, b); err != nil || !out.Stored || c.s.Content(e.ID) != nil {
		t.Fatal(out, err)
	}
}

func TestRosterOfManyPages(t *testing.T) {
	owner, guest := newPeer(t, 1), newPeer(t, 2)
	owner.commit(NewGroup("g", owner.fingerprint, "Owner", Info{Title: "G"}, owner.Signer))
	// Someone else's client keeps large groups.
	for i := range 1000 {
		fp := fmt.Sprintf("%043d=", i)
		if _, ok := unbase64(fp); !ok {
			continue
		}
		d := DeviceID(fp)
		owner.s.People[d] = &Person{Device: d, Fingerprint: fp, Name: "x", SigningKey: owner.Public(), Role: Member, Status: Active,
			Permissions: DefaultPermissions(Member), Intervals: []Interval{{Joined: 1}}}
	}
	if len(owner.s.People) < 270 {
		t.Skip("fingerprints")
	}
	guestRow := &Person{Device: guest.device(), Fingerprint: guest.fingerprint, Name: "g", SigningKey: guest.Public(), Role: Member, Status: Active,
		Permissions: DefaultPermissions(Member), Intervals: []Interval{{Joined: 1}}}
	owner.s.People[guest.device()] = guestRow
	owner.s.Head = sum("head")
	in := Create{ID: "g", Local: guest.device(), Owner: owner.device(), Epoch: 1, Head: owner.s.Head, Secret: owner.s.Keys[1].Secret, People: []Person{
		{Device: owner.device(), Fingerprint: owner.fingerprint, SigningKey: owner.Public(), Role: Owner, Status: Active, Intervals: []Interval{{Joined: 1}}},
		{Device: guest.device(), Fingerprint: guest.fingerprint, SigningKey: guest.Public(), Role: Member, Status: Joining},
	}}
	guest.commit(Change{Create: &in})
	pages, err := owner.s.MakeRoster(owner.Signer, guest.device(), owner.now)
	if err != nil || len(pages) != 2 {
		t.Fatal(len(pages), err)
	}
	give := func(p RosterPage) {
		_, changes, err := guest.s.ReceivePage(p, owner.device(), guest.now)
		if err != nil {
			t.Fatal(err)
		}
		guest.commit(changes...)
	}
	give(pages[1])
	if guest.s.Me().Status != Joining {
		t.Fatal("too early")
	}
	// A page of another time does not complete it.
	later, err := owner.s.MakeRoster(owner.Signer, guest.device(), owner.now+5)
	if err != nil {
		t.Fatal(err)
	}
	give(later[0])
	if guest.s.Me().Status != Joining {
		t.Fatal("mixed")
	}
	guest.reopen()
	give(later[1])
	if guest.s.Me().Status != Active || len(guest.s.People) != len(owner.s.People) {
		t.Fatal(guest.s.Me().Status, len(guest.s.People))
	}
}

// What one member carries in the name of another.
func TestCarriersAreChecked(t *testing.T) {
	all := newGroup(t, 4)
	owner, b, c, d := all[0], all[1], all[2], all[3]
	k, err := owner.s.MakeKey(owner.Signer, c.device(), owner.s.Epoch, owner.now)
	if err != nil {
		t.Fatal(err)
	}
	delete(c.s.Keys, c.s.Epoch)
	if _, changes, err := c.s.ReceiveKey(k, b.device()); err == nil || changes != nil { // another carries it
		t.Error("key")
	}
	if _, changes, err := c.s.ReceiveKey(k, owner.device()); err != nil || len(changes) != 1 {
		t.Error("key", err)
	}
	q, err := KeyRequest{ID: "r", GroupID: owner.s.ID, Device: c.device(), Epochs: []int64{owner.s.Epoch}, Created: owner.now}.Sign(c.Signer)
	if err != nil {
		t.Fatal(err)
	}
	// D has the same epochs, so only the carrier tells them apart.
	if got := owner.s.AllowedEpochs(q, d.device(), owner.now); got != nil {
		t.Error(got)
	}
	if got := owner.s.AllowedEpochs(q, c.device(), owner.now); len(got) != 1 {
		t.Error(got)
	}
	// The invite of one answered by another who is invited as well.
	e, f := newPeer(t, 80), newPeer(t, 81)
	owner.tell(owner.do(owner.s.Invite(owner.Signer, e.fingerprint, "E", "", owner.now)), b, c, d)
	owner.tell(owner.do(owner.s.Invite(owner.Signer, f.fingerprint, "F", "", owner.now)), b, c, d)
	in := owner.invite(e)
	in.Recipient = InviteMember{Fingerprint: f.fingerprint, Device: f.device()}
	answer, _ := Answer(in, f.Signer, "F", true, f.now)
	if _, err := owner.s.Admit(owner.Signer, answer, owner.now); !errors.Is(err, ErrRefused) {
		t.Error(err)
	}
}

// While joining, control events that are not about this device wait.
func TestJoiningWaitsForItsOwnAdmission(t *testing.T) {
	all := newGroup(t, 2)
	owner, b := all[0], all[1]
	d := newPeer(t, 30)
	owner.tell(owner.do(owner.s.Invite(owner.Signer, d.fingerprint, "D", "", owner.now)), b)
	in := owner.invite(d)
	_, join, err := Join(nil, in, d.Signer, "D", d.now)
	if err != nil {
		t.Fatal(err)
	}
	d.commit(join)
	update := owner.forge(GroupUpdated, Fields{"title": "Other", "description": ""}, "", nil)
	if out, err := d.take(update, owner); err != nil || !out.Held || d.s.Info.Title == "Other" || d.s.Head != in.Head {
		t.Fatal(out, err)
	}
	// Being removed instead is heard.
	removed := owner.forge(MemberRemoved, Fields{"member_device_id": d.device(), "status": "LEFT", "next_epoch": owner.s.Epoch + 1}, d.device(),
		func(e *Event) { e.Sequence, e.Previous = e.Sequence+1, update.ID })
	if out, err := d.take(removed, owner); err != nil || !out.New || d.s.Me().Status != Left {
		t.Fatal(out, err)
	}
}

func TestTransfers(t *testing.T) {
	all := newGroup(t, 3)
	owner, b, c := all[0], all[1], all[2]
	make1 := func(change func(*Transition), target string) Event {
		tr := Transition{GroupID: owner.s.ID, PreviousAnchor: owner.s.anchor(), Sequence: 1, PreviousHead: owner.s.Head, OldFingerprint: owner.fingerprint,
			OldDevice: owner.device(), NewFingerprint: b.fingerprint, NewDevice: b.device(), NewKey: b.Public(), Created: owner.now, Nonce: "n"}
		if change != nil {
			change(&tr)
		}
		tr, err := tr.Sign(owner.Signer)
		if err != nil {
			t.Fatal(err)
		}
		if target == "" {
			target = tr.ID()
		}
		return owner.forge(OwnershipTransferred, Fields{"member_device_id": b.device(), "owner_transition": tr.Fields()}, target, nil)
	}
	verdict := func(e Event) Verdict {
		_, changes, err := c.s.Receive(e, owner.device(), c.now)
		if err != nil || len(changes) != 1 || changes[0].Place == nil {
			t.Fatal(err)
		}
		return changes[0].Place.Verdict
	}
	if verdict(make1(nil, "")) != Accepted {
		t.Fatal("good")
	}
	for what, change := range map[string]func(*Transition){
		"group":    func(x *Transition) { x.GroupID = "other" },
		"sequence": func(x *Transition) { x.Sequence = 2 },
		"anchor":   func(x *Transition) { x.PreviousAnchor = sum("x") },
		"head":     func(x *Transition) { x.PreviousHead = sum("x") },
		"to other": func(x *Transition) { x.NewFingerprint, x.NewDevice = c.fingerprint, c.device() },
		"key":      func(x *Transition) { x.NewKey = c.Public() },
	} {
		if verdict(make1(change, "")) != Skipped {
			t.Error(what)
		}
	}
	if verdict(make1(nil, sum("other"))) != Skipped {
		t.Error("another certificate")
	}
	// A certificate nobody signed.
	tr := Transition{GroupID: owner.s.ID, PreviousAnchor: owner.s.anchor(), Sequence: 1, PreviousHead: owner.s.Head, OldFingerprint: owner.fingerprint,
		OldDevice: owner.device(), NewFingerprint: b.fingerprint, NewDevice: b.device(), NewKey: b.Public(), Created: owner.now, Nonce: "n"}
	tr, _ = tr.Sign(owner.Signer)
	tr.Nonce = "m"
	if verdict(owner.forge(OwnershipTransferred, Fields{"member_device_id": b.device(), "owner_transition": tr.Fields()}, tr.ID(), nil)) != Skipped {
		t.Error("unsigned")
	}
	// Not while someone is invited.
	owner.tell(owner.do(owner.s.Invite(owner.Signer, newPeer(t, 90).fingerprint, "X", "", owner.now)), b, c)
	if _, _, err := owner.s.Transfer(owner.Signer, b.device(), owner.now); !errors.Is(err, ErrDenied) {
		t.Error(err)
	}
}

// Someone who was away while the owner changed comes back by the certificates.
func TestReturnToAnotherOwner(t *testing.T) {
	all := newGroup(t, 4)
	owner, b, c, d := all[0], all[1], all[2], all[3]
	owner.tell(owner.do(owner.s.Remove(owner.Signer, d.device(), false, "", owner.now)), b, c, d)
	owner.tell(owner.do(owner.s.Transfer(owner.Signer, b.device(), owner.now)), b, c)
	b.tell(b.do(b.s.Transfer(b.Signer, c.device(), b.now)), owner, c)
	c.tell(c.do(c.s.Invite(c.Signer, d.fingerprint, "D", "", c.now)), owner, b)
	in := c.invite(d)
	if len(in.Transitions) != 2 {
		t.Fatal(len(in.Transitions))
	}
	if err := CheckInvite(d.s, in, d.fingerprint, d.now); err != nil {
		t.Fatal(err)
	}
	again := func(change func(*Invite)) error {
		x := in
		x.Transitions = slices.Clone(in.Transitions)
		change(&x)
		x, err := x.Sign(c.Signer)
		if err != nil {
			return err
		}
		return CheckInvite(d.s, x, d.fingerprint, d.now)
	}
	for what, change := range map[string]func(*Invite){
		"none":      func(x *Invite) { x.Transitions = nil },
		"the last":  func(x *Invite) { x.Transitions = x.Transitions[:1] },
		"the first": func(x *Invite) { x.Transitions = x.Transitions[1:] },
		"swapped":   func(x *Invite) { slices.Reverse(x.Transitions) },
		"old epoch": func(x *Invite) { x.Epoch = 1 },
	} {
		if again(change) == nil {
			t.Error(what)
		}
	}
	// Lineage that ends at someone else, or was signed by another.
	fake := in.Transitions[1]
	fake.NewFingerprint, fake.NewDevice, fake.NewKey = owner.fingerprint, owner.device(), owner.Public()
	fake, _ = fake.Sign(b.Signer)
	if again(func(x *Invite) { x.Transitions[1] = fake }) == nil {
		t.Error("another end")
	}
	forged := in.Transitions[1]
	forged.Nonce = "other"
	if again(func(x *Invite) { x.Transitions[1] = forged }) == nil {
		t.Error("unsigned")
	}
	c.let(d, owner, b)
	if d.s.Owner != c.device() || d.s.Me().Status != Active {
		t.Fatal("return")
	}
	d.reopen()
}

// Proposals that ask for more than the member may, or that are too late.
func TestProposalsAreJudgedAgain(t *testing.T) {
	all := newGroup(t, 3)
	owner, b, c := all[0], all[1], all[2]
	owner.tell(owner.do(owner.s.SetRole(owner.Signer, b.device(), Administrator, "", owner.now)), b, c)
	b.now++
	ask := b.do(b.s.Propose(b.Signer, Proposal{Action: "set_role", Device: c.device(), Role: Moderator}, b.now))
	if _, err := owner.take(ask, b); err != nil || len(owner.s.Proposals()) != 1 {
		t.Fatal(err)
	}
	// The right is lost before the owner looks at it.
	owner.do(owner.s.SetRole(owner.Signer, b.device(), Member, "", owner.now))
	if len(owner.s.Proposals()) != 0 {
		t.Fatal("too late")
	}
	for _, p := range []Proposal{{Action: "set_role", Device: c.device(), Role: Administrator}, {Action: "restrict", Device: owner.device(), Permissions: 1},
		{Action: "update_info", Info: Info{Title: "x"}}, {Action: "remove", Device: c.device(), Status: Banned}, {Action: "nothing"}} {
		c.now++
		if _, _, err := c.s.Propose(c.Signer, p, c.now); err == nil {
			t.Error(p)
		}
	}
	c.now++
	leave := c.do(c.s.Propose(c.Signer, Proposal{Action: "leave"}, c.now))
	_, _ = owner.take(leave, c)
	if len(c.s.Proposals()) != 0 {
		t.Error("only the owner answers")
	}
}
