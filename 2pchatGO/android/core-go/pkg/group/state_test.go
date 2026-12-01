package group

import (
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"math/rand/v2"
	"reflect"
	"slices"
	"strings"
	"testing"
)

// peer is one device. It keeps the log of its changes, as a store does.
type peer struct {
	testKeys
	t    testing.TB
	name string
	s    *State
	log  []Change
	now  int64
}

func newPeer(t testing.TB, n byte) *peer {
	k := newKeys(t, n)
	return &peer{testKeys: k, t: t, name: fmt.Sprintf("P%d", n), now: 1_000_000}
}

func (p *peer) device() string { return DeviceID(p.fingerprint) }

func (p *peer) commit(changes ...Change) {
	p.t.Helper()
	for _, c := range changes {
		// Over the disk and back.
		raw, err := json.Marshal(c)
		if err != nil {
			p.t.Fatal(err)
		}
		var again Change
		if err := json.Unmarshal(raw, &again); err != nil {
			p.t.Fatal(err)
		}
		if p.s == nil {
			p.s = newState()
		}
		if err := p.s.Apply(again); err != nil {
			p.t.Fatalf("%s: %v", p.name, err)
		}
		p.log = append(p.log, again)
	}
}

func (p *peer) settle() {
	for changed := true; changed; {
		changed = false
		for _, h := range p.s.Ready() {
			if _, ok := p.s.Held[h.Event.ID]; !ok {
				continue
			}
			if _, changes, _ := p.s.Retry(h, p.now); len(changes) > 0 {
				p.commit(changes...)
				changed = true
			}
		}
	}
}

// take receives an event from another peer.
func (p *peer) take(e Event, from *peer) (Outcome, error) {
	p.t.Helper()
	out, changes, err := p.s.Receive(e, from.device(), p.now)
	p.commit(changes...)
	p.settle()
	return out, err
}

// do runs an action of this device.
func (p *peer) do(e Event, changes []Change, err error) Event {
	p.t.Helper()
	if err != nil {
		p.t.Fatalf("%s: %v", p.name, err)
	}
	p.commit(changes...)
	return e
}

func (p *peer) say(text string) Event {
	p.t.Helper()
	p.now++
	return p.do(p.s.Text(p.Signer, text, "", p.now))
}

// keys gives everyone the secrets they may have.
func (p *peer) giveKeys(others ...*peer) {
	p.t.Helper()
	for _, o := range others {
		for _, epoch := range slices.Sorted(maps.Keys(p.s.Keys)) {
			k, err := p.s.MakeKey(p.Signer, o.device(), epoch, p.now)
			if err != nil {
				continue
			}
			if _, changes, err := o.s.ReceiveKey(k, p.device()); err == nil {
				o.commit(changes...)
			}
		}
		o.settle()
	}
}

// admit invites o and lets it in. others are members already.
func (p *peer) admit(o *peer, others ...*peer) {
	p.t.Helper()
	e := p.do(p.s.Invite(p.Signer, o.fingerprint, o.name, "", p.now))
	p.tell(e, others...)
	p.let(o, others...)
}

func (p *peer) tell(e Event, others ...*peer) {
	p.t.Helper()
	for _, q := range others {
		if _, err := q.take(e, p); err != nil {
			p.t.Fatalf("%s: %v", q.name, err)
		}
	}
	p.giveKeys(others...)
}

func (p *peer) invite(o *peer) Invite {
	p.t.Helper()
	in, changes, err := p.s.MakeInvite(p.Signer, o.device(), p.now)
	if err != nil {
		p.t.Fatal(err)
	}
	p.commit(changes...)
	return in
}

func (p *peer) let(o *peer, others ...*peer) {
	p.t.Helper()
	in := p.invite(o)
	answer, join, err := Join(o.s, in, o.Signer, o.name, o.now)
	if err != nil {
		p.t.Fatal(err)
	}
	o.commit(join)
	changes, err := p.s.Admit(p.Signer, answer, p.now)
	if err != nil {
		p.t.Fatal(err)
	}
	p.commit(changes...)
	accepted := p.s.Entries[p.s.Head].Event
	p.tell(accepted, append(slices.Clone(others), o)...)
	p.roster(o)
	p.giveKeys(o)
}

func (p *peer) roster(o *peer) {
	p.t.Helper()
	pages, err := p.s.MakeRoster(p.Signer, o.device(), p.now)
	if err != nil {
		p.t.Fatal(err)
	}
	for _, page := range pages {
		held, changes, err := o.s.ReceivePage(page, p.device(), o.now)
		if err != nil || held {
			p.t.Fatal(held, err)
		}
		o.commit(changes...)
	}
	o.settle()
}

func (p *peer) texts() []string {
	var out []string
	for _, id := range p.s.Order {
		text, _ := p.s.Content(id)["text"].(string)
		out = append(out, text)
	}
	return out
}

// a group of n peers; the first is the owner.
func newGroup(t testing.TB, n int) []*peer {
	t.Helper()
	var all []*peer
	for i := range n {
		p := newPeer(t, byte(i+1))
		if i == 0 {
			p.commit(NewGroup("g-1", p.fingerprint, p.name, Info{Title: "Group"}, p.Signer))
		} else {
			all[0].admit(p, all[1:]...)
		}
		all = append(all, p)
	}
	for _, p := range all {
		if p.s.Me().Status != Active || p.s.Head != all[0].s.Head || p.s.Epoch != all[0].s.Epoch || p.s.Keys[p.s.Epoch].Secret == nil {
			t.Fatalf("%s: %s, epoch %d", p.name, p.s.Me().Status, p.s.Epoch)
		}
		if len(p.s.Participants()) != n || len(p.s.Held) != 0 {
			t.Fatalf("%s sees %d members, holds %d", p.name, len(p.s.Participants()), len(p.s.Held))
		}
	}
	return all
}

func sameState(t *testing.T, a, b *State) {
	t.Helper()
	for what, pair := range map[string][2]any{
		"info": {a.Info, b.Info}, "head": {a.Head, b.Head}, "epoch": {a.Epoch, b.Epoch}, "owner": {a.Owner, b.Owner}, "order": {a.Order, b.Order},
		"pinned": {a.Pinned, b.Pinned}, "cursors": {a.Cursors(), b.Cursors()},
	} {
		if !reflect.DeepEqual(pair[0], pair[1]) {
			t.Errorf("%s:\n%v\n%v", what, pair[0], pair[1])
		}
	}
	for d, p := range a.People {
		q := b.People[d]
		if q == nil || p.Role != q.Role || p.Status != q.Status || p.Permissions != q.Permissions || p.SigningKey != q.SigningKey {
			t.Errorf("%s:\n%+v\n%+v", d, p, q)
		}
	}
	for _, id := range a.Order {
		if !reflect.DeepEqual(a.Content(id), b.Content(id)) {
			t.Error("content")
		}
	}
}

// reopen replays the log.
func (p *peer) reopen() {
	p.t.Helper()
	s, err := Open(p.log)
	if err != nil {
		p.t.Fatal(err)
	}
	if !reflect.DeepEqual(s, p.s) {
		a, b := reflect.ValueOf(*s), reflect.ValueOf(*p.s)
		for i := range a.NumField() {
			if x, y := fmt.Sprintf("%+v", a.Field(i)), fmt.Sprintf("%+v", b.Field(i)); x != y {
				p.t.Errorf("%s: %s %.600s %.600s", p.name, a.Type().Field(i).Name, x, y)
			}
		}
		for d, q := range p.s.People {
			if !reflect.DeepEqual(q, s.People[d]) {
				p.t.Errorf("%+v %+v", s.People[d], q)
			}
		}
		p.t.Fatalf("%s: another state after a restart", p.name)
	}
}

