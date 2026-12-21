package engine

import (
	"context"
	"encoding/json"
	"fmt"
	"maps"
	"net"
	"slices"
	"strconv"
	"testing"
	"time"

	"twopchat/core/pkg/group"
	"twopchat/core/pkg/protocol"
)

// kotlinMember takes part in a group over the network core of the Kotlin client,
// with the capabilities and the frames of that client. It names its signing key in
// the invite or in the answer to one, as Kotlin does, and nowhere else.
type kotlinMember struct {
	*kotlinPeer
	t    *testing.T
	s    *group.State
	k    group.Signer
	seen map[string]int
}

func startKotlinMember(t *testing.T) *kotlinMember {
	k := startKotlin(t, protocol.AndroidCapabilities())
	return &kotlinMember{kotlinPeer: k, t: t, k: group.Signer{Key: k.id.Signing}, seen: map[string]int{}}
}

func (m *kotlinMember) apply(changes ...group.Change) {
	m.t.Helper()
	for _, c := range changes {
		if m.s == nil {
			s, err := group.Open([]group.Change{c})
			if err != nil {
				m.t.Fatal(err)
			}
			m.s = s
		} else if err := m.s.Apply(c); err != nil {
			m.t.Fatal(err)
		}
	}
}

// act sends frames made by an action.
func (m *kotlinMember) act(to string) func(group.Event, []group.Change, error) group.Event {
	return func(e group.Event, changes []group.Change, err error) group.Event {
		m.t.Helper()
		if err != nil {
			m.t.Fatal(err)
		}
		m.apply(changes...)
		if to != "" {
			m.send(m.t, to, e.Fields())
		}
		return e
	}
}

// work handles frames until ok.
func (m *kotlinMember) work(what string, ok func() bool) {
	m.t.Helper()
	deadline := time.After(20 * time.Second)
	for !ok() {
		select {
		case f := <-m.received:
			frame, err := group.Parse(f)
			if err != nil {
				continue
			}
			m.seen[fmt.Sprint(f["type"])]++
			m.handle(frame)
		case <-time.After(20 * time.Millisecond):
		case <-deadline:
			m.t.Fatalf("%s: not in time; seen %v", what, m.seen)
		}
	}
}

func (m *kotlinMember) handle(frame group.Frame) {
	if m.s == nil {
		return
	}
	now := nowMillis()
	from := ""
	for d := range m.s.People {
		if d != m.s.Local {
			from = d
		}
	}
	to := ""
	if p := m.s.People[from]; p != nil {
		to = p.Fingerprint
	}
	switch f := frame.(type) {
	case group.Event:
		out, changes, _ := m.s.Receive(f, from, now)
		m.apply(changes...)
		if out.Stored {
			m.send(m.t, to, group.StoreAck{GroupID: m.s.ID, EventID: f.ID, Recipient: m.s.Local, Received: now}.Fields())
		}
		for _, h := range m.s.Ready() {
			_, changes, _ := m.s.Retry(h, now)
			m.apply(changes...)
		}
	case group.KeyPackage:
		_, changes, _ := m.s.ReceiveKey(f, from)
		m.apply(changes...)
	case group.RosterPage:
		_, changes, _ := m.s.ReceivePage(f, from, now)
		m.apply(changes...)
	case group.SyncRequest:
		batch := group.SyncBatch{ID: f.ID, GroupID: f.GroupID}
		for _, d := range slices.Sorted(maps.Keys(f.Cursors)) {
			events, _ := m.s.Since(d, f.Cursors[d], m.s.People[f.Device], 100)
			batch.Events = append(batch.Events, events...)
		}
		m.send(m.t, to, batch.Fields())
	case group.InviteResponse:
		changes, err := m.s.Admit(m.k, f, now)
		if err != nil {
			m.t.Error(err)
			return
		}
		m.apply(changes...)
		if len(changes) == 0 {
			return
		}
		m.send(m.t, to, m.s.Entries[m.s.Head].Event.Fields())
		m.giveKey(to)
		pages, err := m.s.MakeRoster(m.k, f.Device, now)
		if err != nil {
			m.t.Error(err)
		}
		for _, p := range pages {
			m.send(m.t, to, p.Fields())
		}
	case group.SyncBatch:
		for _, e := range f.Events {
			_, changes, _ := m.s.Receive(e, from, now)
			m.apply(changes...)
		}
	}
}

func (m *kotlinMember) giveKey(to string) {
	m.t.Helper()
	k, err := m.s.MakeKey(m.k, group.DeviceID(to), m.s.Epoch, nowMillis())
	if err != nil {
		m.t.Fatal(err)
	}
	m.send(m.t, to, k.Fields())
}

func (m *kotlinMember) has(text string) bool {
	if m.s == nil {
		return false
	}
	return slices.ContainsFunc(m.s.Order, func(id string) bool { return m.s.Content(id)["text"] == text })
}

