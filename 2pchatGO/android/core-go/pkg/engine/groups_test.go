package engine

import (
	"bytes"
	"errors"
	"fmt"
	"math/rand/v2"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"twopchat/core/pkg/crypto"
	"twopchat/core/pkg/group"
)

var testRoot = bytes.Repeat([]byte{3}, 32)

func groupNode(t *testing.T, seed []byte, dir string) *node {
	t.Helper()
	return nodeWithGroups(t, seed, dir, testRoot)
}

// nodeWithGroups opens the groups before routes start, as the application does.
func nodeWithGroups(t *testing.T, seed []byte, dir string, root []byte, tune ...func(*Config)) *node {
	t.Helper()
	cfg := testConfig(dir)
	for _, f := range tune {
		f(&cfg)
	}
	e, err := Open(seed, cfg)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(e.Close)
	if err := e.OpenGroups(root); err != nil {
		t.Fatal(err)
	}
	if e.OpenGroups(root) == nil {
		t.Fatal("opened twice")
	}
	port, err := e.StartRoute(Direct, "")
	if err != nil {
		t.Fatal(err)
	}
	return &node{Engine: e, seed: seed, dir: dir, port: port}
}

// contacts makes others the contacts of n.
func (n *node) contacts(t *testing.T, others ...*node) {
	t.Helper()
	var list []Contact
	for _, o := range others {
		list = append(list, Contact{Fingerprint: o.Fingerprint, Route: Direct, Endpoints: []string{o.endpoint()}})
	}
	if err := n.SetContacts(list); err != nil {
		t.Fatal(err)
	}
}

// friends is who has whom as a contact, by index.
func friends(t *testing.T, all []*node, pairs ...[2]int) {
	t.Helper()
	of := make([][]*node, len(all))
	for _, p := range pairs {
		of[p[0]] = append(of[p[0]], all[p[1]])
		of[p[1]] = append(of[p[1]], all[p[0]])
	}
	for i, n := range all {
		n.contacts(t, of[i]...)
	}
}

