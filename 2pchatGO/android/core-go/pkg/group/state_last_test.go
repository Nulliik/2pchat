package group

import (
	"errors"
	"slices"
	"testing"
)

// The last event of an author has none after it that names it.
func TestTombstoneOfTheLastEventWaits(t *testing.T) {
	all := newGroup(t, 4)
	owner, b, c := all[0], all[1], all[2]
	owner.tell(owner.do(owner.s.SetRole(owner.Signer, c.device(), Moderator, "", owner.now)), b, c, all[3])
	e := b.say("x")
	_, _ = c.take(e, b)
	c.now++
	del := c.do(c.s.Erase(c.Signer, e.ID, c.now))
	d := all[3]
	if out, err := d.take(del, c); err != nil || !out.Held {
		t.Fatal(out, err)
	}
	if out, err := d.take(e.Bury(), c); err == nil || out.New {
		t.Fatal(out, err)
	}
	next := b.say("y")
	_, _ = d.take(next, b)
	if out, err := d.take(e.Bury(), c); err != nil || !out.New {
		t.Fatal(out, err)
	}
}

func TestRosterMustActivateThisDevice(t *testing.T) {
	all := newGroup(t, 2)
	owner, b := all[0], all[1]
	pages, err := owner.s.MakeRoster(owner.Signer, b.device(), owner.now)
	if err != nil {
		t.Fatal(err)
	}
	b.s.Me().Status = Joining
	for what, change := range map[string]func(*RosterMember){
		"restricted": func(m *RosterMember) { m.Status = Restricted },
		"invited":    func(m *RosterMember) { m.Status = Invited },
		"other": func(m *RosterMember) {
			o := newKeys(t, 77)
			m.Device, m.Fingerprint = DeviceID(o.fingerprint), o.fingerprint
		},
	} {
		p := pages[0]
		p.Members = slices.Clone(p.Members)
		for i := range p.Members {
			if p.Members[i].Device == b.device() {
				change(&p.Members[i])
			}
		}
		p, err := p.Sign(owner.Signer)
		if err != nil {
			t.Fatal(what, err)
		}
		if _, _, err := b.s.ReceivePage(p, owner.device(), b.now); !errors.Is(err, ErrRefused) {
			t.Error(what, err)
		}
	}
	if _, changes, err := b.s.ReceivePage(pages[0], owner.device(), b.now); err != nil || len(changes) != 2 {
		t.Error(err)
	}
}

// Whoever comes back does not trust the roster from before.
func TestOldRosterIsNotTrusted(t *testing.T) {
	all := newGroup(t, 3)
	owner, b, c := all[0], all[1], all[2]
	owner.tell(owner.do(owner.s.Remove(owner.Signer, b.device(), false, "", owner.now)), b, c)
	owner.tell(owner.do(owner.s.Invite(owner.Signer, b.fingerprint, "B", "", owner.now)), c)
	in := owner.invite(b)
	_, join, err := Join(b.s, in, b.Signer, "B", b.now)
	if err != nil {
		t.Fatal(err)
	}
	b.commit(join)
	if b.s.People[c.device()].participates() || b.s.Me().Status != Joining || !b.s.People[owner.device()].participates() {
		t.Fatal("trusted")
	}
	if got := b.s.Participants(); !slices.Equal(got, []string{owner.device()}) {
		t.Fatal(got)
	}
}
