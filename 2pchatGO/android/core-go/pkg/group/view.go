package group

import (
	"cmp"
	"maps"
	"slices"
	"strings"
)

// What follows makes messages out of the log, for the application.

// Text of a message, as the latest edit left it.
type Text struct {
	Text   string
	Edited bool
	// EditedBy is set when someone other than the author changed it.
	EditedBy string // device
}

// Reaction to a message.
type Reaction struct {
	Emoji string
	By    []string // devices
}

// Option of a poll.
type Option struct {
	Text string
	By   []string // devices
}

// onTarget calls see with the accepted events for a target, the oldest first.
func (s *State) onTarget(target string, see func(Event, Fields)) {
	ids := s.targets[target]
	if len(ids) == 0 {
		return
	}
	events := make([]*Entry, 0, len(ids))
	for _, id := range ids {
		if e := s.Entries[id]; e != nil && e.Verdict == Accepted {
			events = append(events, e)
		}
	}
	slices.SortFunc(events, func(a, b *Entry) int { return a.Event.Compare(b.Event) })
	for _, e := range events {
		see(e.Event, s.Content(e.Event.ID))
	}
}

// TextOf returns the text of a message as it is now.
func (s *State) TextOf(id string) Text {
	e := s.Entries[id]
	if e == nil {
		return Text{}
	}
	var t Text
	t.Text, _ = s.Content(id)["text"].(string)
	s.onTarget(id, func(edit Event, f Fields) {
		text, ok := f["text"].(string)
		if edit.Kind != Edit || !ok {
			return
		}
		t = Text{Text: strings.TrimSpace(text), Edited: true}
		if edit.Device != e.Event.Device {
			t.EditedBy = edit.Device
		}
	})
	return t
}

// Reactions to a message.
func (s *State) Reactions(id string) []Reaction {
	by := map[string]map[string]bool{}
	s.onTarget(id, func(e Event, f Fields) {
		emoji, _ := f["emoji"].(string)
		switch e.Kind {
		case ReactionAdd:
			if by[emoji] == nil {
				by[emoji] = map[string]bool{}
			}
			by[emoji][e.Device] = true
		case ReactionRemove:
			delete(by[emoji], e.Device)
		}
	})
	var out []Reaction
	for emoji, devices := range by {
		if len(devices) > 0 {
			out = append(out, Reaction{emoji, slices.Sorted(maps.Keys(devices))})
		}
	}
	slices.SortFunc(out, func(a, b Reaction) int {
		return cmp.Or(cmp.Compare(len(b.By), len(a.By)), strings.Compare(a.Emoji, b.Emoji))
	})
	return out
}

// PollOf returns the question of a poll and the votes, one of each member.
// A member's first vote stands; later ones do not change it.
func (s *State) PollOf(id string) (question string, options []Option, anonymous, ok bool) {
	f := s.Content(id)
	question, texts, ok := parsePoll(f)
	if !ok {
		return "", nil, false, false
	}
	anonymous, _ = f["anonymous"].(bool)
	type vote struct{ option, sequence int64 }
	votes := map[string]vote{}
	s.onTarget(id, func(e Event, f Fields) {
		n, whole := whole(f["option_id"])
		if e.Kind != PollVote || !whole || n < 0 || n >= int64(len(texts)) {
			return
		}
		if was, ok := votes[e.Device]; !ok || e.Sequence < was.sequence {
			votes[e.Device] = vote{n, e.Sequence}
		}
	})
	for i, text := range texts {
		o := Option{Text: text}
		for _, d := range slices.Sorted(maps.Keys(votes)) {
			if votes[d].option == int64(i) {
				o.By = append(o.By, d)
			}
		}
		options = append(options, o)
	}
	return question, options, anonymous, true
}

// votedBy reports whether device has an accepted vote for poll with a lower
// sequence than before.
func (s *State) votedBy(poll, device string, before int64) bool {
	for _, id := range s.targets[poll] {
		e := s.Entries[id]
		if e != nil && e.Verdict == Accepted && e.Event.Kind == PollVote &&
			e.Event.Device == device && e.Event.Sequence < before {
			return true
		}
	}
	return false
}

