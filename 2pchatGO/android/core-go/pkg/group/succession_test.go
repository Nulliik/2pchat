package group

import (
	"errors"
	"testing"
)

func later(days int64, all ...*peer) {
	for _, p := range all {
		p.now += days * day
	}
}

// heired is a group of four whose owner named the second as the successor.
func heired(t *testing.T) (owner, heir, c, d *peer) {
	t.Helper()
	all := newGroup(t, 4)
	owner, heir, c, d = all[0], all[1], all[2], all[3]
	owner.tell(owner.do(owner.s.Appoint(owner.Signer, heir.device(), 30, owner.now)), heir, c, d)
	return
}

func TestSuccession(t *testing.T) {
	owner, heir, c, d := heired(t)
	for _, p := range []*peer{owner, heir, c, d} {
		if got, ok := p.s.Successor(); !ok || got.NewDevice != heir.device() {
			t.Fatal(p.name)
		}
		p.reopen()
	}
	later(29, owner, heir, c, d)
	if _, _, err := heir.s.Claim(heir.Signer, heir.now); !errors.Is(err, ErrDenied) {
		t.Fatal("too early", err)
	}
	later(2, owner, heir, c, d)
	if _, _, err := c.s.Claim(c.Signer, c.now); !errors.Is(err, ErrDenied) {
		t.Fatal("another member", err)
	}
	claim := heir.do(heir.s.Claim(heir.Signer, heir.now))
	heir.tell(claim, c, d)
	// The owner comes back, says something before it hears of the claim, and gives way.
	owner.now++
	owner.do(owner.s.RepeatHeir(owner.Signer, owner.now))
	if _, err := owner.take(claim, c); err != nil {
		t.Fatal(err)
	}
	for _, p := range []*peer{owner, c, d} {
		if p.s.Owner != heir.device() || p.s.Frozen != nil || p.s.People[owner.device()].Role != Administrator {
			t.Fatal(p.name, p.s.Owner, p.s.Frozen)
		}
		if _, ok := p.s.Successor(); ok {
			t.Fatal("the new owner named nobody")
		}
		p.reopen()
	}
	// The new owner rules, and the lineage proves it to someone who joins.
	e := newPeer(t, 9)
	e.now = heir.now
	heir.admit(e, owner, c, d)
	sameState(t, heir.s, c.s)
	if in := heir.s.Lineage; len(in) != 1 || e.s.Owner != heir.device() {
		t.Fatal(len(in))
	}
}

func TestClaimsThatAreRefused(t *testing.T) {
	for what, prepare := range map[string]func(owner, heir, c *peer){
		"the owner spoke": func(owner, heir, c *peer) {
			later(20, owner, c)
			if _, err := c.take(owner.say("here"), owner); err != nil {
				t.Fatal(err)
			}
		},
		"another successor": func(owner, heir, c *peer) {
			owner.now++
			if _, err := c.take(owner.do(owner.s.Appoint(owner.Signer, c.device(), 30, owner.now)), owner); err != nil {
				t.Fatal(err)
			}
		},
		"none any more": func(owner, heir, c *peer) {
			owner.now++
			if _, err := c.take(owner.do(owner.s.Appoint(owner.Signer, "", 0, owner.now)), owner); err != nil {
				t.Fatal(err)
			}
		},
	} {
		owner, heir, c, _ := heired(t)
		prepare(owner, heir, c)
		c.now += 31 * day
		heir.now += 31 * day
		claim := heir.do(heir.s.Claim(heir.Signer, heir.now))
		if _, err := c.take(claim, heir); err != nil || c.s.Owner != owner.device() || c.s.Entries[claim.ID].Verdict != Skipped {
			t.Error(what, err)
		}
	}
	// A claim that says it is of another time, or before the time has come.
	_, heir, c, _ := heired(t)
	transition, _ := heir.s.Successor()
	content := Fields{"member_device_id": heir.device(), "owner_transition": transition.Fields()}
	c.now += 31 * day
	early := heir.forge(OwnershipTransferred, content, transition.ID(), func(e *Event) { e.Clock.Physical = heir.now + 29*day })
	if out, _ := c.take(early, heir); !out.Stored || c.s.Owner == heir.device() {
		t.Error("early")
	}
}