func TestGroupLife(t *testing.T) {
	all := newGroup(t, 4)
	owner, b, c, d := all[0], all[1], all[2], all[3]
	sayAll := func(p *peer, text string) Event {
		e := p.say(text)
		for _, q := range all {
			if q != p && q.s.Me().participates() {
				if out, err := q.take(e, p); err != nil || !out.Stored {
					t.Fatal(q.name, out, err)
				}
			}
		}
		return e
	}
	first := sayAll(b, "hello")
	sayAll(owner, "welcome")
	for _, p := range all {
		if !slices.Equal(p.texts(), []string{"hello", "welcome"}) {
			t.Fatal(p.texts())
		}
	}
	// Roles, restrictions, settings.
	owner.tell(owner.do(owner.s.SetRole(owner.Signer, b.device(), Moderator, "", owner.now)), b, c, d)
	owner.tell(owner.do(owner.s.Restrict(owner.Signer, c.device(), PostMessages, "", owner.now)), b, c, d)
	info := owner.s.Info
	info.Title, info.TorOnly = "New", true
	owner.tell(owner.do(owner.s.Update(owner.Signer, info, false, false, "", owner.now)), b, c, d)
	if b.s.Me().Role != Moderator || c.s.Me().Status != Restricted || d.s.Info.Title != "New" || !d.s.Info.TorOnly {
		t.Fatal("control")
	}
	// A moderator deletes the message of another, edits only its own.
	b.now++
	del := b.do(b.s.Erase(b.Signer, first.ID, b.now))
	for _, q := range []*peer{owner, c, d} {
		if out, err := q.take(del, b); err != nil || !out.New {
			t.Fatal(err)
		}
	}
	if d.s.Content(first.ID) != nil || !d.s.Entries[first.ID].Buried {
		t.Fatal("not deleted")
	}
	welcome := owner.s.Order[1]
	if _, _, err := b.s.EditText(b.Signer, welcome, "x", b.now); !errors.Is(err, ErrDenied) {
		t.Fatal(err)
	}
	// Removal begins an epoch; the removed one hears of it and nothing after.
	removed := owner.do(owner.s.Remove(owner.Signer, d.device(), true, "", owner.now))
	owner.tell(removed, b, c, d)
	if d.s.Me().Status != Banned || b.s.People[d.device()].Status != Banned {
		t.Fatal("not removed")
	}
	if _, err := owner.s.MakeKey(owner.Signer, d.device(), owner.s.Epoch, owner.now); err == nil {
		t.Fatal("a key for the removed")
	}
	secret := sayAll(owner, "without D")
	if out, err := d.take(secret, owner); err == nil && out.New && d.s.Content(secret.ID) != nil {
		t.Fatal("D reads on")
	}
	if _, _, err := d.s.Text(d.Signer, "still here", "", d.now); !errors.Is(err, ErrDenied) {
		t.Fatal(err)
	}
	// It comes back by a new invite and reads what comes then, not what was.
	owner.admit(d, b, c)
	back := sayAll(b, "D is back")
	if d.s.Content(back.ID) == nil || d.s.Content(secret.ID) != nil || d.s.Me().Status != Active {
		t.Fatal("return")
	}
	again := sayAll(d, "I am")
	if b.s.Content(again.ID) == nil {
		t.Fatal("the returned is not heard")
	}
	// Another owner.
	transfer := owner.do(owner.s.Transfer(owner.Signer, b.device(), owner.now))
	owner.tell(transfer, b, c, d)
	if b.s.Owner != b.device() || !b.s.IsOwner() || owner.s.IsOwner() || owner.s.Me().Role != Administrator {
		t.Fatal("transfer")
	}
	if _, _, err := owner.s.Remove(owner.Signer, c.device(), false, "", owner.now); !errors.Is(err, ErrDenied) {
		t.Fatal(err)
	}
	// The former owner asks the new one.
	owner.now++
	ask := owner.do(owner.s.Propose(owner.Signer, Proposal{Action: "remove", Device: c.device(), Status: Left}, owner.now))
	for _, q := range []*peer{b, c, d} {
		if _, err := q.take(ask, owner); err != nil {
			t.Fatal(err)
		}
	}
	proposals := b.s.Proposals()
	if len(proposals) != 1 {
		t.Fatal(proposals)
	}
	for id, p := range proposals {
		changes, err := b.s.Execute(b.Signer, id, p, b.now)
		if err != nil {
			t.Fatal(err)
		}
		b.commit(changes...)
	}
	b.tell(b.s.Entries[b.s.Head].Event, owner, c, d)
	if c.s.Me().Status != Left || len(b.s.Proposals()) != 0 {
		t.Fatal("proposal")
	}
	for _, p := range all {
		p.reopen()
	}
	sameState(t, owner.s, b.s)
}

// Everything arrives in any order, several times, with losses, by others. In the
// end all have the same.
func TestAnyOrderGivesTheSame(t *testing.T) {
	for seed := range uint64(40) {
		rng := rand.New(rand.NewPCG(seed, 1))
		all := newGroup(t, 4)
		owner := all[0]
		var events []Event
		add := func(e Event) { events = append(events, e) }
		// All act without hearing each other, but for what they know already.
		for step := range 30 {
			p := all[rng.IntN(len(all))]
			p.now = 1_000_000 + int64(step)*10
			owner.now = p.now
			switch n := rng.IntN(10); {
			case n < 5:
				add(p.say(fmt.Sprint(p.name, " ", step)))
			case n == 5 && len(p.s.Order) > 0:
				id := p.s.Order[rng.IntN(len(p.s.Order))]
				if e, changes, err := p.s.EditText(p.Signer, id, "edited", p.now); err == nil {
					add(p.do(e, changes, nil))
				}
			case n == 6 && len(p.s.Order) > 0:
				id := p.s.Order[rng.IntN(len(p.s.Order))]
				if e, changes, err := p.s.Erase(p.Signer, id, p.now); err == nil {
					add(p.do(e, changes, nil))
				}
			case n == 7 && len(p.s.Order) > 0:
				id := p.s.Order[rng.IntN(len(p.s.Order))]
				add(p.do(p.s.Emit(p.Signer, ReactionAdd, Fields{"emoji": "👍"}, id, p.now)))
			case n == 8:
				info := owner.s.Info
				info.About = fmt.Sprint(step)
				add(owner.do(owner.s.Update(owner.Signer, info, false, false, "", owner.now)))
			}
			if rng.IntN(3) == 0 && len(events) > 0 {
				e := events[rng.IntN(len(events))]
				q := all[rng.IntN(len(all))]
				_, _ = q.take(e, all[rng.IntN(len(all))])
			}
		}
		for _, p := range all {
			p.now = 2_000_000
			order := rng.Perm(len(events) * 2)
			for _, i := range order {
				_, _ = p.take(events[i%len(events)], all[rng.IntN(len(all))])
			}
			for range 3 { // losses are made up for by sync
				for _, e := range events {
					_, _ = p.take(e, owner)
				}
			}
		}
		for _, p := range all {
			if p.s.Frozen != nil || len(p.s.Held) != 0 {
				t.Fatalf("seed %d: %s frozen %v, held %d", seed, p.name, p.s.Frozen, len(p.s.Held))
			}
			p.reopen()
		}
		// Verdicts may differ only where a right was lost meanwhile; here none was.
		for _, p := range all[1:] {
			sameState(t, owner.s, p.s)
		}
		if t.Failed() {
			t.Fatalf("seed %d", seed)
		}
	}
}

