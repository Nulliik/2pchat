package group

import (
	"errors"
	"slices"
	"testing"
)

func TestPollVoteCannotBeChanged(t *testing.T) {
	all := newGroup(t, 3)
	owner, b, c := all[0], all[1], all[2]
	poll := owner.do(owner.s.MakePoll(owner.Signer, "?", []string{"a", "b"}, false, owner.now))
	owner.tell(poll, b, c)
	vote := b.do(b.s.Vote(b.Signer, poll.ID, 0, b.now))
	b.tell(vote, owner, c)
	if _, _, err := b.s.Vote(b.Signer, poll.ID, 1, b.now+1); !errors.Is(err, ErrDenied) {
		t.Fatalf("the vote was changed: %v", err)
	}
	// Another client can sign a second vote; others ignore it.
	revote := b.forge(PollVote, Fields{"option_id": int64(1)}, poll.ID, nil)
	if _, err := c.take(revote, b); err != nil {
		t.Fatal(err)
	}
	if c.s.Entries[revote.ID].Verdict != Skipped {
		t.Fatalf("the second vote was accepted: %s", c.s.Entries[revote.ID].Verdict)
	}
	for _, p := range all {
		_, options, _, ok := p.s.PollOf(poll.ID)
		if !ok || len(options) != 2 || !slices.Equal(options[0].By, []string{b.device()}) || len(options[1].By) != 0 {
			t.Fatalf("%s: %+v", p.name, options)
		}
	}
}

func TestPollKeepsFirstVoteInAnyOrder(t *testing.T) {
	all := newGroup(t, 3)
	owner, b, c := all[0], all[1], all[2]
	poll := owner.do(owner.s.MakePoll(owner.Signer, "?", []string{"a", "b"}, false, owner.now))
	owner.tell(poll, b, c)
	first := b.do(b.s.Vote(b.Signer, poll.ID, 0, b.now))
	second := b.forge(PollVote, Fields{"option_id": int64(1)}, poll.ID, nil)
	if _, err := c.take(second, b); err != nil {
		t.Fatal(err)
	}
	if _, err := c.take(first, b); err != nil {
		t.Fatal(err)
	}
	if _, err := owner.take(second, b); err != nil {
		t.Fatal(err)
	}
	if _, err := owner.take(first, b); err != nil {
		t.Fatal(err)
	}
	for _, p := range []*peer{owner, b, c} {
		_, options, _, ok := p.s.PollOf(poll.ID)
		if !ok || len(options) != 2 || !slices.Equal(options[0].By, []string{b.device()}) || len(options[1].By) != 0 {
			t.Fatalf("%s: %+v", p.name, options)
		}
	}
}