func (n *node) look(id string, do func(*group.State)) bool {
	r := n.hub().get(id)
	if r == nil {
		return false
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	do(r.st.S)
	return true
}

func (n *node) texts(id string) []string {
	var out []string
	n.look(id, func(s *group.State) {
		for _, e := range s.Order {
			text, _ := s.Content(e)["text"].(string)
			out = append(out, text)
		}
	})
	return out
}

func (n *node) do(t *testing.T, id string, c GroupCommand) string {
	t.Helper()
	event, err := n.GroupDo(id, c)
	if err != nil {
		t.Fatalf("%s: %v", c.Do, err)
	}
	return event
}

func eventually(t *testing.T, what string, ok func() bool) {
	t.Helper()
	deadline := time.Now().Add(30 * time.Second)
	for !ok() {
		if time.Now().After(deadline) {
			t.Fatalf("%s: not in time", what)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

// accepts waits for an invite and takes it.
func (n *node) accepts(t *testing.T, name string) {
	t.Helper()
	eventually(t, name+" is invited", func() bool { return len(n.GroupInvites()) > 0 })
	if _, err := n.GroupAccept(n.GroupInvites()[0].ID, name, false); err != nil {
		t.Fatal(err)
	}
}

func (n *node) member(id string) bool {
	in := false
	n.look(id, func(s *group.State) { in = s.IsMember() })
	return in
}

// makeGroup makes the first node the owner of a group with the others.
func makeGroup(t *testing.T, all []*node) string {
	t.Helper()
	var people []GroupPerson
	for i, n := range all[1:] {
		people = append(people, GroupPerson{n.Fingerprint, fmt.Sprintf("N%d", i+1)})
	}
	id, err := all[0].GroupCreate("A group", "N0", group.Info{}, false, people)
	if err != nil {
		t.Fatal(err)
	}
	for i, n := range all[1:] {
		n.accepts(t, fmt.Sprintf("N%d", i+1))
	}
	converged(t, id, all...)
	return id
}

// converged waits until all have the same members, chain and messages.
func converged(t *testing.T, id string, all ...*node) {
	t.Helper()
	view := func(n *node) string {
		out := ""
		n.look(id, func(s *group.State) {
			out = fmt.Sprint(s.Epoch, s.Head, s.Owner, s.Participants(), s.Order, s.Keys[s.Epoch].Head, s.IsMember(), s.Frozen, len(s.Held))
			for _, e := range s.Order {
				out += fmt.Sprint(s.Content(e))
			}
		})
		return out
	}
	deadline := time.Now().Add(60 * time.Second)
	for {
		same := true
		want := view(all[0])
		for _, n := range all[1:] {
			same = same && view(n) == want && n.member(id)
		}
		if same {
			return
		}
		if time.Now().After(deadline) {
			for i, n := range all {
				t.Logf("%d: %.700s", i, view(n))
				r := n.hub().get(id)
				r.mu.Lock()
				for k := range r.st.Tasks {
					t.Logf("  task %.80q", k)
				}
				r.mu.Unlock()
			}
			t.Fatal("the group did not converge")
		}
		time.Sleep(20 * time.Millisecond)
	}
}

func nodes(t *testing.T, n int) []*node {
	t.Helper()
	var all []*node
	for range n {
		all = append(all, groupNode(t, newSeed(t), t.TempDir()))
	}
	return all
}

func everyPair(n int) (out [][2]int) {
	for i := range n {
		for j := range i {
			out = append(out, [2]int{j, i})
		}
	}
	return out
}

func TestGroupOfFive(t *testing.T) {
	all := nodes(t, 5)
	// 3 and 4 do not know each other, nor does 1 know 4.
	friends(t, all, [2]int{0, 1}, [2]int{0, 2}, [2]int{0, 3}, [2]int{0, 4}, [2]int{1, 2}, [2]int{1, 3}, [2]int{2, 3}, [2]int{2, 4})
	id := makeGroup(t, all)
	for i, n := range all {
		n.do(t, id, GroupCommand{Do: "text", Text: fmt.Sprintf("from %d", i)})
	}
	eventually(t, "all messages", func() bool { return len(all[0].texts(id)) == 5 })
	converged(t, id, all...)
	first := ""
	all[3].look(id, func(s *group.State) { first = s.Order[0] })
	all[4].do(t, id, GroupCommand{Do: "react", Event: first, Text: "x", On: true})
	all[2].do(t, id, GroupCommand{Do: "text", Text: "answer", Event: first})
	converged(t, id, all...)
	// The owner goes away; the rest go on.
	all[0].Close()
	all[3].do(t, id, GroupCommand{Do: "text", Text: "without the owner"})
	eventually(t, "4 hears 3 through others", func() bool { return slices.Contains(all[4].texts(id), "without the owner") })
	// It comes back and learns what it missed.
	all[0] = groupNode(t, all[0].seed, all[0].dir)
	all[0].contacts(t, all[1:]...)
	for _, n := range all[1:] {
		n.mu.Lock()
		p := n.peers[all[0].Fingerprint]
		p.endpoints = []string{all[0].endpoint()}
		n.mu.Unlock()
	}
	eventually(t, "the owner is told", func() bool { return slices.Contains(all[0].texts(id), "without the owner") })
	converged(t, id, all...)
	// Someone is removed and does not read what comes after.
	all[0].do(t, id, GroupCommand{Do: "remove", Peer: all[4].Fingerprint})
	converged(t, id, all[:4]...)
	all[1].do(t, id, GroupCommand{Do: "text", Text: "in private"})
	converged(t, id, all[:4]...)
	eventually(t, "4 knows", func() bool { return !all[4].member(id) })
	if _, err := all[4].GroupDo(id, GroupCommand{Do: "text", Text: "still here"}); err == nil {
		t.Fatal("the removed one may write")
	}
	if slices.Contains(all[4].texts(id), "in private") {
		t.Fatal("the removed one reads on")
	}
	// And comes back, with the counter of before.
	all[0].do(t, id, GroupCommand{Do: "invite", People: []GroupPerson{{all[4].Fingerprint, "N4"}}})
	all[4].accepts(t, "N4")
	eventually(t, "4 is back", func() bool { return all[4].member(id) })
	all[4].do(t, id, GroupCommand{Do: "text", Text: "again"})
	eventually(t, "all hear 4", func() bool {
		for _, n := range all[:4] {
			if !slices.Contains(n.texts(id), "again") {
				return false
			}
		}
		return true
	})
}

func TestGroupSurvivesRestarts(t *testing.T) {
	all := nodes(t, 3)
	friends(t, all, everyPair(3)...)
	id := makeGroup(t, all)
	restart := func(i int) {
		all[i].Close()
		all[i] = groupNode(t, all[i].seed, all[i].dir)
		var others []*node
		for j, n := range all {
			if j != i {
				others = append(others, n)
			}
		}
		all[i].contacts(t, others...)
	}
	for round := range 4 {
		for i := range all {
			all[i].do(t, id, GroupCommand{Do: "text", Text: fmt.Sprintf("%d of round %d", i, round)})
			restart(i)
		}
	}
	eventually(t, "nothing is lost", func() bool { return len(all[0].texts(id)) == 12 })
	converged(t, id, all...)
	for _, n := range all {
		seen := map[string]bool{}
		for _, text := range n.texts(id) {
			if seen[text] {
				t.Errorf("%q twice", text)
			}
			seen[text] = true
		}
	}
	// Nothing waits any more.
	confirmed(t, id, all...)
}

func confirmed(t *testing.T, id string, all ...*node) {
	t.Helper()
	deadline := time.Now().Add(30 * time.Second)
	for {
		left := ""
		for i, n := range all {
			r := n.hub().get(id)
			r.mu.Lock()
			for k, task := range r.st.Tasks {
				fp := r.st.S.People[task.To].Fingerprint
				left += fmt.Sprintf("%d: %.90q to %.6s link %v try %+v sending %v; ", i, k, fp, r.link(fp) != nil, r.tries[k], r.sending[fp])
			}
			r.mu.Unlock()
		}
		if left == "" {
			return
		}
		if time.Now().After(deadline) {
			t.Fatal("not confirmed: ", left)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func TestGroupProposals(t *testing.T) {
	all := nodes(t, 4)
	friends(t, all, everyPair(4)...)
	id := makeGroup(t, all)
	all[0].do(t, id, GroupCommand{Do: "role", Peer: all[1].Fingerprint, Role: string(group.Administrator)})
	converged(t, id, all...)
	// Two wishes at once: the second counts although the first moves the head.
	title := "Another name"
	all[1].do(t, id, GroupCommand{Do: "update", Title: &title})
	all[1].do(t, id, GroupCommand{Do: "remove", Peer: all[3].Fingerprint})
	converged(t, id, all[:3]...)
	eventually(t, "the owner did both", func() bool {
		done := false
		all[0].look(id, func(s *group.State) { done = s.Info.Title == title && len(s.Participants()) == 3 })
		return done
	})
	converged(t, id, all[:3]...)
	if _, err := all[2].GroupDo(id, GroupCommand{Do: "remove", Peer: all[1].Fingerprint}); !errors.Is(err, group.ErrDenied) {
		t.Fatal(err)
	}
	// One leaves.
	all[2].do(t, id, GroupCommand{Do: "leave"})
	converged(t, id, all[:2]...)
	eventually(t, "2 is out", func() bool {
		out := false
		all[2].look(id, func(s *group.State) { out = s.Owner == "" && len(s.Keys) == 0 })
		return out
	})
	// The owner hands it over and leaves.
	if _, err := all[0].GroupDo(id, GroupCommand{Do: "leave"}); !errors.Is(err, group.ErrDenied) {
		t.Fatal(err)
	}
	all[0].do(t, id, GroupCommand{Do: "transfer", Peer: all[1].Fingerprint})
	converged(t, id, all[:2]...)
	all[0].do(t, id, GroupCommand{Do: "leave"})
	eventually(t, "the new owner is alone", func() bool {
		alone := false
		all[1].look(id, func(s *group.State) { alone = len(s.Participants()) == 1 && s.IsOwner() })
		return alone
	})
}

func TestGroupInvitesOnlyFromContacts(t *testing.T) {
	all := nodes(t, 3)
	friends(t, all, [2]int{0, 1}, [2]int{0, 2})
	if _, err := all[1].GroupCreate("A group", "N1", group.Info{}, false, []GroupPerson{{all[2].Fingerprint, "N2"}}); err == nil {
		t.Fatal("a stranger was invited")
	}
	id, err := all[0].GroupCreate("A group", "N0", group.Info{}, false, []GroupPerson{{all[1].Fingerprint, "N1"}, {all[2].Fingerprint, "N2"}})
	if err != nil {
		t.Fatal(err)
	}
	eventually(t, "invites", func() bool { return len(all[1].GroupInvites()) == 1 && len(all[2].GroupInvites()) == 1 })
	// Nothing happens before the user agrees, and it stays so after a restart.
	if all[1].hub().get(id) != nil {
		t.Fatal("joined without being asked")
	}
	all[1].Close()
	all[1] = groupNode(t, all[1].seed, all[1].dir)
	all[1].contacts(t, all[0])
	if len(all[1].GroupInvites()) != 1 {
		t.Fatal("the invite was lost")
	}
	in := all[1].GroupInvites()[0]
	if err := all[1].GroupDecline(in.ID, "N1"); err != nil || len(all[1].GroupInvites()) != 0 {
		t.Fatal(err)
	}
	eventually(t, "the owner knows", func() bool {
		gone := false
		all[0].look(id, func(s *group.State) { gone = s.ByFingerprint(all[1].Fingerprint).Status == group.Left })
		return gone
	})
	// A copy of the declined one that was still on its way, also after a restart.
	hub := all[1].hub()
	hub.mu.Lock()
	if len(hub.invites) != 1 || hub.invites[0].in.ID != in.ID {
		t.Fatal("the declined invite is not remembered")
	}
	declined := hub.invites[0].in
	hub.mu.Unlock()
	again := func() {
		eventually(t, "a session", func() bool { return all[1].online(all[0].Fingerprint) && all[1].SigningKey(all[0].Fingerprint) != nil })
		all[1].mu.Lock()
		p := all[1].peers[all[0].Fingerprint]
		s := p.session
		all[1].mu.Unlock()
		all[1].hub().receiveInvite(p, s, declined)
		if len(all[1].GroupInvites()) != 0 {
			t.Fatal("the declined invite is back")
		}
	}
	again()
	all[1].Close()
	all[1] = groupNode(t, all[1].seed, all[1].dir)
	all[1].contacts(t, all[0])
	again()
	all[2].accepts(t, "N2")
	eventually(t, "2 is in", func() bool { return all[2].member(id) })
	// An invite in the name of the owner that another contact sends.
	forged := newSeed(t)
	k, _ := crypto.IdentityKeyPairFromSeed(forged)
	device := group.DeviceID(all[0].Fingerprint)
	f, err := group.Invite{ID: "forged", GroupID: "g", Title: "T", Epoch: 1, Secret: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=", Cursors: map[string]int64{},
		Created: nowMillis(), RosterSize: 2, Owner: group.InviteMember{Fingerprint: all[0].Fingerprint, Device: device, Name: "O"},
		Recipient: group.InviteMember{Fingerprint: all[1].Fingerprint, Device: group.DeviceID(all[1].Fingerprint), Name: "R"}}.Sign(group.Signer{Key: k.Signing})
	if err != nil {
		t.Fatal(err)
	}
	p := &peer{fingerprint: all[2].Fingerprint, contact: true}
	all[1].hub().receiveInvite(p, nil, f)
	all[1].mu.Lock()
	owner := all[1].peers[all[0].Fingerprint]
	s := owner.session
	all[1].mu.Unlock()
	all[1].hub().receiveInvite(owner, s, f)
	if len(all[1].GroupInvites()) != 0 {
		t.Fatal("a forged invite is shown")
	}
}

// rawMember is a member of a group that is no engine, so that it can do wrong.
func TestGroupFramesOfOthers(t *testing.T) {
	all := nodes(t, 3)
	friends(t, all, everyPair(3)...)
	id := makeGroup(t, all)
	event := all[0].do(t, id, GroupCommand{Do: "text", Text: "first"})
	converged(t, id, all...)
	confirmed(t, id, all...)
	r := all[0].hub().get(id)
	r.mu.Lock()
	defer r.mu.Unlock()
	one, two := all[1].Fingerprint, all[2].Fingerprint
	d1, d2 := group.DeviceID(one), group.DeviceID(two)
	now := time.Now()
	tasks := func() int { return len(r.st.Tasks) }
	_ = r.st.Stage(group.Tx{Add: []group.Task{{To: d1, Type: group.TaskEvent, ID: event}}})
	had := tasks()
	// A confirmation in the name of another.
	r.receive(groupFrame{two, group.StoreAck{GroupID: id, EventID: event, Recipient: d1}}, now)
	r.receive(groupFrame{two, group.StoreAck{GroupID: id, EventID: event, Recipient: d2}}, now)
	if tasks() != had {
		t.Fatal("someone confirmed for another")
	}
	r.receive(groupFrame{one, group.StoreAck{GroupID: id, EventID: event, Recipient: d1}}, now)
	if tasks() != had-1 {
		t.Fatal("the confirmation was not taken")
	}
	// A request in the name of another, and one that is too eager.
	if r.answerSync(group.SyncRequest{ID: "a", GroupID: id, Device: d1, Cursors: map[string]int64{}}, d2, now) != nil {
		t.Fatal("answered for another")
	}
	answers := 0
	for range 100 {
		if r.answerSync(group.SyncRequest{ID: "a", GroupID: id, Device: d1, Cursors: map[string]int64{d1: 0, strings.Repeat("ab", 32): 0}}, d1, now) != nil {
			answers++
		}
	}
	if answers == 0 || answers > 21 {
		t.Fatal(answers, "answers at once")
	}
	// A batch nobody asked for.
	r.syncing = nil
	if r.receiveBatch(one, group.SyncBatch{ID: "x", GroupID: id}, now) {
		t.Fatal("took a batch without a request")
	}
	// Noise ends in a pause, for its sender only.
	bad := r.st.S.Entries[event].Event
	bad.ID, bad.Signature = strings.Repeat("cd", 32), strings.Repeat("A", 86)+"=="
	bad.Sequence += 5
	for range refusedMax + 5 {
		r.receive(groupFrame{one, bad}, now)
	}
	if !r.ignored(d1, now) || r.ignored(d2, now) || r.ignored(d1, now.Add(refusedPause+time.Second)) {
		t.Fatal("noise")
	}
	// A stranger is not heard at all.
	if _, then := r.receive(groupFrame{"stranger", bad}, now); then != nil {
		t.Fatal("a stranger is answered")
	}
}

func TestGroupKeepsItsSecrets(t *testing.T) {
	all := nodes(t, 2)
	friends(t, all, everyPair(2)...)
	id := makeGroup(t, all)
	all[0].do(t, id, GroupCommand{Do: "text", Text: "a very secret text"})
	converged(t, id, all...)
	var needles [][]byte
	all[1].look(id, func(s *group.State) {
		for _, k := range s.Keys {
			needles = append(needles, bytes.Clone(k.Secret))
		}
	})
	needles = append(needles, []byte("a very secret text"), []byte(id), []byte("A group"), testRoot)
	for _, n := range all {
		n.Close()
		_ = filepath.Walk(n.dir, func(path string, info os.FileInfo, err error) error {
			if err != nil || info.IsDir() {
				return err
			}
			b, _ := os.ReadFile(path)
			for _, needle := range needles {
				if bytes.Contains(b, needle) {
					t.Errorf("%q is in %s", needle, path)
				}
			}
			return nil
		})
	}
	// With another root the groups do not open, and nothing is lost by it.
	other := nodeWithGroups(t, all[0].seed, all[0].dir, bytes.Repeat([]byte{4}, 32))
	if len(other.hub().all) != 0 || other.hub().damaged != 1 {
		t.Fatal("opened with another key")
	}
	other.Close()
	again := groupNode(t, all[0].seed, all[0].dir)
	if len(again.texts(id)) != 1 {
		t.Fatal("the group is gone")
	}
}

// What people write to each other does not wait behind the frames of a group.
func TestPersonalMessagesGoFirst(t *testing.T) {
	a, b := groupNode(t, newSeed(t), t.TempDir()), groupNode(t, newSeed(t), t.TempDir())
	befriend(t, a, b)
	a.expect(t, "online", presence(b.Fingerprint, StateOnline))
	eventually(t, "negotiated", func() bool { return a.groupLink(b.Fingerprint, false) != nil })
	link := a.groupLink(b.Fingerprint, false)
	big := strings.Repeat("x", 700<<10)
	order := make(chan string, 20)
	// Something is on its way already.
	link.p.sendMu.Lock()
	for range 10 {
		go func() {
			_ = a.sendGroup(link, group.Fields{"type": group.TypeTyping, "version": 1, "group_id": "g", "pad": big})
			order <- "group"
		}()
	}
	time.Sleep(50 * time.Millisecond)
	go func() {
		_ = a.sendFrame(b.Fingerprint, map[string]any{"type": "typing_state", "is_typing": true})
		order <- "personal"
	}()
	eventually(t, "it waits", func() bool { return link.p.urgent.Load() == 1 })
	link.p.sendMu.Unlock()
	for i := range 11 {
		if <-order == "personal" {
			if i > 1 {
				t.Fatalf("%d group frames went first", i)
			}
			return
		}
	}
}

func TestTorOnlyGroupWaitsForTor(t *testing.T) {
	all := nodes(t, 2)
	friends(t, all, everyPair(2)...)
	id := makeGroup(t, all)
	on := true
	all[0].do(t, id, GroupCommand{Do: "update", TorOnly: &on})
	// The change itself must not go over another route either.
	time.Sleep(300 * time.Millisecond)
	torOnly := false
	all[1].look(id, func(s *group.State) { torOnly = s.Info.TorOnly })
	if torOnly {
		t.Fatal("a group that is for Tor only spoke over Direct")
	}
	all[0].do(t, id, GroupCommand{Do: "text", Text: "only Tor"})
	time.Sleep(300 * time.Millisecond)
	if len(all[1].texts(id)) != 0 {
		t.Fatal("a message went over Direct")
	}
}

func TestPeerWithoutGroups(t *testing.T) {
	a := groupNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir())
	befriend(t, a, b)
	a.expect(t, "online", presence(b.Fingerprint, StateOnline))
	if _, err := a.GroupCreate("A group", "A", group.Info{}, false, []GroupPerson{{b.Fingerprint, "B"}}); err != nil {
		t.Fatal(err)
	}
	time.Sleep(300 * time.Millisecond)
	if a.groupLink(b.Fingerprint, false) != nil || len(b.GroupInvites()) != 0 {
		t.Fatal("a peer without groups is sent their frames")
	}
	if _, err := b.GroupCreate("A group", "B", group.Info{}, false, nil); !errors.Is(err, ErrGroups) {
		t.Fatal(err)
	}
}

// Everyone knows only the owner.
func TestStarGroup(t *testing.T) {
	for _, n := range []int{7, 36} {
		if n > 10 && testing.Short() {
			continue
		}
		all := nodes(t, n)
		pairs := [][2]int{}
		for i := 1; i < n; i++ {
			pairs = append(pairs, [2]int{0, i})
		}
		friends(t, all, pairs...)
		id := makeGroup(t, all)
		for _, i := range []int{1, n - 1, n / 2} {
			all[i].do(t, id, GroupCommand{Do: "text", Text: fmt.Sprint("from ", i)})
		}
		eventually(t, "all hear all", func() bool {
			for _, m := range all {
				if len(m.texts(id)) < 3 {
					return false
				}
			}
			return true
		})
		for _, m := range all {
			m.Close()
		}
	}
}

// Those who all know each other are not told twice by everyone.
func TestRelayIsNotAFlood(t *testing.T) {
	// A relay waits 5 ticks for others to show they have the event. With the
	// usual 20 ms tick that is shorter than a frame takes under -race on a
	// small CI runner, and each late frame is a needless relay, so this test
	// counted the runner's speed. 100 ms keeps the wait well under the 2 s of
	// a real node.
	var all []*node
	for range 8 {
		all = append(all, nodeWithGroups(t, newSeed(t), t.TempDir(), testRoot, func(c *Config) { c.Tick = 100 * time.Millisecond }))
	}
	friends(t, all, everyPair(8)...)
	id := makeGroup(t, all)
	count := func() (sum int64) {
		for _, n := range all {
			sum += n.hub().sent.Load()
		}
		return sum
	}
	// Making the group goes on for a while (members told, keys, syncs): count
	// from when it is quiet, or its last frames count as the message's.
	before := count()
	for deadline, quiet := time.Now().Add(20*time.Second), time.Now(); time.Since(quiet) < 2*time.Second; {
		if time.Now().After(deadline) {
			t.Fatal("the group does not settle")
		}
		time.Sleep(100 * time.Millisecond)
		if now := count(); now != before {
			before, quiet = now, time.Now()
		}
	}
	all[3].do(t, id, GroupCommand{Do: "text", Text: "one"})
	converged(t, id, all...)
	time.Sleep(2 * time.Second) // past the longest relay wait
	if sent := count() - before; sent > 80 {
		t.Fatalf("%d frames for one message", sent)
	} else {
		t.Logf("%d frames", sent)
	}
}

// Many members, few contacts: everyone knows the owner and two neighbours.
func TestBigGroup(t *testing.T) {
	n := 12
	if os.Getenv("TWOPCHAT_BIG") != "" {
		n = 40
	}
	if testing.Short() {
		n = 6
	}
	all := nodes(t, n)
	pairs := [][2]int{}
	for i := 1; i < n; i++ {
		pairs = append(pairs, [2]int{0, i}, [2]int{i, i%(n-1) + 1})
	}
	pairs = slices.DeleteFunc(pairs, func(p [2]int) bool { return p[0] == p[1] })
	friends(t, all, pairs...)
	id := makeGroup(t, all)
	for i, m := range all {
		m.do(t, id, GroupCommand{Do: "text", Text: fmt.Sprint("from ", i)})
	}
	deadline := time.Now().Add(2 * time.Minute)
	for _, m := range all {
		for len(m.texts(id)) < n {
			if time.Now().After(deadline) {
				t.Fatalf("%d of %d messages", len(m.texts(id)), n)
			}
			time.Sleep(20 * time.Millisecond)
		}
	}
	converged(t, id, all...)
}

func TestGroupUnderDisruption(t *testing.T) {
	all := nodes(t, 6)
	friends(t, all, everyPair(6)...)
	id := makeGroup(t, all)
	stop := make(chan struct{})
	done := make(chan struct{})
	go func() {
		defer close(done)
		for {
			select {
			case <-stop:
				return
			case <-time.After(time.Duration(20+rand.IntN(60)) * time.Millisecond):
			}
			n := all[rand.IntN(len(all))]
			n.mu.Lock()
			for _, p := range n.peers {
				if p.session != nil && rand.IntN(3) == 0 {
					n.endLocked(p)
				}
			}
			n.mu.Unlock()
		}
	}()
	for i := range 60 {
		n := all[i%6]
		n.do(t, id, GroupCommand{Do: "text", Text: fmt.Sprint("message ", i)})
		switch i {
		case 20:
			all[0].do(t, id, GroupCommand{Do: "role", Peer: all[1].Fingerprint, Role: string(group.Moderator)})
		case 30:
			title := "Renamed"
			all[0].do(t, id, GroupCommand{Do: "update", Title: &title})
		case 40:
			all[0].do(t, id, GroupCommand{Do: "restrict", Peer: all[2].Fingerprint, Rights: int64(group.DefaultPermissions(group.Member))})
		}
		time.Sleep(20 * time.Millisecond)
	}
	close(stop)
	<-done
	eventually(t, "all messages", func() bool { return len(all[0].texts(id)) == 60 })
	converged(t, id, all...)
}

func TestGroupReadAndTyping(t *testing.T) {
	all := nodes(t, 3)
	friends(t, all, everyPair(3)...)
	id := makeGroup(t, all)
	event := all[0].do(t, id, GroupCommand{Do: "text", Text: "read me"})
	converged(t, id, all...)
	all[1].do(t, id, GroupCommand{Do: "read", Event: event, On: true})
	all[2].do(t, id, GroupCommand{Do: "read", Event: event})
	read := func(n, by *node) bool {
		is := false
		n.look(id, func(s *group.State) {
			for _, e := range s.Entries {
				is = is || e.Event.Kind == group.ReadReceipt && e.Event.Fingerprint == by.Fingerprint && e.Event.Target == event
			}
		})
		return is
	}
	eventually(t, "0 knows that 1 read it", func() bool { return read(all[0], all[1]) })
	time.Sleep(700 * time.Millisecond)
	if read(all[0], all[2]) {
		t.Fatal("2 does not tell what it reads")
	}
	if _, err := all[1].GroupDo(id, GroupCommand{Do: "typing", On: true}); err != nil {
		t.Fatal(err)
	}
	for _, on := range []bool{true, false} {
		all[2].expect(t, "typing", func(e Event) bool {
			return e.Kind == KindGroup && e.ID == id && e.Reason == GroupTyping && e.Peer == all[1].Fingerprint && e.Typing == on
		})
	}
}

// A message written before the secret of the epoch is here is sent when it comes.
func TestGroupMessageWaitsForTheKey(t *testing.T) {
	all := nodes(t, 3)
	friends(t, all, everyPair(3)...)
	id := makeGroup(t, all)
	r := all[1].hub().get(id)
	r.mu.Lock()
	epoch := r.st.S.Epoch
	key := r.st.S.Keys[epoch]
	delete(r.st.S.Keys, epoch)
	r.mu.Unlock()
	all[1].do(t, id, GroupCommand{Do: "text", Text: "soon"})
	if len(all[1].texts(id)) != 0 {
		t.Fatal("it was sent without a secret")
	}
	// The owner is asked for the secret. On a slow machine 1 asked for secrets
	// while it joined too, and the limits on requests and answers would hold the
	// next ones back for longer than the test waits.
	owner := all[0].hub().get(id)
	eventually(t, "all have it", func() bool {
		r.mu.Lock()
		r.keyAsked = time.Time{}
		r.mu.Unlock()
		owner.mu.Lock()
		clear(owner.keyGiven)
		owner.mu.Unlock()
		return slices.Contains(all[0].texts(id), "soon") && slices.Contains(all[2].texts(id), "soon")
	})
	converged(t, id, all...)
	r.mu.Lock()
	defer r.mu.Unlock()
	if !bytes.Equal(r.st.S.Keys[epoch].Secret, key.Secret) || len(r.st.Intents) != 0 {
		t.Fatal("the secret")
	}
}

func TestGroupHistoryIsCleared(t *testing.T) {
	all := nodes(t, 2)
	friends(t, all, everyPair(2)...)
	id := makeGroup(t, all)
	for i := range 3 {
		all[i%2].do(t, id, GroupCommand{Do: "text", Text: fmt.Sprint("m", i)})
	}
	converged(t, id, all...)
	all[0].do(t, id, GroupCommand{Do: "forget"})
	if len(all[0].texts(id)) != 0 {
		t.Fatal("not cleared")
	}
	all[0].Close()
	all[0] = groupNode(t, all[0].seed, all[0].dir)
	all[0].contacts(t, all[1])
	all[1].do(t, id, GroupCommand{Do: "text", Text: "new"})
	eventually(t, "the new one", func() bool { return len(all[0].texts(id)) > 0 })
	all[0].do(t, id, GroupCommand{Do: "text", Text: "answer"})
	eventually(t, "the answer", func() bool { return slices.Contains(all[1].texts(id), "answer") })
	time.Sleep(300 * time.Millisecond)
	if got := all[0].texts(id); !slices.Equal(got, []string{"new", "answer"}) {
		t.Fatal(got)
	}
	if got := all[1].texts(id); len(got) != 5 {
		t.Fatal("the other lost something", got)
	}
}