func TestSyncFillsGaps(t *testing.T) {
	all := newGroup(t, 3)
	owner, b, c := all[0], all[1], all[2]
	for i := range 250 {
		e := b.say(fmt.Sprint(i))
		if i%3 == 0 {
			_, _ = owner.take(e, b)
		}
	}
	for owner.s.Cursors()[b.device()] != b.s.Cursors()[b.device()] {
		events, more := b.s.Since(b.device(), owner.s.Cursors()[b.device()], owner.s.Me(), MaxSyncEvents)
		if len(events) == 0 || len(events) > MaxSyncEvents || more != (len(events) == MaxSyncEvents && events[len(events)-1].Sequence < b.s.NextOwn-1) {
			t.Fatal(len(events), more)
		}
		for _, e := range events {
			if _, err := owner.take(e, b); err != nil {
				t.Fatal(err)
			}
		}
	}
	// C has them from the owner alone.
	for {
		events, more := owner.s.Since(b.device(), c.s.Cursors()[b.device()], c.s.Me(), MaxSyncEvents)
		for _, e := range events {
			if _, err := c.take(e, owner); err != nil {
				t.Fatal(err)
			}
		}
		if !more {
			break
		}
	}
	sameState(t, b.s, c.s)
	// A newcomer gets nothing from before.
	d := newPeer(t, 9)
	owner.admit(d, b, c)
	for _, from := range []*peer{owner, b, c} {
		events, _ := owner.s.Since(from.device(), 0, owner.s.People[d.device()], MaxSyncEvents)
		for _, e := range events {
			if e.Epoch < owner.s.People[d.device()].joined() {
				t.Fatalf("epoch %d for someone who joined in %d", e.Epoch, owner.s.People[d.device()].joined())
			}
		}
	}
	// What was said between its admission and the roster is not lost.
	e := newPeer(t, 10)
	owner.tell(owner.do(owner.s.Invite(owner.Signer, e.fingerprint, e.name, "", owner.now)), b, c, d)
	in := owner.invite(e)
	answer, join, err := Join(nil, in, e.Signer, e.name, e.now)
	if err != nil {
		t.Fatal(err)
	}
	e.commit(join)
	changes, err := owner.s.Admit(owner.Signer, answer, owner.now)
	if err != nil {
		t.Fatal(err)
	}
	owner.commit(changes...)
	accepted := owner.s.Entries[owner.s.Head].Event
	owner.tell(accepted, b, c, d)
	early, early2 := owner.say("early"), b.say("early too")
	if _, err := owner.take(early2, b); err != nil {
		t.Fatal(err)
	}
	for _, ev := range []Event{early2, early, accepted} {
		if _, err := e.take(ev, owner); err != nil {
			t.Fatal(err)
		}
	}
	owner.roster(e)
	owner.giveKeys(e)
	if !slices.Equal(e.texts(), []string{"early", "early too"}) && !slices.Equal(e.texts(), []string{"early too", "early"}) {
		t.Fatalf("%v, held %d", e.texts(), len(e.s.Held))
	}
}

// forge signs an event of p without its own rules.
func (p *peer) forge(kind Kind, content Fields, target string, change func(*Event)) Event {
	p.t.Helper()
	raw, _ := json.Marshal(content)
	e := Event{GroupID: p.s.ID, Epoch: p.s.Epoch, Kind: kind, Fingerprint: p.fingerprint, Sequence: p.s.NextOwn, Previous: p.s.LastOwn, Head: p.s.Head,
		Clock: p.s.Clock.Tick(p.now), Target: target}
	if change != nil {
		change(&e)
	}
	e, err := e.Seal(p.Signer, p.s.Keys[e.Epoch].Secret, raw)
	if err != nil {
		p.t.Fatal(err)
	}
	return e
}

// Fields that an action does not have.
func TestAProposalBringsOnlyItsFields(t *testing.T) {
	all := newGroup(t, 3)
	owner, b, c := all[0], all[1], all[2]
	owner.tell(owner.do(owner.s.SetRole(owner.Signer, b.device(), Administrator, "", owner.now)), b, c)
	for _, f := range []Fields{
		{"control_proposal": "update_info", "title": "T", "description": "", "next_epoch": 999, "avatar_uri": "/data/data/app/files/identity.key", "owner_device_id": "x"},
		{"control_proposal": "set_role", "member_device_id": c.device(), "role": "MODERATOR", "permissions": int64(allPermissions), "next_epoch": 5},
		{"control_proposal": "restrict", "member_device_id": c.device(), "permissions": 1, "next_epoch": 5},
	} {
		e := b.forge(System, f, "", nil)
		b.do(e, []Change{{Place: &Place{Event: e.Fields(), Verdict: Accepted}}}, nil)
		if _, err := owner.take(e, b); err != nil {
			t.Fatal(err)
		}
		before := owner.s.Epoch
		proposals := owner.s.Proposals()
		if len(proposals) != 1 {
			t.Fatalf("%v: %v", f, proposals)
		}
		for id, p := range proposals {
			changes, err := owner.s.Execute(owner.Signer, id, p, owner.now)
			if err != nil {
				t.Fatal(err)
			}
			owner.commit(changes...)
		}
		head := owner.s.Entries[owner.s.Head].Event
		content, _ := json.Marshal(owner.s.Content(head.ID))
		for _, bad := range []string{"next_epoch", "identity.key", "avatar_uri", "owner_device_id"} {
			if strings.Contains(string(content), bad) {
				t.Errorf("signed %s", content)
			}
		}
		if owner.s.Epoch != before || owner.s.Info.Avatar != "" {
			t.Fatal("epoch")
		}
		owner.tell(head, b, c)
		_, _ = c.take(e, b)
	}
	if p := owner.s.People[c.device()]; p.Permissions != PostMessages || p.Status != Restricted {
		t.Fatalf("%+v", p)
	}
}

// An owner that follows such fields stops the group instead of breaking it.
func TestForeignEpochFreezes(t *testing.T) {
	for _, next := range []int64{1, 2, 100} {
		all := newGroup(t, 3)
		owner, b, c := all[0], all[1], all[2]
		for kind, f := range map[Kind]Fields{
			RoleChanged:  {"member_device_id": c.device(), "role": "MODERATOR", "permissions": int64(DefaultPermissions(Moderator)), "next_epoch": next},
			GroupUpdated: {"title": "T", "description": "", "next_epoch": next},
		} {
			if kind == GroupUpdated && next == owner.s.Epoch+1 {
				continue
			}
			e := owner.forge(kind, f, "", nil)
			epoch := b.s.Epoch
			fresh := newGroup(t, 3)[1]
			_ = fresh
			out, changes, err := b.s.Receive(e, owner.device(), b.now)
			if !errors.Is(err, ErrFrozen) || out.Stored || len(changes) != 1 || changes[0].Freeze == nil || b.s.Epoch != epoch {
				t.Fatalf("%s %d: %+v %v", kind, next, out, err)
			}
		}
	}
	// A regular change of the epoch is followed.
	all := newGroup(t, 2)
	owner, b := all[0], all[1]
	e := owner.forge(GroupUpdated, Fields{"title": "T", "description": "", "next_epoch": owner.s.Epoch + 1}, "", nil)
	if out, err := b.take(e, owner); err != nil || !out.New || b.s.Epoch != owner.s.Epoch+1 {
		t.Fatal(out, err)
	}
	// The suite of no working client as well.
	all = newGroup(t, 2)
	e = all[0].forge(GroupUpdated, Fields{"title": "T", "description": "", "next_epoch": all[0].s.Epoch + 1, "crypto_suite": "2pchat-epoch-aes256gcm-ed25519-v2"}, "", nil)
	if _, err := all[1].take(e, all[0]); !errors.Is(err, ErrFrozen) || all[1].s.Frozen == nil {
		t.Fatal(err)
	}
	if _, err := all[1].take(all[0].say("x"), all[0]); !errors.Is(err, ErrFrozen) {
		t.Fatal(err)
	}
}

