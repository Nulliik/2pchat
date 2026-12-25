package engine

import (
	"errors"
	"testing"

	"twopchat/core/pkg/group"
)

func TestSuccessorIsKnownToAll(t *testing.T) {
	all := nodes(t, 3)
	friends(t, all, everyPair(3)...)
	id := makeGroup(t, all)
	all[0].do(t, id, GroupCommand{Do: "successor", Peer: all[1].Fingerprint, Days: 7})
	seen := func(want string) {
		t.Helper()
		eventually(t, "the successor is known", func() bool {
			for i, n := range all {
				d, err := n.GroupInfo(id)
				if err != nil || (d.Successor == nil) != (want == "") {
					return false
				}
				if h := d.Successor; h != nil && (h.Fingerprint != want || h.Me != (i == 1) || h.Days != 7 || h.Ready) {
					return false
				}
			}
			return true
		})
	}
	seen(all[1].Fingerprint)
	if _, err := all[1].GroupDo(id, GroupCommand{Do: "claim"}); !errors.Is(err, group.ErrDenied) && !errors.Is(err, group.ErrNoKey) {
		t.Fatal(err)
	}
	all[0].do(t, id, GroupCommand{Do: "successor"})
	seen("")
	// One who leaves is no successor.
	all[0].do(t, id, GroupCommand{Do: "successor", Peer: all[2].Fingerprint, Days: 30})
	all[0].do(t, id, GroupCommand{Do: "remove", Peer: all[2].Fingerprint})
	eventually(t, "it is taken back", func() bool {
		named := true
		all[1].look(id, func(s *group.State) { named, _, _ = s.HeirNamed() })
		return !named
	})
}

func TestAnonymousPollHidesVoters(t *testing.T) {
	all := nodes(t, 2)
	friends(t, all, everyPair(2)...)
	id := makeGroup(t, all)
	poll := all[0].do(t, id, GroupCommand{Do: "poll", Text: "?", Options: []string{"a", "b"}, On: true})
	eventually(t, "the vote", func() bool {
		_, err := all[1].GroupDo(id, GroupCommand{Do: "vote", Event: poll, Option: 1})
		return err == nil
	})
	eventually(t, "the count", func() bool {
		posts, _, err := all[0].GroupMessages(id, "", 10)
		if err != nil || len(posts) != 1 {
			t.Fatal(err, len(posts))
		}
		o := posts[0].Options[1]
		if !posts[0].Anonymous || len(o.By) != 0 {
			t.Fatal("voters are shown")
		}
		return o.Votes == 1 && !o.Mine
	})
}
