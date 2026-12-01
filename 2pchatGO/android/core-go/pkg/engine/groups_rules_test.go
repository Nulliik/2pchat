package engine

import (
	"bytes"
	"errors"
	"strings"
	"testing"
	"time"

	"twopchat/core/pkg/group"
)

// Another contact who knows an invite answers for the one invited, with its own
// key.
func TestGroupAnswerOfAnother(t *testing.T) {
	all := nodes(t, 3)
	friends(t, all, everyPair(3)...)
	id, err := all[0].GroupCreate("A group", "N0", group.Info{}, false, []GroupPerson{{all[1].Fingerprint, "N1"}})
	if err != nil {
		t.Fatal(err)
	}
	eventually(t, "both are known", func() bool {
		return len(all[1].GroupInvites()) == 1 && all[0].SigningKey(all[2].Fingerprint) != nil && all[0].groupLink(all[2].Fingerprint, false) != nil
	})
	hub := all[1].hub()
	hub.mu.Lock()
	in := hub.invites[0].in
	hub.mu.Unlock()
	r := all[0].hub().get(id)
	answer := func(k group.Signer, in group.Invite) group.InviteResponse {
		a, err := group.Answer(in, k, "N1", true, nowMillis())
		if err != nil {
			t.Fatal(err)
		}
		return a
	}
	thief := group.Signer{Key: all[2].identity.Signing}
	own := in
	own.Recipient.Fingerprint = all[2].Fingerprint
	for name, a := range map[string]struct {
		from string
		a    group.InviteResponse
	}{
		"for another, own key":      {all[2].Fingerprint, answer(thief, in)},
		"for itself":                {all[2].Fingerprint, answer(thief, own)},
		"the invited, with a wrong": {all[1].Fingerprint, answer(thief, in)},
	} {
		r.mu.Lock()
		changed := r.receiveAnswer(a.from, a.a, time.Now())
		status := r.st.S.ByFingerprint(all[1].Fingerprint).Status
		r.mu.Unlock()
		if changed || status != group.Invited {
			t.Fatal(name)
		}
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if !r.receiveAnswer(all[1].Fingerprint, answer(group.Signer{Key: all[1].identity.Signing}, in), time.Now()) {
		t.Fatal("the true answer")
	}
}

// A contact signs an invite in the name of another with its own key.
func TestGroupInviteInTheNameOfAnother(t *testing.T) {
	all := nodes(t, 3)
	friends(t, all, everyPair(3)...)
	thief := all[2]
	eventually(t, "known", func() bool {
		return all[1].SigningKey(thief.Fingerprint) != nil && all[1].SigningKey(all[0].Fingerprint) != nil
	})
	invite := func(owner *node) group.Invite {
		in, err := group.Invite{ID: newGroupID(), GroupID: "g", Title: "T", Epoch: 1, Secret: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=", Cursors: map[string]int64{},
			Created: nowMillis(), RosterSize: 2, Owner: group.InviteMember{Fingerprint: owner.Fingerprint, Device: group.DeviceID(owner.Fingerprint), Name: "O"},
			Recipient: group.InviteMember{Fingerprint: all[1].Fingerprint, Device: group.DeviceID(all[1].Fingerprint), Name: "R"}}.Sign(group.Signer{Key: thief.identity.Signing})
		if err != nil {
			t.Fatal(err)
		}
		return in
	}
	all[1].mu.Lock()
	p := all[1].peers[thief.Fingerprint]
	s := p.session
	all[1].mu.Unlock()
	all[1].hub().receiveInvite(p, s, invite(all[0]))
	if len(all[1].GroupInvites()) != 0 {
		t.Fatal("an invite in the name of another is shown")
	}
	all[1].hub().receiveInvite(p, s, invite(thief))
	if len(all[1].GroupInvites()) != 1 {
		t.Fatal("its own is not")
	}
}

// Group frames wait until the peer has the introduction of this device: before
// that it drops them without a word.
func TestGroupFramesWaitForTheIntroduction(t *testing.T) {
	all := nodes(t, 2)
	friends(t, all, everyPair(2)...)
	eventually(t, "a link", func() bool { return all[0].groupLink(all[1].Fingerprint, false) != nil })
	all[0].mu.Lock()
	p := all[0].peers[all[1].Fingerprint]
	p.presented = false
	all[0].mu.Unlock()
	if all[0].groupLink(all[1].Fingerprint, false) != nil {
		t.Fatal("too early")
	}
}

// Members may ask the owner to invite; it invites only its own contacts.
func TestGroupInviteOfAStrangerIsProposed(t *testing.T) {
	all := nodes(t, 4)
	friends(t, all, [2]int{0, 1}, [2]int{0, 2}, [2]int{1, 3})
	id := makeGroup(t, all[:2])
	all[1].do(t, id, GroupCommand{Do: "invite", People: []GroupPerson{{all[3].Fingerprint, "N3"}}})
	all[1].do(t, id, GroupCommand{Do: "invite", People: []GroupPerson{{all[2].Fingerprint, "N2"}}})
	eventually(t, "the contact is invited", func() bool { return len(all[2].GroupInvites()) == 1 })
	all[0].look(id, func(s *group.State) {
		if s.ByFingerprint(all[3].Fingerprint) != nil {
			t.Error("a stranger was invited")
		}
	})
}

func TestGroupDeclineSurvivesARestart(t *testing.T) {
	all := nodes(t, 2)
	friends(t, all, everyPair(2)...)
	id, err := all[0].GroupCreate("A group", "N0", group.Info{}, false, []GroupPerson{{all[1].Fingerprint, "N1"}})
	if err != nil {
		t.Fatal(err)
	}
	eventually(t, "the invite", func() bool { return len(all[1].GroupInvites()) == 1 })
	all[0].Close()
	eventually(t, "offline", func() bool { return !all[1].online(all[0].Fingerprint) })
	if err := all[1].GroupDecline(all[1].GroupInvites()[0].ID, "N1"); err != nil {
		t.Fatal(err)
	}
	all[1].Close()
	all[1] = groupNode(t, all[1].seed, all[1].dir)
	if len(all[1].GroupInvites()) != 0 {
		t.Fatal("shown again")
	}
	all[0] = groupNode(t, all[0].seed, all[0].dir)
	friends(t, all, everyPair(2)...)
	eventually(t, "the owner knows", func() bool {
		gone := false
		all[0].look(id, func(s *group.State) { gone = s.ByFingerprint(all[1].Fingerprint).Status == group.Left })
		return gone
	})
}

// With one member ignored, or on a route that is not for the group, nothing counts.
func TestGroupFramesThatDoNotCount(t *testing.T) {
	all := nodes(t, 2)
	friends(t, all, everyPair(2)...)
	id := makeGroup(t, all)
	confirmed(t, id, all...)
	event := all[0].do(t, id, GroupCommand{Do: "text", Text: "x"})
	confirmed(t, id, all...)
	one, d1 := all[1].Fingerprint, group.DeviceID(all[1].Fingerprint)
	r := all[0].hub().get(id)
	r.mu.Lock()
	defer r.mu.Unlock()
	task := group.Task{To: d1, Type: group.TaskEvent, ID: event}
	_ = r.st.Stage(group.Tx{Add: []group.Task{task}})
	ack := groupFrame{one, group.StoreAck{GroupID: id, EventID: event, Recipient: d1}}
	there := func() bool { _, ok := r.st.Tasks[task.Key()]; return ok }
	now := time.Now()
	r.refused[d1] = &refusals{until: now.Add(time.Minute)}
	r.receive(ack, now)
	if !there() {
		t.Error("one who is ignored was heard")
	}
	delete(r.refused, d1)
	r.st.S.Info.TorOnly = true
	r.receive(ack, now)
	if !there() {
		t.Error("a group that is for Tor only listens on Direct")
	}
	r.st.S.Info.TorOnly = false
	r.receive(ack, now)
	if there() {
		t.Error("the confirmation was not taken")
	}
}

// Large events come in several answers, each of a size that passes.
func TestGroupLargeEvents(t *testing.T) {
	all := nodes(t, 3)
	friends(t, all, [2]int{0, 1}, [2]int{0, 2})
	id := makeGroup(t, all)
	all[2].Close()
	big := strings.Repeat("я", 60_000)
	for range 12 {
		all[1].do(t, id, GroupCommand{Do: "text", Text: big})
	}
	eventually(t, "the owner has them", func() bool { return len(all[0].texts(id)) == 12 })
	r := all[0].hub().get(id)
	r.mu.Lock()
	cursors := map[string]int64{group.DeviceID(all[1].Fingerprint): 0}
	fields := r.answerSync(group.SyncRequest{ID: "q", GroupID: id, Device: group.DeviceID(all[2].Fingerprint), Cursors: cursors}, group.DeviceID(all[2].Fingerprint), time.Now())
	r.mu.Unlock()
	batch, err := group.ParseSyncBatch(fields)
	if err != nil || !batch.More || len(batch.Events) == 0 || group.Size(fields) > group.MaxSend {
		t.Fatal(err, batch.More, len(batch.Events), group.Size(fields))
	}
	all[2] = groupNode(t, all[2].seed, all[2].dir)
	all[2].contacts(t, all[0])
	eventually(t, "all came", func() bool { return len(all[2].texts(id)) == 12 })
	if all[2].texts(id)[3] != big {
		t.Fatal("changed on the way")
	}
}

func TestGroupBlocksOfTheWrongOne(t *testing.T) {
	all := nodes(t, 2)
	friends(t, all, everyPair(2)...)
	id := makeGroup(t, all)
	r := all[0].hub().get(id)
	one := all[1].Fingerprint
	data := []byte("sixteen bytes!!!+")
	cid := strings.Repeat("ab", 32)
	block := group.AttachmentBlock{ID: "q", GroupID: id, Device: group.DeviceID(one), CID: cid, Data: data}
	r.mu.Lock()
	r.files.asked["q"] = &blockRequest{one, "event", []string{cid, strings.Repeat("cd", 32)}, time.Now().Add(time.Minute), time.Minute}
	r.mu.Unlock()
	other := block
	other.CID = strings.Repeat("ef", 32)
	named := block
	named.Device = group.DeviceID(all[0].Fingerprint)
	for name, try := range map[string]struct {
		from string
		b    group.AttachmentBlock
	}{"from another": {"stranger", block}, "another block": {one, other}, "another sender": {one, named}} {
		r.mu.Lock()
		if r.files.receive(try.from, try.b) {
			t.Error(name)
		}
		r.mu.Unlock()
		if name != "another sender" && r.files.expects(try.from, try.b) {
			t.Error(name, "is expected")
		}
	}
	if !r.files.expects(one, block) {
		t.Error("the true one is not")
	}
}

func TestGroupsOpenBeforeRoutes(t *testing.T) {
	n := startNode(t, newSeed(t), t.TempDir())
	if err := n.OpenGroups(testRoot); !errors.Is(err, ErrGroups) {
		t.Fatal(err)
	}
	if err := n.OpenGroups(bytes.Repeat([]byte{1}, 31)); err == nil {
		t.Fatal("a short key")
	}
}