// A deletion reaches messages only, and only its own.
func TestDeletionCannotHideOthers(t *testing.T) {
	all := newGroup(t, 4)
	owner, b, c, d := all[0], all[1], all[2], all[3]
	e := b.say("truth")
	if _, err := c.take(e, b); err != nil {
		t.Fatal(err)
	}
	// C saw it first, and tells D it was C's own and deleted.
	lie := e.Bury()
	lie.Device, lie.Fingerprint, lie.Sequence, lie.Previous = c.device(), c.fingerprint, c.s.NextOwn, c.s.LastOwn
	del := c.forge(Delete, Fields{"target_event_id": e.ID, "target_author_device_id": c.device(), "target_author_sequence": lie.Sequence,
		"target_previous_author_event": lie.Previous, "target_hlc_physical_ms": e.Clock.Physical, "target_hlc_logical": e.Clock.Logical}, e.ID,
		func(ev *Event) { ev.Sequence, ev.Previous = lie.Sequence+1, e.ID })
	for _, ev := range []Event{del, lie, del} {
		_, _ = d.take(ev, c)
	}
	if out, err := d.take(e, owner); err != nil || !out.Stored {
		t.Fatal(out, err)
	}
	if text, _ := d.s.Content(e.ID)["text"].(string); text != "truth" {
		t.Fatalf("hidden: %+v", d.s.Entries[e.ID])
	}
	if !d.s.People[c.device()].Suspect {
		t.Error("C is not known for it")
	}
	d.reopen()

	// A moderator cannot delete what governs the group.
	owner.tell(owner.do(owner.s.SetRole(owner.Signer, b.device(), Moderator, "", owner.now)), b, c, d)
	if _, _, err := b.s.Erase(b.Signer, b.s.Head, b.now); !errors.Is(err, ErrDenied) {
		t.Fatal(err)
	}
	head := b.s.Head
	bad := b.forge(Delete, Fields{"target_event_id": head}, head, nil)
	if out, err := owner.take(bad, b); err != nil || owner.s.Entries[bad.ID].Verdict != Skipped || owner.s.Entries[head].Buried {
		t.Fatal(out, err)
	}
}

// A deletion that comes before its message, also before the first one of its
// author (S2), and the tombstones of sync.
func TestDeletionBeforeTheMessage(t *testing.T) {
	all := newGroup(t, 4)
	b, c, d := all[1], all[2], all[3]
	first := b.say("first")
	if first.Sequence != 1 {
		t.Fatal(first.Sequence)
	}
	b.now++
	del := b.do(b.s.Erase(b.Signer, first.ID, b.now))
	if out, err := c.take(del, b); err != nil || !out.Held {
		t.Fatal(out, err)
	}
	if out, err := c.take(first, b); err != nil || !out.New || !c.s.Entries[first.ID].Buried || c.s.Content(first.ID) != nil {
		t.Fatal(out, err)
	}
	// D gets only the tombstone, as from any peer.
	events, _ := b.s.Since(b.device(), 0, b.s.People[d.device()], 100)
	if len(events) != 2 || !events[0].Tombstone {
		t.Fatal(events)
	}
	for range 2 {
		for _, e := range events {
			_, _ = d.take(e, c)
		}
	}
	// The deletion is the successor of what it deletes, and it is only held.
	if d.s.Entries[first.ID] == nil {
		next := b.say("after")
		_, _ = d.take(next, b)
		for _, e := range events {
			_, _ = d.take(e, c)
		}
	}
	if entry := d.s.Entries[first.ID]; entry == nil || !entry.Buried || d.s.Cursors()[b.device()] < 2 {
		t.Fatalf("%+v %v", entry, d.s.Cursors()[b.device()])
	}
	// A tombstone without a deletion is nothing.
	e2 := b.say("kept")
	b.say("next")
	if out, err := d.take(e2.Bury(), c); err == nil || out.Stored {
		t.Fatal(out, err)
	}
}

// The log of someone who left has no gap.
func TestEventsOfTheRemovedLeaveNoGap(t *testing.T) {
	all := newGroup(t, 3)
	owner, b, c := all[0], all[1], all[2]
	// The owner had not heard of them when it removed their author.
	late := []Event{b.say("one"), b.say("two")}
	owner.tell(owner.do(owner.s.Remove(owner.Signer, b.device(), false, "", owner.now)), b, c)
	for _, e := range late {
		if out, err := c.take(e, owner); err != nil || !out.Stored || c.s.Entries[e.ID].Verdict != Skipped {
			t.Fatal(out, err)
		}
	}
	if c.s.Cursors()[b.device()] != 2 || len(c.texts()) != 0 {
		t.Fatal(c.s.Cursors()[b.device()], c.texts())
	}
	// It has the old secret and dates an event back: not shown.
	forged := b.forge(Message, Fields{"text": "back then"}, "", func(e *Event) { e.Epoch, e.Head = b.s.Epoch-1, b.s.Entries[b.s.Head].Event.Head })
	out, err := c.take(forged, owner)
	if err == nil && c.s.Content(forged.ID) != nil && slices.Contains(c.s.Order, forged.ID) {
		t.Fatal(out, "shown")
	}
}

// Two ways from one point.
func TestForkFreezes(t *testing.T) {
	all := newGroup(t, 3)
	owner, b, c := all[0], all[1], all[2]
	one := owner.forge(GroupUpdated, Fields{"title": "One", "description": ""}, "", nil)
	two := owner.forge(GroupUpdated, Fields{"title": "Two", "description": ""}, "", func(e *Event) { e.Sequence, e.Previous = e.Sequence+1, one.ID })
	if _, err := b.take(one, owner); err != nil {
		t.Fatal(err)
	}
	if _, err := b.take(two, owner); !errors.Is(err, ErrFrozen) || b.s.Frozen == nil || b.s.Frozen.Reason != FrozenFork || len(b.s.Frozen.Events) != 2 {
		t.Fatal(err, b.s.Frozen)
	}
	if b.s.Info.Title != "One" {
		t.Fatal(b.s.Info.Title)
	}
	b.reopen()
	// For one place of an author: known for it, not followed.
	same := owner.forge(GroupUpdated, Fields{"title": "Three", "description": ""}, "", nil)
	if _, err := c.take(one, owner); err != nil {
		t.Fatal(err)
	}
	if _, err := c.take(same, owner); !errors.Is(err, ErrEquivocation) || !c.s.People[owner.device()].Suspect || c.s.Info.Title != "One" {
		t.Fatal(err)
	}

	// An administrator of Kotlin removes someone; the owner's change of the same
	// moment came first or second.
	for _, ownerFirst := range []bool{true, false} {
		all := newGroup(t, 4)
		owner, b, c, d := all[0], all[1], all[2], all[3]
		owner.tell(owner.do(owner.s.SetRole(owner.Signer, b.device(), Administrator, "", owner.now)), b, c, d)
		remove := b.forge(MemberRemoved, Fields{"member_device_id": c.device(), "status": "LEFT", "next_epoch": b.s.Epoch + 1}, c.device(), nil)
		update := owner.forge(GroupUpdated, Fields{"title": "Mine", "description": ""}, "", nil)
		order := []Event{remove, update}
		if ownerFirst {
			slices.Reverse(order)
		}
		for i, e := range order {
			_, err := d.take(e, all[0])
			if frozen := i == 1 && !ownerFirst; errors.Is(err, ErrFrozen) != frozen {
				t.Fatal(ownerFirst, i, err)
			}
		}
		if ownerFirst && (d.s.Frozen != nil || d.s.Info.Title != "Mine" || !d.s.People[c.device()].participates()) {
			t.Fatal("owner first")
		}
	}
}

