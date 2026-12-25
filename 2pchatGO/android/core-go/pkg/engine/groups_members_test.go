package engine

import (
	"fmt"
	"slices"
	"strings"
	"testing"
	"time"

	"twopchat/core/pkg/crypto"
	"twopchat/core/pkg/group"
)

// strangers is an owner with two members who are no contacts of each other. Dials
// of those two over Tor reach each other.
func strangers(t *testing.T) (owner, a, b *node) {
	t.Helper()
	all := nodes(t, 3)
	friends(t, all, [2]int{0, 1}, [2]int{0, 2})
	owner, a, b = all[0], all[1], all[2]
	a.overlays(t, b)
	b.overlays(t, a)
	for i, n := range []*node{a, b} {
		if err := n.SetLocalEndpoints([]string{"1.2.3.4:5000", testOnion(t, fmt.Sprint(42000+i))}); err != nil {
			t.Fatal(err)
		}
	}
	return owner, a, b
}

func (n *node) joins(t *testing.T, name string, tor bool) {
	t.Helper()
	eventually(t, name+" is invited", func() bool { return len(n.GroupInvites()) > 0 })
	if _, err := n.GroupAccept(n.GroupInvites()[0].ID, name, tor); err != nil {
		t.Fatal(err)
	}
}

func (n *node) groupWith(t *testing.T, a, b *node, torA, torB bool) string {
	t.Helper()
	id, err := n.GroupCreate("A group", "O", group.Info{}, false, []GroupPerson{{a.Fingerprint, "A"}, {b.Fingerprint, "B"}})
	if err != nil {
		t.Fatal(err)
	}
	a.joins(t, "A", torA)
	b.joins(t, "B", torB)
	converged(t, id, n, a, b)
	return id
}

func linked(a, b *node) bool {
	return a.routeTo(b.Fingerprint) == Onion && b.routeTo(a.Fingerprint) == Onion
}

func TestStrangersMeetOverTor(t *testing.T) {
	owner, a, b := strangers(t)
	id := owner.groupWith(t, a, b, true, true)
	eventually(t, "they meet", func() bool { return linked(a, b) })
	if owner.routeTo(a.Fingerprint) != Direct {
		t.Fatal("a contact is reached as before")
	}
	// The owner is not needed any more.
	owner.Close()
	a.do(t, id, GroupCommand{Do: "text", Text: "from a"})
	eventually(t, "b hears a", func() bool { return slices.Contains(b.texts(id), "from a") })
	media := b.do(t, id, GroupCommand{Do: "media", Files: []GroupFile{{Data: []byte("data"), Name: "voice.m4a", Mime: "audio/mp4"}}})
	eventually(t, "a has the file", func() bool { _, err := a.ReadGroupFile(id, media, 0); return err == nil })
	// Nothing but groups passes, and neither is shown as a person.
	if err := a.SendMessage(b.Fingerprint, Message{ID: fileMsg, Text: "psst"}); err == nil {
		t.Fatal("a stranger was written to")
	}
	for _, n := range []*node{a, b} {
		peers, _ := n.Snapshot()
		for _, p := range peers {
			if p.Fingerprint == a.Fingerprint || p.Fingerprint == b.Fingerprint {
				t.Fatal("a stranger is in the list of peers")
			}
		}
		for _, e := range n.drainEvents() {
			if e.Kind != KindGroup && (e.Peer == a.Fingerprint || e.Peer == b.Fingerprint) {
				t.Fatalf("%+v", e)
			}
		}
	}
	owner = groupNode(t, owner.seed, owner.dir)
	owner.contacts(t, a, b)
	for _, n := range []*node{a, b} {
		n.contacts(t, owner)
	}
	// Leaving the choice ends it at once, on both sides.
	a.do(t, id, GroupCommand{Do: "tor", On: false})
	eventually(t, "they part", func() bool { return a.routeTo(b.Fingerprint) == "" && b.routeTo(a.Fingerprint) == "" })
	eventually(t, "the address is taken back", func() bool {
		told := "?"
		b.look(id, func(s *group.State) { told = s.Onion(group.DeviceID(a.Fingerprint)) })
		return told == ""
	})
	b.do(t, id, GroupCommand{Do: "text", Text: "later"})
	time.Sleep(500 * time.Millisecond)
	if a.online(b.Fingerprint) || b.online(a.Fingerprint) {
		t.Fatal("still connected")
	}
	a.do(t, id, GroupCommand{Do: "tor", On: true})
	eventually(t, "they meet again", func() bool { return linked(a, b) && slices.Contains(a.texts(id), "later") })
	// Forbidding Tor ends it too, and nothing replaces it.
	if err := b.SetRoutes([]Route{Direct}); err != nil {
		t.Fatal(err)
	}
	eventually(t, "no Tor", func() bool { return a.routeTo(b.Fingerprint) == "" && b.routeTo(a.Fingerprint) == "" })
	time.Sleep(500 * time.Millisecond)
	if a.online(b.Fingerprint) || b.online(a.Fingerprint) {
		t.Fatal("another route was used")
	}
}