func groupsWithKotlin(t *testing.T, engineDials bool) (*kotlinMember, *node) {
	m, e := startKotlinMember(t), groupNode(t, newSeed(t), t.TempDir())
	if err := e.SetContacts([]Contact{{Fingerprint: m.fingerprint, Route: Direct}}); err != nil {
		t.Fatal(err)
	}
	if engineDials {
		if err := e.Connect(context.Background(), m.fingerprint, Direct, net.JoinHostPort("127.0.0.1", strconv.Itoa(m.port))); err != nil {
			t.Fatal(err)
		}
	} else if _, err := m.ConnectPeer(e.endpoint(), e.Fingerprint); err != nil {
		t.Fatal(err)
	}
	e.expect(t, "online", presence(m.fingerprint, StateOnline))
	eventually(t, "negotiated", func() bool { return e.groupLink(m.fingerprint, false) != nil })
	return m, e
}

func TestGroupFramesWithKotlinCore(t *testing.T) {
	for _, engineDials := range []bool{true, false} {
		t.Run(fmt.Sprintf("engine owns, dials %v", engineDials), func(t *testing.T) {
			m, e := groupsWithKotlin(t, engineDials)
			id, err := e.GroupCreate("A group", "Flutter", group.Info{About: "about"}, false, []GroupPerson{{m.fingerprint, "Kotlin"}})
			if err != nil {
				t.Fatal(err)
			}
			var in group.Invite
			raw := m.expect(t, "invite", typed(group.TypeInvite))
			if in, err = group.ParseInvite(raw); err != nil || in.Verify(decodeSigningKey(in.Owner.SigningKey)) != nil {
				t.Fatal(err)
			}
			answer, join, err := group.Join(nil, in, m.k, "Kotlin", nowMillis())
			if err != nil {
				t.Fatal(err)
			}
			m.apply(join)
			m.send(t, e.Fingerprint, answer.Fields())
			m.work("Kotlin is a member with the secret", func() bool { return m.s.IsMember() && m.s.Keys[m.s.Epoch].Head != "" })
			both(t, m, e, id)
		})
		t.Run(fmt.Sprintf("Kotlin owns, engine dials %v", engineDials), func(t *testing.T) {
			m, e := groupsWithKotlin(t, engineDials)
			const id = "group-of-kotlin"
			m.apply(group.NewGroup(id, m.fingerprint, "Kotlin", group.Info{Title: "Kotlin's"}, m.k))
			m.act("")(m.s.Invite(m.k, e.Fingerprint, "Flutter", "", nowMillis()))
			in, changes, err := m.s.MakeInvite(m.k, group.DeviceID(e.Fingerprint), nowMillis())
			if err != nil {
				t.Fatal(err)
			}
			m.apply(changes...)
			// Before it names its key no one may invite in its name.
			eventually(t, "the Kotlin core has negotiated too", func() bool {
				raw, _ := json.Marshal(in.Fields())
				_, err := m.SendMessage(e.Fingerprint, string(raw))
				return err == nil
			})
			e.accepts(t, "Flutter")
			m.work("the engine is a member", func() bool { return e.member(id) })
			both(t, m, e, id)
		})
	}
}

func both(t *testing.T, m *kotlinMember, e *node, id string) {
	t.Helper()
	first := e.do(t, id, GroupCommand{Do: "text", Text: "from Flutter"})
	m.work("the message from Flutter", func() bool { return m.has("from Flutter") })
	k := m.act(e.Fingerprint)
	reply := k(m.s.Text(m.k, "from Kotlin", first, nowMillis()))
	m.work("the answer", func() bool { return slices.Contains(e.texts(id), "from Kotlin") })
	e.do(t, id, GroupCommand{Do: "react", Event: reply.ID, Text: "+", On: true})
	e.do(t, id, GroupCommand{Do: "edit", Event: first, Text: "edited"})
	e.do(t, id, GroupCommand{Do: "poll", Text: "which?", Options: []string{"a", "b"}})
	m.work("all of it", func() bool {
		r := e.hub().get(id)
		r.mu.Lock()
		defer r.mu.Unlock()
		return len(r.st.Tasks) == 0
	})
	// What Kotlin wrote while it was away comes with the next request.
	e.mu.Lock()
	p := e.peers[m.fingerprint]
	ended := p.session
	e.endLocked(p)
	e.mu.Unlock()
	// It ends a little later; until then it would pass for the new one.
	eventually(t, "disconnected", func() bool {
		e.mu.Lock()
		defer e.mu.Unlock()
		return p.session != ended
	})
	m.act("")(m.s.Text(m.k, "meanwhile", "", nowMillis()))
	gone := m.act("")(m.s.Erase(m.k, reply.ID, nowMillis()))
	if gone.Target != reply.ID {
		t.Fatal("deletion")
	}
	eventually(t, "connected again", func() bool {
		if e.groupLink(m.fingerprint, false) != nil {
			return true
		}
		_, _ = m.ConnectPeer(e.endpoint(), e.Fingerprint)
		return false
	})
	m.work("the engine asks for it", func() bool {
		buried := false
		e.look(id, func(s *group.State) { buried = s.Entries[reply.ID].Buried })
		return buried && slices.Contains(e.texts(id), "meanwhile")
	})
	for kind, n := range m.seen {
		if n > 60 {
			t.Errorf("%d frames %s", n, kind)
		}
	}
	raw, _ := json.Marshal(m.seen)
	t.Logf("%s", raw)
}