// What is said under another's name.
func TestInvitesAndAnswersOfOthers(t *testing.T) {
	all := newGroup(t, 2)
	owner, b := all[0], all[1]
	guest, eve := newPeer(t, 20), newPeer(t, 21)
	owner.tell(owner.do(owner.s.Invite(owner.Signer, guest.fingerprint, "Guest", "", owner.now)), b)
	in := owner.invite(guest)
	// B knows the invite and answers with a key of its own.
	forged, err := InviteResponse{InviteID: in.ID, GroupID: in.GroupID, Accepted: true, Fingerprint: guest.fingerprint, Name: "Guest", Created: b.now}.Sign(b.Signer)
	if err != nil {
		t.Fatal(err)
	}
	// The caller asks for the key that the session of the sender proves: it is not
	// that of B's key for the guest's fingerprint.
	if forged.Verify(guest.pub()) == nil {
		t.Fatal("verified")
	}
	// An invite in the name of the owner with another key.
	fake := in
	fake.Owner.SigningKey = eve.Public()
	fake, err = fake.Sign(eve.Signer)
	if err != nil {
		t.Fatal(err)
	}
	if fake.Verify(owner.pub()) == nil {
		t.Fatal("verified")
	}
	// One for someone else.
	if err := CheckInvite(nil, in, eve.fingerprint, guest.now); !errors.Is(err, ErrRefused) {
		t.Fatal(err)
	}
	for what, change := range map[string]func(*peer){
		"expired": func(p *peer) { p.now += InviteLifetime + 1 },
		"future":  func(p *peer) { p.now -= MaxSkew + 1 },
	} {
		p := *guest
		change(&p)
		if err := CheckInvite(nil, in, guest.fingerprint, p.now); err == nil {
			t.Error(what)
		}
	}
	// The owner's answer to an unknown or foreign answer.
	answer, _ := Answer(in, guest.Signer, "Guest", true, guest.now)
	for what, change := range map[string]func(*InviteResponse){
		"id":   func(a *InviteResponse) { a.InviteID = randomHex() },
		"who":  func(a *InviteResponse) { a.Fingerprint, a.Device = eve.fingerprint, eve.device() },
		"when": func(a *InviteResponse) { a.Created = 1 },
	} {
		a := answer
		change(&a)
		if _, err := owner.s.Admit(owner.Signer, a, owner.now); !errors.Is(err, ErrRefused) {
			t.Error(what, err)
		}
	}
	// A change in between makes it stale; a new invite works.
	owner.tell(owner.do(owner.s.SetRole(owner.Signer, b.device(), Moderator, "", owner.now)), b)
	if _, err := owner.s.Admit(owner.Signer, answer, owner.now); !errors.Is(err, ErrStale) {
		t.Fatal(err)
	}
	owner.let(guest, b)
	// Twice does nothing, with another key it is refused.
	answer.InviteID = slices.Sorted(maps.Keys(owner.s.Issued))[0]
	for id, issued := range owner.s.Issued {
		if issued.Device != guest.device() {
			continue
		}
		again, _ := Answer(Invite{ID: id, GroupID: in.GroupID, Recipient: in.Recipient}, guest.Signer, "Guest", true, guest.now)
		if changes, err := owner.s.Admit(owner.Signer, again, owner.now); err != nil || len(changes) != 0 {
			t.Fatal(changes, err)
		}
		other, _ := Answer(Invite{ID: id, GroupID: in.GroupID, Recipient: in.Recipient}, eve.Signer, "Guest", true, guest.now)
		if _, err := owner.s.Admit(owner.Signer, other, owner.now); !errors.Is(err, ErrRefused) {
			t.Fatal(err)
		}
	}
	// Declining ends the invite and begins an epoch.
	late := newPeer(t, 22)
	owner.tell(owner.do(owner.s.Invite(owner.Signer, late.fingerprint, "Late", "", owner.now)), b, guest)
	in = owner.invite(late)
	no, _ := Answer(in, late.Signer, "Late", false, late.now)
	epoch := owner.s.Epoch
	changes, err := owner.s.Admit(owner.Signer, no, owner.now)
	if err != nil {
		t.Fatal(err)
	}
	owner.commit(changes...)
	if owner.s.Epoch != epoch+1 || owner.s.People[late.device()].Status != Left {
		t.Fatal("declined")
	}
	// And so does waiting.
	owner.tell(owner.s.Entries[owner.s.Head].Event, b, guest)
	owner.tell(owner.do(owner.s.Invite(owner.Signer, late.fingerprint, "Late", "", owner.now)), b, guest)
	if got := owner.s.ExpiredInvites(owner.now + InviteLifetime + 10); !slices.Equal(got, []string{late.device()}) || len(owner.s.ExpiredInvites(owner.now)) != 0 {
		t.Fatal(got)
	}
}

// An invite holds the secret of the epoch that began with it.
func TestInviteHasNoOlderSecret(t *testing.T) {
	all := newGroup(t, 3)
	owner, b, c := all[0], all[1], all[2]
	owner.tell(owner.do(owner.s.Remove(owner.Signer, c.device(), false, "", owner.now)), b, c)
	between := owner.s.Keys[owner.s.Epoch].Secret
	if _, _, err := owner.s.MakeInvite(owner.Signer, c.device(), owner.now); err == nil {
		t.Fatal("an invite for someone who was not added")
	}
	owner.tell(owner.do(owner.s.Invite(owner.Signer, c.fingerprint, "C", "", owner.now)), b)
	in := owner.invite(c)
	secret, _ := unbase64(in.Secret)
	if string(secret) == string(between) || string(secret) != string(owner.s.Keys[owner.s.Epoch].Secret) {
		t.Fatal("the secret of the time between")
	}
	raw, _ := json.Marshal(owner.s.Content(owner.s.Head))
	if strings.Contains(string(raw), "secret") || strings.Contains(string(raw), "invite_json") {
		t.Fatalf("%s", raw)
	}
}

// Someone invited before, whom a member does not know, is admitted.
func TestAdmissionOfAnUnknownInvitee(t *testing.T) {
	owner, b, c := newPeer(t, 1), newPeer(t, 2), newPeer(t, 3)
	owner.commit(NewGroup("g", owner.fingerprint, "Owner", Info{Title: "G"}, owner.Signer))
	owner.do(owner.s.Invite(owner.Signer, b.fingerprint, "B", "", owner.now))
	owner.do(owner.s.Invite(owner.Signer, c.fingerprint, "C", "", owner.now))
	owner.let(b)
	if p := b.s.People[c.device()]; p == nil || p.Status != Invited || p.SigningKey != "" {
		t.Fatalf("%+v", p)
	}
	owner.let(c, b)
	for _, p := range []*peer{owner, b, c} {
		if len(p.s.Participants()) != 3 || p.s.Head != owner.s.Head {
			t.Fatal(p.name, p.s.Participants())
		}
	}
	e := c.say("hi")
	if _, err := b.take(e, c); err != nil || b.s.Content(e.ID) == nil {
		t.Fatal(err)
	}
	// With the roster of a Kotlin owner, which leaves the invited out.
	delete(b.s.People, "none")
	d, f := newPeer(t, 4), newPeer(t, 5)
	owner.tell(owner.do(owner.s.Invite(owner.Signer, f.fingerprint, "F", "", owner.now)), b, c)
	owner.tell(owner.do(owner.s.Invite(owner.Signer, d.fingerprint, "D", "", owner.now)), b, c)
	owner.let(d, b, c)
	delete(d.s.People, f.device())
	owner.let(f, b, c, d)
	if !d.s.People[f.device()].participates() {
		t.Fatal("unknown invitee")
	}
}