func TestStrangersWithoutTheChoice(t *testing.T) {
	for _, choice := range [][2]bool{{true, false}, {false, true}, {false, false}} {
		owner, a, b := strangers(t)
		id := owner.groupWith(t, a, b, choice[0], choice[1])
		a.do(t, id, GroupCommand{Do: "text", Text: "through the owner"})
		eventually(t, "b hears a", func() bool { return slices.Contains(b.texts(id), "through the owner") })
		time.Sleep(500 * time.Millisecond)
		if a.online(b.Fingerprint) || b.online(a.Fingerprint) {
			t.Fatalf("%v: connected", choice)
		}
		for i, n := range []*node{a, b} {
			other := []*node{b, a}[i]
			n.mu.Lock()
			members := len(n.members)
			n.mu.Unlock()
			if members != 0 && choice[0] != choice[1] && !choice[i] {
				t.Fatalf("%v: %d would be accepted", choice, members)
			}
			address := ""
			other.look(id, func(s *group.State) { address = s.Onion(group.DeviceID(n.Fingerprint)) })
			if (address != "") != choice[i] {
				t.Fatalf("%v: told %q", choice, address)
			}
			if strings.Contains(address, "1.2.3") {
				t.Fatal("told another address")
			}
		}
	}
}

func TestStrangerOfAnotherGroup(t *testing.T) {
	owner, a, b := strangers(t)
	tor := owner.groupWith(t, a, b, true, true)
	quiet := owner.groupWith(t, a, b, false, true)
	eventually(t, "they meet", func() bool { return linked(a, b) })
	owner.Close()
	// Their session belongs to the other group: in this one a did not choose it.
	for i, n := range []*node{a, b} {
		other := []*node{b, a}[i].Fingerprint
		for id, want := range map[string]bool{tor: true, quiet: false} {
			r := n.hub().get(id)
			eventually(t, "the session is for the right group", func() bool {
				r.mu.Lock()
				defer r.mu.Unlock()
				return (n.groupLink(other, false) != nil) && (r.link(other) != nil) == want
			})
		}
	}
	a.do(t, quiet, GroupCommand{Do: "text", Text: "quiet"})
	b.do(t, quiet, GroupCommand{Do: "text", Text: "quiet too"})
	a.do(t, tor, GroupCommand{Do: "text", Text: "loud"})
	eventually(t, "the other group works", func() bool { return slices.Contains(b.texts(tor), "loud") })
	time.Sleep(500 * time.Millisecond)
	if slices.Contains(b.texts(quiet), "quiet") || slices.Contains(a.texts(quiet), "quiet too") {
		t.Fatal("one group used the session of another")
	}
}

func TestRemovedStranger(t *testing.T) {
	owner, a, b := strangers(t)
	id := owner.groupWith(t, a, b, true, true)
	eventually(t, "they meet", func() bool { return linked(a, b) })
	owner.do(t, id, GroupCommand{Do: "remove", Peer: b.Fingerprint})
	eventually(t, "they part", func() bool { return a.routeTo(b.Fingerprint) == "" && b.routeTo(a.Fingerprint) == "" })
	// Who comes back is asked again, and an address of before does not count.
	owner.do(t, id, GroupCommand{Do: "invite", People: []GroupPerson{{b.Fingerprint, "B"}}})
	b.joins(t, "B", false)
	eventually(t, "b is back", func() bool { return b.member(id) })
	converged(t, id, owner, a, b)
	time.Sleep(500 * time.Millisecond)
	if a.online(b.Fingerprint) {
		t.Fatal("connected with the address of before")
	}
	notes := 0
	owner.look(id, func(s *group.State) {
		for e, entry := range s.Entries {
			if _, ok := s.Content(e)["onion"]; ok && entry.Event.Fingerprint == b.Fingerprint {
				notes++
			}
		}
	})
	if notes != 1 {
		t.Fatal(notes, "notes: one of before must not need taking back")
	}
	// Who joins later learns the addresses too.
	told := ""
	b.look(id, func(s *group.State) { told = s.Onion(group.DeviceID(a.Fingerprint)) })
	if told == "" {
		eventually(t, "a names its address again", func() bool {
			b.look(id, func(s *group.State) { told = s.Onion(group.DeviceID(a.Fingerprint)) })
			return told != ""
		})
	}
}