// A claim waits for the owner's word about the successor.
func TestClaimWaitsForTheCertificate(t *testing.T) {
	all := newGroup(t, 3)
	owner, heir, c := all[0], all[1], all[2]
	named := owner.do(owner.s.Appoint(owner.Signer, heir.device(), 7, owner.now))
	if _, err := heir.take(named, owner); err != nil {
		t.Fatal(err)
	}
	later(8, heir, c)
	claim := heir.do(heir.s.Claim(heir.Signer, heir.now))
	if out, err := c.take(claim, heir); err != nil || !out.Held {
		t.Fatal(out, err)
	}
	if _, err := c.take(named, heir); err != nil || c.s.Owner != heir.device() {
		t.Fatal(err)
	}
}

// Whoever changed the group again before the claim came cannot follow both.
func TestClaimAgainstAnOwnerWhoWentOn(t *testing.T) {
	owner, heir, c, d := heired(t)
	later(31, owner, heir, c, d)
	claim := heir.do(heir.s.Claim(heir.Signer, heir.now))
	heir.tell(claim, c)
	owner.s.Returning = true
	if _, _, err := owner.s.Remove(owner.Signer, d.device(), false, "", owner.now); !errors.Is(err, ErrNoKey) {
		t.Fatal(err)
	}
	owner.s.Returning = false
	owner.now++
	removed := owner.do(owner.s.Remove(owner.Signer, d.device(), false, "", owner.now))
	if _, err := owner.take(claim, heir); !errors.Is(err, ErrFrozen) || owner.s.Frozen == nil {
		t.Fatal(err)
	}
	if _, err := c.take(removed, owner); err != nil || c.s.Frozen != nil || c.s.Owner != heir.device() {
		t.Fatal(err, c.s.Frozen)
	}
}

func TestAppointments(t *testing.T) {
	owner, heir, c, _ := heired(t)
	for _, days := range []int64{0, 6, 181} {
		if _, _, err := owner.s.Appoint(owner.Signer, heir.device(), days, owner.now); !errors.Is(err, ErrDenied) {
			t.Error(days, err)
		}
	}
	if _, _, err := owner.s.Appoint(owner.Signer, owner.device(), 30, owner.now); !errors.Is(err, ErrDenied) {
		t.Error("oneself", err)
	}
	if _, _, err := c.s.Appoint(c.Signer, c.device(), 30, c.now); !errors.Is(err, ErrDenied) {
		t.Error("not the owner", err)
	}
	// What a member says about a successor does not count.
	c.now++
	said := c.do(c.s.Emit(c.Signer, System, Fields{"successor": ""}, "", c.now))
	if _, err := heir.take(said, c); err != nil {
		t.Fatal(err)
	}
	if _, ok := heir.s.Successor(); !ok {
		t.Error("a member took it back")
	}
	// The successor leaves: the next word names nobody.
	owner.do(owner.s.Remove(owner.Signer, heir.device(), false, "", owner.now))
	owner.now++
	owner.do(owner.s.RepeatHeir(owner.Signer, owner.now))
	if named, _, _ := owner.s.HeirNamed(); named {
		t.Error("gone")
	}
}

func TestAnonymousPoll(t *testing.T) {
	p := newGroup(t, 2)[0]
	for _, hidden := range []bool{false, true} {
		p.now++
		e := p.do(p.s.MakePoll(p.Signer, "?", []string{"a", "b"}, hidden, p.now))
		if _, _, anonymous, ok := p.s.PollOf(e.ID); !ok || anonymous != hidden {
			t.Error(hidden)
		}
	}
}