// Places of a device are used once, whatever is cleared.
func TestOwnCounterSurvives(t *testing.T) {
	all := newGroup(t, 3)
	owner, b, c := all[0], all[1], all[2]
	for i := range 5 {
		e := b.say(fmt.Sprint(i))
		for _, q := range []*peer{owner, c} {
			_, _ = q.take(e, b)
		}
	}
	head := b.s.Head
	b.commit(Change{Forget: &ForgetText{}})
	if len(b.texts()) != 0 || b.s.Head != head || b.s.Entries[head] == nil || b.s.Entries[head].Buried {
		t.Fatal("forget")
	}
	b.reopen()
	e := b.say("after")
	if e.Sequence != 6 {
		t.Fatal(e.Sequence)
	}
	for _, q := range []*peer{owner, c} {
		if out, err := q.take(e, b); err != nil || !out.New || q.s.Content(e.ID) == nil {
			t.Fatal(out, err)
		}
	}
	// What was cleared does not come back with sync.
	for _, ev := range c.s.Entries {
		_, _ = b.take(ev.Event, c)
	}
	if !slices.Equal(b.texts(), []string{"after"}) {
		t.Fatal(b.texts())
	}
	// Left, forgotten, and back.
	owner.tell(owner.do(owner.s.Remove(owner.Signer, b.device(), false, "", owner.now)), b, c)
	b.commit(Change{Left: true})
	b.reopen()
	owner.admit(b, c)
	e = b.say("back")
	if e.Sequence != 7 {
		t.Fatal(e.Sequence)
	}
	for _, q := range []*peer{owner, c} {
		if out, err := q.take(e, b); err != nil || q.s.Content(e.ID) == nil {
			t.Fatal(out, err)
		}
	}
	// Even the counter is gone: the owner's cursor tells it, and one place stays free.
	owner.tell(owner.do(owner.s.Remove(owner.Signer, b.device(), false, "", owner.now)), b, c)
	b.s, b.log = nil, nil
	owner.admit(b, c)
	e = b.say("new device")
	if e.Sequence != 9 {
		t.Fatal(e.Sequence)
	}
	for _, q := range []*peer{owner, c} {
		if out, err := q.take(e, b); err != nil || q.s.Content(e.ID) == nil {
			t.Fatal(out, err)
		}
	}
}

func TestRights(t *testing.T) {
	all := newGroup(t, 5)
	owner, admin, mod, member, other := all[0], all[1], all[2], all[3], all[4]
	rest := all[1:]
	owner.tell(owner.do(owner.s.SetRole(owner.Signer, admin.device(), Administrator, "", owner.now)), rest...)
	owner.tell(owner.do(owner.s.SetRole(owner.Signer, mod.device(), Moderator, "", owner.now)), rest...)
	e := other.say("target")
	for _, p := range all {
		if p != other {
			_, _ = p.take(e, other)
		}
	}
	can := func(p *peer, kind Kind, f Fields, target string) bool {
		ev := p.forge(kind, f, target, nil)
		out, changes, err := owner.s.Receive(ev, p.device(), owner.now)
		return err == nil && out.Stored && changes[0].Place.Verdict == Accepted
	}
	type row struct {
		kind   Kind
		f      Fields
		target string
		// owner, admin, mod, member
		want [4]bool
	}
	head := Fields{"target_event_id": e.ID, "target_author_device_id": e.Device, "target_author_sequence": e.Sequence,
		"target_previous_author_event": "", "target_hlc_physical_ms": e.Clock.Physical, "target_hlc_logical": e.Clock.Logical}
	for _, r := range []row{
		{Message, Fields{"text": "x"}, "", [4]bool{true, true, true, true}},
		{Message, Fields{"text": " "}, "", [4]bool{}},
		{Edit, Fields{"text": "x"}, e.ID, [4]bool{true, true, false, false}},
		{Delete, head, e.ID, [4]bool{true, true, true, false}},
		{Pin, Fields{}, e.ID, [4]bool{true, true, true, false}},
		{ReactionAdd, Fields{"emoji": "👍"}, e.ID, [4]bool{true, true, true, true}},
		{ReactionAdd, Fields{"emoji": strings.Repeat("x", 65)}, e.ID, [4]bool{}},
		{ReadReceipt, Fields{}, e.ID, [4]bool{true, true, true, true}},
		{Typing, Fields{}, e.ID, [4]bool{}},
		{Poll, Fields{"question": "q", "options": []any{"a", "b"}}, "", [4]bool{true, true, true, true}},
		{Poll, Fields{"question": "q", "options": []any{"a", "a"}}, "", [4]bool{}},
		{GroupUpdated, Fields{"title": "T", "description": ""}, "", [4]bool{true, false, false, false}},
		{MemberRemoved, Fields{"member_device_id": other.device(), "status": "LEFT", "next_epoch": owner.s.Epoch + 1}, other.device(), [4]bool{true, true, false, false}},
		{MemberRemoved, Fields{"member_device_id": owner.device(), "status": "LEFT", "next_epoch": owner.s.Epoch + 1}, owner.device(), [4]bool{}},
		{MemberRemoved, Fields{"member_device_id": admin.device(), "status": "BANNED", "next_epoch": owner.s.Epoch + 1}, admin.device(), [4]bool{true, false, false, false}},
		{MemberRemoved, Fields{"member_device_id": other.device(), "status": "LEFT", "next_epoch": owner.s.Epoch + 2}, other.device(), [4]bool{}},
		{RoleChanged, Fields{"member_device_id": other.device(), "role": "OWNER", "permissions": int64(allPermissions)}, "", [4]bool{}},
		{RoleChanged, Fields{"member_device_id": other.device(), "role": "MEMBER", "permissions": int64(allPermissions)}, "", [4]bool{}},
		{RoleChanged, Fields{"member_device_id": other.device(), "role": "MODERATOR", "permissions": int64(DefaultPermissions(Moderator))}, "", [4]bool{true, false, false, false}},
		{MemberRestricted, Fields{"member_device_id": other.device(), "permissions": int64(allPermissions)}, "", [4]bool{}},
		{MemberRestricted, Fields{"member_device_id": owner.device(), "permissions": 0}, "", [4]bool{}},
		{System, Fields{"control_proposal": "set_role", "member_device_id": other.device(), "role": "MODERATOR"}, "", [4]bool{true, true, false, false}},
		{System, Fields{"control_proposal": "remove", "member_device_id": other.device(), "status": "BANNED"}, "", [4]bool{true, true, true, false}},
		{System, Fields{"control_proposal": "remove", "member_device_id": other.device(), "status": "LEFT"}, "", [4]bool{true, true, false, false}},
		{System, Fields{"control_proposal": "dance"}, "", [4]bool{}},
		{MemberAdded, Fields{"member_device_id": DeviceID(newKeys(t, 40).fingerprint), "fingerprint": newKeys(t, 40).fingerprint, "peer_name": "x", "role": "MEMBER",
			"permissions": int64(DefaultPermissions(Member)), "status": "INVITED", "next_epoch": owner.s.Epoch + 1, "signing_key": ""}, "", [4]bool{true, false, false, false}},
		{MemberAdded, Fields{"member_device_id": DeviceID(newKeys(t, 40).fingerprint), "fingerprint": newKeys(t, 40).fingerprint, "peer_name": "x", "role": "ADMINISTRATOR",
			"permissions": int64(DefaultPermissions(Member)), "status": "INVITED", "next_epoch": owner.s.Epoch + 1, "signing_key": ""}, "", [4]bool{}},
	} {
		for i, p := range []*peer{owner, admin, mod, member} {
			if got := can(p, r.kind, r.f, r.target); got != r.want[i] {
				t.Errorf("%s by %s %v: %v", r.kind, p.s.Me().Role, r.f, got)
			}
		}
	}
	// Restrictions, links, administrators only.
	owner.tell(owner.do(owner.s.Restrict(owner.Signer, member.device(), PostMessages, "", owner.now)), rest...)
	for text, want := range map[string]bool{"plain": true, "see https://a.b/c": false, "example.org": false} {
		if got := can(member, Message, Fields{"text": text}, ""); got != want {
			t.Error(text, got)
		}
	}
	if can(member, Media, Fields{"text": "x"}, "") || can(member, ReactionAdd, Fields{"emoji": "x"}, e.ID) {
		t.Error("restricted")
	}
	owner.tell(owner.do(owner.s.Restrict(owner.Signer, member.device(), PostMessages|PostMedia, "", owner.now)), rest...)
	if can(member, Media, Fields{"text": "https://a.b"}, "") || !can(member, Media, Fields{"text": "x"}, "") {
		t.Error("a link under a picture")
	}
	info := owner.s.Info
	info.AdminsOnly = true
	owner.tell(owner.do(owner.s.Update(owner.Signer, info, false, false, "", owner.now)), rest...)
	if can(mod, Message, Fields{"text": "x"}, "") || !can(admin, Message, Fields{"text": "x"}, "") {
		t.Error("administrators only")
	}
	// Tor only is never taken back.
	info.TorOnly = true
	owner.tell(owner.do(owner.s.Update(owner.Signer, info, false, false, "", owner.now)), rest...)
	if can(owner, GroupUpdated, Fields{"title": "T", "description": "", "tor_only_group": false}, "") {
		t.Error("Tor only was taken back")
	}
}