// Reads returns for every member the last message it said to have read.
func (s *State) Reads() map[string]string { return s.reads }

// noteRead keeps the furthest message that a member has read. Callers know that
// the receipt is accepted.
func (s *State) noteRead(e Event) {
	target, was := s.Entries[e.Target], s.Entries[s.reads[e.Device]]
	if target != nil && (was == nil || was.Event.Compare(target.Event) < 0) {
		s.reads[e.Device] = e.Target
	}
}

// noteOnion keeps the last event by which a member named its address, or took it
// back. Kotlin takes no notice of such events.
func (s *State) noteOnion(e Event) {
	address, ok := s.Content(e.ID)["onion"].(string)
	if !ok {
		return
	}
	// The address itself is kept: clearing the history must not end the connection.
	note := OnionNote{address, e.Epoch, e.Clock, e.Sequence}
	if was, ok := s.onions[e.Device]; !ok || was.Clock.Compare(note.Clock) < 0 || was.Clock == note.Clock && was.Sequence < note.Sequence {
		s.onions[e.Device] = note
	}
}

// OnionNote is the address that a member named last.
type OnionNote struct {
	Address  string
	Epoch    int64
	Clock    Clock
	Sequence int64
}

// OnionNote returns the address that a member named in its present membership, or
// nothing, and the epoch in which it did.
func (s *State) OnionNote(device string) (string, int64) {
	note, ok := s.onions[device]
	if p := s.People[device]; !ok || p == nil || note.Epoch < p.joined() {
		return "", 0
	}
	return note.Address, note.Epoch
}

// Onion returns the address that a member named.
func (s *State) Onion(device string) string {
	address, _ := s.OnionNote(device)
	return address
}

// JoinedAfter reports whether someone became a member after an epoch.
func (s *State) JoinedAfter(epoch int64) bool {
	for _, d := range s.Participants() {
		if d != s.Local && s.People[d].joined() > epoch {
			return true
		}
	}
	return false
}

// LogEntry is a change of the group itself.
type LogEntry struct {
	Event  Event
	Device string // whom it concerns, or empty
	Status Status
	Role   Role
	Title  string
	Rights Permission
}

// Log returns the last changes of the group, the newest first.
func (s *State) Log(limit int) []LogEntry {
	var out []LogEntry
	for id := s.Head; id != "" && len(out) < limit; id = s.heads[id] {
		e := s.Entries[id]
		if e == nil {
			break
		}
		c, err := parseControl(e.Event.Kind, s.Content(id))
		if err != nil {
			continue
		}
		out = append(out, LogEntry{Event: e.Event, Device: c.device, Status: c.status, Role: c.role, Title: c.info.Title, Rights: c.permissions})
	}
	return out
}

// CanEdit reports whether this device may change a message.
func (s *State) CanEdit(id string) bool {
	e, me := s.Entries[id], s.Me()
	return e != nil && me != nil && e.Event.Device == s.Local && !e.Buried && e.Event.Kind != Poll && me.may(EditOwn) && s.Frozen == nil
}

// CanDelete reports whether this device may delete a message for everyone.
func (s *State) CanDelete(id string) bool {
	e, me := s.Entries[id], s.Me()
	if e == nil || me == nil || e.Buried || s.Frozen != nil {
		return false
	}
	if e.Event.Device == s.Local {
		return me.may(DeleteOwn)
	}
	return me.may(DeleteAny)
}

// CanPost reports whether this device may write now.
func (s *State) CanPost(need Permission) bool {
	me := s.Me()
	return me != nil && s.Frozen == nil && me.may(need) && (!s.Info.AdminsOnly || me.Role == Owner || me.Role == Administrator)
}

// CanAct reports whether this device has a right.
func (s *State) CanAct(need Permission) bool {
	me := s.Me()
	return me != nil && s.Frozen == nil && me.may(need)
}