// Who joins later learns the addresses named before.
func TestLateStrangerLearnsAddresses(t *testing.T) {
	all := nodes(t, 3)
	friends(t, all, [2]int{0, 1}, [2]int{0, 2})
	owner, a, c := all[0], all[1], all[2]
	if err := a.SetLocalEndpoints([]string{testOnion(t, "42010")}); err != nil {
		t.Fatal(err)
	}
	id, err := owner.GroupCreate("A group", "O", group.Info{}, false, []GroupPerson{{a.Fingerprint, "A"}})
	if err != nil {
		t.Fatal(err)
	}
	a.joins(t, "A", true)
	told := func(n *node) string {
		address := ""
		n.look(id, func(s *group.State) { address = s.Onion(group.DeviceID(a.Fingerprint)) })
		return address
	}
	eventually(t, "the owner knows", func() bool { return told(owner) != "" })
	owner.do(t, id, GroupCommand{Do: "invite", People: []GroupPerson{{c.Fingerprint, "C"}}})
	c.joins(t, "C", true)
	eventually(t, "the late one knows", func() bool { return told(c) != "" })
}

// What a member names is dialed over Tor only, if it is an onion address at all.
func TestAddressesThatMembersName(t *testing.T) {
	owner, a, b := strangers(t)
	id := owner.groupWith(t, a, b, true, true)
	// b has no address of its own now, and names others.
	if err := b.SetLocalEndpoints(nil); err != nil {
		t.Fatal(err)
	}
	direct := newLink(t, a.endpoint(), 0)
	r := b.hub().get(id)
	for _, address := range []string{direct.address, "192.0.2.1:80", "[200::1]:80", "abc.onion:80", strings.Repeat("a", 56) + ".onion:80", "not an address", strings.Repeat("x", 5000)} {
		if _, err := r.act(func(s *group.State, now time.Time) (string, error) {
			return r.made(now)(s.Emit(r.g.signer, group.System, group.Fields{"onion": address}, "", now.UnixMilli()))
		}); err != nil {
			t.Fatal(err)
		}
		eventually(t, "a has it", func() bool {
			told := ""
			a.look(id, func(s *group.State) { told = s.Onion(group.DeviceID(b.Fingerprint)) })
			return told == address
		})
		time.Sleep(300 * time.Millisecond)
		a.mu.Lock()
		members := len(a.members)
		a.mu.Unlock()
		if members != 0 || direct.conns.Load() != 0 || a.online(b.Fingerprint) {
			t.Fatalf("%q was taken for an address", address)
		}
	}
}

func TestMemberCannotChangeItsAddressAllTheTime(t *testing.T) {
	owner, a, b := strangers(t)
	owner.groupWith(t, a, b, true, true)
	eventually(t, "they meet", func() bool { return linked(a, b) })
	hub := a.hub()
	hub.mu.Lock()
	first := hub.onions[b.Fingerprint].address
	hub.mu.Unlock()
	other := testOnion(t, "43000")
	if err := b.SetLocalEndpoints([]string{other}); err != nil {
		t.Fatal(err)
	}
	time.Sleep(1500 * time.Millisecond)
	hub.mu.Lock()
	now := hub.onions[b.Fingerprint]
	if now.address != first {
		t.Fatal("changed at once")
	}
	hub.onions[b.Fingerprint] = knownOnion{now.address, time.Now().Add(-memberAddress)}
	hub.mu.Unlock()
	eventually(t, "changed later", func() bool {
		hub.mu.Lock()
		defer hub.mu.Unlock()
		return hub.onions[b.Fingerprint].address == other
	})
}

func TestNoMoreThanSomeStrangersAreDialed(t *testing.T) {
	n := groupNode(t, newSeed(t), t.TempDir())
	if _, err := n.StartRoute(Onion, "127.0.0.1:1"); err != nil {
		t.Fatal(err)
	}
	var list []string
	addresses := map[string]string{}
	for range 60 {
		id, err := crypto.IdentityKeyPairFromSeed(newSeed(t))
		if err != nil {
			t.Fatal(err)
		}
		list = append(list, id.Fingerprint())
		addresses[id.Fingerprint()] = testOnion(t, "42000")
	}
	if err := n.SetMembers(list); err != nil {
		t.Fatal(err)
	}
	n.setMemberAddresses(addresses)
	time.Sleep(500 * time.Millisecond)
	n.mu.Lock()
	defer n.mu.Unlock()
	dialed := 0
	for _, p := range n.peers {
		if len(p.dials) > 0 {
			dialed++
		}
	}
	if dialed == 0 || dialed > maxMemberLinks {
		t.Fatal(dialed, "are dialed")
	}
}

// Frames of a group over Tor only need the session to stay there.
func TestTorOnlyGroupHoldsItsSessions(t *testing.T) {
	all := nodes(t, 2)
	friends(t, all, everyPair(2)...)
	id := makeGroup(t, all)
	held := func() bool {
		all[0].mu.Lock()
		defer all[0].mu.Unlock()
		return all[0].torGroups[all[1].Fingerprint]
	}
	time.Sleep(300 * time.Millisecond)
	if held() {
		t.Fatal("held without a reason")
	}
	on := true
	all[0].do(t, id, GroupCommand{Do: "update", TorOnly: &on})
	eventually(t, "held", held)
	all[0].do(t, id, GroupCommand{Do: "resign"})
	eventually(t, "free again", func() bool { return !held() })
}