func TestLinksOfKotlin(t *testing.T) {
	var v struct {
		Policy struct {
			Links []struct {
				Text string
				Link bool
			}
		}
	}
	data := loadRaw(t)
	if err := json.Unmarshal(data, &v); err != nil || len(v.Policy.Links) != 14 {
		t.Fatal(err)
	}
	for _, l := range v.Policy.Links {
		if hasLink(l.Text) != l.Link {
			t.Errorf("%q: %v", l.Text, !l.Link)
		}
	}
}

// Nobody can fill the memory of another.
func TestHeldEventsAreBounded(t *testing.T) {
	all := newGroup(t, 3)
	owner, b, c := all[0], all[1], all[2]
	// Signed by a member, of an epoch that never comes.
	p := *b
	sealed := 0
	for i := range maxHeldAuthor + 50 {
		e := b.forge(Message, Fields{"text": "x"}, "", func(e *Event) {
			e.Sequence = b.s.NextOwn + int64(i)
			e.Head = sum("nowhere")
			if i > 0 {
				e.Previous = sum(fmt.Sprint(i))
			}
			if e.Sequence == 1 {
				e.Previous = ""
			}
		})
		if out, _ := c.take(e, b); out.Held {
			sealed++
		}
	}
	_ = p
	if sealed != maxHeldAuthor {
		t.Error("held", sealed)
	}
	// By strangers, whom B brings.
	held := 0
	for i := range maxHeldUnknown + 20 {
		k := newKeys(t, byte(50+i%100))
		e, err := Event{GroupID: owner.s.ID, Epoch: 1, Kind: Message, Fingerprint: k.fingerprint, Sequence: 1, Head: sum(fmt.Sprint(i)), Clock: Clock{1, 0}}.
			Seal(k.Signer, make([]byte, 32), []byte("{}"))
		if err != nil {
			t.Fatal(err)
		}
		if out, _ := c.take(e, b); out.Held {
			held++
		}
	}
	if held != maxHeldUnknown {
		t.Error("held of strangers", held)
	}
	// Others are still heard.
	e := owner.say("heard")
	if out, err := c.take(e, owner); err != nil || !out.New {
		t.Fatal(out, err)
	}
}

func TestRefusedEvents(t *testing.T) {
	all := newGroup(t, 3)
	owner, b, c := all[0], all[1], all[2]
	b.say("one")
	for what, change := range map[string]func(*Event){
		"future":     func(e *Event) { e.Clock.Physical = c.now + MaxSkew + 100 },
		"far ahead":  func(e *Event) { e.Sequence += maxGap + 1 },
		"old epoch":  func(e *Event) { e.Epoch = 1 },
		"group":      func(e *Event) { e.GroupID = "other" },
		"no such id": func(e *Event) { e.Fingerprint = newKeys(t, 99).fingerprint },
	} {
		secret := b.s.Keys[b.s.Epoch].Secret
		e := Event{GroupID: b.s.ID, Epoch: b.s.Epoch, Kind: Message, Fingerprint: b.fingerprint, Sequence: b.s.NextOwn, Previous: b.s.LastOwn, Head: b.s.Head, Clock: b.s.Clock.Tick(b.now)}
		change(&e)
		sealed, err := e.Seal(b.Signer, secret, []byte(`{"text":"x"}`))
		if err != nil {
			t.Fatal(what, err)
		}
		if out, _, err := c.s.Receive(sealed, b.device(), c.now); err == nil || out.Stored {
			t.Error(what, out)
		}
	}
	// In another's name.
	e := owner.forge(Message, Fields{"text": "x"}, "", func(e *Event) { e.Fingerprint, e.Sequence, e.Previous = b.fingerprint, b.s.NextOwn, b.s.LastOwn })
	if _, _, err := c.s.Receive(e, owner.device(), c.now); !errors.Is(err, ErrRefused) {
		t.Error(err)
	}
	// Content that cannot be opened keeps its place, so nothing after it is lost.
	bad, _ := Event{GroupID: b.s.ID, Epoch: b.s.Epoch, Kind: Message, Fingerprint: b.fingerprint, Sequence: b.s.NextOwn, Previous: b.s.LastOwn, Head: b.s.Head,
		Clock: b.s.Clock.Tick(b.now)}.Seal(b.Signer, make([]byte, 32), []byte(`{"text":"x"}`))
	if out, err := c.take(bad, b); err != nil || !out.Stored || c.s.Entries[bad.ID].Verdict != Skipped {
		t.Error(out, err)
	}
}

func TestKeyRequests(t *testing.T) {
	all := newGroup(t, 3)
	owner, b, c := all[0], all[1], all[2]
	joined := owner.s.People[c.device()].joined()
	ask := func(k Signer, device string, created int64, epochs ...int64) KeyRequest {
		q, err := KeyRequest{ID: "r", GroupID: owner.s.ID, Device: device, Epochs: epochs, Created: created}.Sign(k)
		if err != nil {
			t.Fatal(err)
		}
		return q
	}
	if got := owner.s.AllowedEpochs(ask(c.Signer, c.device(), owner.now, joined-1, joined, joined+5), c.device(), owner.now); !slices.Equal(got, []int64{joined}) {
		t.Fatal(got)
	}
	for what, got := range map[string][]int64{
		"carried by another": owner.s.AllowedEpochs(ask(c.Signer, c.device(), owner.now, joined), b.device(), owner.now), // K18
		"signed by another":  owner.s.AllowedEpochs(ask(b.Signer, c.device(), owner.now, joined), c.device(), owner.now),
		"old":                owner.s.AllowedEpochs(ask(c.Signer, c.device(), owner.now-MaxSkew-1, joined), c.device(), owner.now),
		"not the owner":      b.s.AllowedEpochs(ask(c.Signer, c.device(), b.now, joined), c.device(), b.now),
	} {
		if len(got) != 0 {
			t.Error(what, got)
		}
	}
	// A secret for another, of another epoch, from another.
	k, err := owner.s.MakeKey(owner.Signer, c.device(), owner.s.Epoch, owner.now)
	if err != nil {
		t.Fatal(err)
	}
	for what, run := range map[string]func() error{
		"recipient": func() error { _, _, err := b.s.ReceiveKey(k, owner.device()); return err },
		"carrier":   func() error { _, _, err := c.s.ReceiveKey(k, b.device()); return err },
		"other secret": func() error {
			other := k
			other.Secret = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
			other, _ = other.Sign(owner.Signer)
			_, _, err := c.s.ReceiveKey(other, owner.device())
			return err
		},
		"not the owner": func() error {
			other := k
			other.Fingerprint, other.Epoch = b.fingerprint, k.Epoch+1
			other, _ = other.Sign(b.Signer)
			_, _, err := c.s.ReceiveKey(other, b.device())
			return err
		},
		"future epoch": func() error {
			other := k
			other.Epoch++
			other, _ = other.Sign(owner.Signer)
			_, _, err := c.s.ReceiveKey(other, owner.device())
			return err
		},
	} {
		if run() == nil {
			t.Error(what)
		}
	}
}

func TestRosterPages(t *testing.T) {
	all := newGroup(t, 2)
	owner, b := all[0], all[1]
	d := newPeer(t, 30)
	owner.tell(owner.do(owner.s.Invite(owner.Signer, d.fingerprint, "D", "", owner.now)), b)
	in := owner.invite(d)
	answer, join, err := Join(nil, in, d.Signer, "D", d.now)
	if err != nil {
		t.Fatal(err)
	}
	d.commit(join)
	changes, err := owner.s.Admit(owner.Signer, answer, owner.now)
	if err != nil {
		t.Fatal(err)
	}
	owner.commit(changes...)
	pages, err := owner.s.MakeRoster(owner.Signer, d.device(), owner.now)
	if err != nil {
		t.Fatal(err)
	}
	// Too early: the event that admits is not here.
	if held, _, err := d.s.ReceivePage(pages[0], owner.device(), d.now); err != nil || !held {
		t.Fatal(held, err)
	}
	if d.s.Me().Status != Joining {
		t.Fatal(d.s.Me().Status)
	}
	// Until then nothing else is taken, and nothing can be said.
	said := owner.say("early")
	if out, err := d.take(said, owner); err != nil || out.Stored {
		t.Fatal(out, err)
	}
	if _, _, err := d.s.Text(d.Signer, "x", "", d.now); !errors.Is(err, ErrDenied) {
		t.Fatal(err)
	}
	if _, err := d.take(owner.s.Entries[owner.s.Head].Event, owner); err != nil {
		t.Fatal(err)
	}
	bad := pages[0]
	bad.Members = slices.Clone(bad.Members)
	for i := range bad.Members {
		if bad.Members[i].Device == owner.device() {
			bad.Members = slices.Delete(bad.Members, i, i+1)
			break
		}
	}
	bad, err = bad.Sign(owner.Signer)
	if err != nil {
		t.Fatal(err)
	}
	if _, _, err := d.s.ReceivePage(bad, owner.device(), d.now); !errors.Is(err, ErrRefused) {
		t.Fatal(err)
	}
	if _, _, err := d.s.ReceivePage(pages[0], b.device(), d.now); !errors.Is(err, ErrRefused) {
		t.Fatal(err)
	}
	owner.roster(d)
	if d.s.Me().Status != Active || len(d.s.Participants()) != 3 {
		t.Fatal(d.s.Me().Status)
	}
	d.reopen()
}

// FuzzReceive: any events of members in any order keep the invariants.
func FuzzReceive(f *testing.F) {
	f.Add([]byte{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12})
	f.Add([]byte{0, 0, 0, 255, 254, 3, 7, 7, 7, 1, 1, 1, 9, 8, 7, 6, 5, 4})
	f.Fuzz(func(t *testing.T, plan []byte) {
		if len(plan) > 60 {
			return
		}
		all := newGroup(t, 3)
		owner, watcher := all[0], all[2]
		var events []Event
		kinds := slices.Sorted(maps.Keys(kinds))
		for i := 0; i+2 < len(plan); i += 3 {
			p := all[int(plan[i])%2]
			if p.s.Keys[p.s.Epoch].Secret == nil {
				continue // it did not get the secret of the epoch it knows of
			}
			kind := kinds[int(plan[i+1])%len(kinds)]
			n := int(plan[i+2])
			target := ""
			if len(events) > 0 {
				target = events[n%len(events)].ID
			}
			content := Fields{"text": "x", "emoji": "x", "member_device_id": all[n%3].device(), "status": []string{"LEFT", "BANNED", "ACTIVE", "INVITED"}[n%4],
				"role": []string{"MEMBER", "OWNER", "ADMINISTRATOR", "MODERATOR"}[n%4], "permissions": int64(n) * 517 % (1 << 18), "next_epoch": owner.s.Epoch + int64(n%3),
				"joined_epoch": owner.s.Epoch + 1, "fingerprint": all[n%3].fingerprint, "peer_name": "n", "signing_key": all[(n+1)%3].Public(), "title": "t", "description": "",
				"control_proposal": []string{"remove", "leave", "set_role", "invite"}[n%4], "question": "q", "options": []any{"a", "b"}, "option_id": n % 3}
			e := p.forge(kind, content, target, func(e *Event) {
				if n%7 == 0 {
					e.Sequence++
				}
				if n%11 == 0 {
					e.Head = ""
				}
				if n%13 == 0 && e.Epoch > 1 {
					e.Clock.Logical = 5
				}
				if (e.Sequence == 1) != (e.Previous == "") {
					e.Previous = sum("x")
				}
			})
			events = append(events, e)
			_, _ = watcher.take(e, p)
			_, changes, err := p.s.Receive(e, p.device(), p.now)
			if err == nil {
				p.commit(changes...)
				p.settle()
			}
		}
		// The member says of some events, also those it has kept back, that they were
		// deleted, and shows them afterwards.
		if liar := all[1]; liar.s.Keys[liar.s.Epoch].Secret != nil && len(plan) > 2 {
			n := int(plan[len(plan)-1])
			kind := kinds[n%len(kinds)]
			kept := liar.forge(kind, Fields{"text": "x", "member_device_id": liar.device(), "role": "ADMINISTRATOR", "permissions": int64(DefaultPermissions(Administrator)),
				"status": "BANNED", "next_epoch": liar.s.Epoch + 1, "title": "t", "description": ""}, "", func(e *Event) {
				e.Sequence, e.Previous = e.Sequence+int64(n%50)+10, sum("x")
			})
			events = append(events, kept)
			lie := events[n/3%len(events)]
			clock := lie.Clock
			if n%4 == 0 {
				clock.Physical += 1 << 45
			}
			for _, e := range liar.grave([]Kind{Message, Edit, MemberRemoved}[n%3], lie.ID, lie.Epoch, lie.Head, clock) {
				_, _ = watcher.take(e, liar)
			}
		}
		for i := range events {
			_, _ = watcher.take(events[len(events)-1-i], owner)
		}
		s := watcher.s
		if s.Clock.Physical > watcher.now+MaxSkew {
			t.Fatal("clock")
		}
		for i, id := range s.Order {
			if e := s.Entries[id]; e == nil || !e.Event.Kind.Timeline() || slices.Index(s.Order, id) != i {
				t.Fatal("order")
			}
		}
		for at := s.Head; at != ""; at = s.heads[at] {
			if e := s.Entries[at]; e != nil && e.Event.Device != owner.device() {
				t.Fatal("a member changed the group")
			}
		}
		owners := 0
		for _, p := range s.People {
			if p.Role == Owner {
				owners++
			}
			if p.Status == Left || p.Status == Banned {
				if p.Permissions != 0 || p.participates() {
					t.Fatal("rights of the removed")
				}
			}
		}
		if owners != 1 || s.People[s.Owner].Role != Owner {
			t.Fatal("owners", owners)
		}
		seen := map[string]bool{}
		for at := s.Head; at != ""; at = s.heads[at] {
			e := s.Entries[at]
			if seen[at] || e != nil && (e.Buried || !e.Event.Kind.Control() || e.Verdict != Accepted) {
				t.Fatal("chain")
			}
			seen[at] = true
		}
		for id, e := range s.Entries {
			if a := s.authors[e.Event.Device]; a.slots[e.Event.Sequence] != id {
				t.Fatal("place")
			}
		}
		watcher.reopen()
	})
}
