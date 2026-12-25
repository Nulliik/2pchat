package group

import (
	"iter"
	"maps"
	"slices"
)

// Snapshot is a state without its events.
type Snapshot struct {
	ID, Local, Owner, Head     string
	Info                       Info
	Epoch, Cleared, NextOwn    int64
	LastOwn, Responded, Pinned string
	People                     map[string]*Person
	Lineage                    []Fields
	Keys                       map[int64]EpochKey
	Issued                     map[string]Issued
	Frozen                     string
	FrozenEvents               []Fields
	Clock                      Clock
	Executed                   map[string]bool
	Bases                      map[string]int64
	Heads                      map[string]string
	Children                   map[string]string
	Onions                     map[string]OnionNote `json:",omitempty"`
	Begun                      map[int64]string     `json:",omitempty"`
	Heirs                      Heirs
}

// Filled is an entry of a snapshot.
type Filled struct {
	Event             Fields
	Verdict           Verdict
	Grave             bool
	Buried, Forgotten bool
}

func (s *State) snapshot() *Snapshot {
	c := &Snapshot{
		ID: s.ID, Local: s.Local, Owner: s.Owner, Head: s.Head, Info: s.Info, Epoch: s.Epoch, Cleared: s.Cleared, NextOwn: s.NextOwn,
		LastOwn: s.LastOwn, Responded: s.Responded, Pinned: s.Pinned, People: s.People, Keys: s.Keys, Issued: s.Issued, Clock: s.Clock,
		Executed: s.Executed, Bases: map[string]int64{}, Heads: s.heads, Children: s.children,
		Onions: s.onions, Begun: s.begun, Heirs: s.heirs,
	}
	for _, t := range s.Lineage {
		c.Lineage = append(c.Lineage, t.Fields())
	}
	if s.Frozen != nil {
		c.Frozen = s.Frozen.Reason
		for _, e := range s.Frozen.Events {
			c.FrozenEvents = append(c.FrozenEvents, e.Fields())
		}
	}
	for d, a := range s.authors {
		c.Bases[d] = a.base
	}
	return c
}

// contents returns the changes that bring the rest of a state after its snapshot.
func (s *State) contents() iter.Seq[[]Change] {
	return func(yield func([]Change) bool) {
		// In the order of time, so that each is added at the end.
		entries := slices.SortedFunc(maps.Values(s.Entries), func(a, b *Entry) int { return a.Event.Compare(b.Event) })
		for _, e := range entries {
			if !yield([]Change{{Fill: &Filled{e.Event.Fields(), e.Verdict, e.Grave, e.Buried, e.Forgotten}}}) {
				return
			}
		}
		for id, e := range s.Held {
			if !yield([]Change{{Hold: &Hold{e.Fields(), s.heldVia[id]}}}) {
				return
			}
		}
		for _, p := range s.Pages {
			if !yield([]Change{{Page: p.Fields()}}) {
				return
			}
		}
	}
}

func (s *State) restore(c Snapshot) error {
	*s = *newState()
	s.ID, s.Local, s.Owner, s.Head, s.Info, s.Epoch, s.Cleared, s.NextOwn = c.ID, c.Local, c.Owner, c.Head, c.Info, c.Epoch, c.Cleared, c.NextOwn
	s.LastOwn, s.Responded, s.Pinned, s.Clock = c.LastOwn, c.Responded, c.Pinned, c.Clock
	maps.Copy(s.People, c.People)
	maps.Copy(s.Keys, c.Keys)
	maps.Copy(s.Issued, c.Issued)
	maps.Copy(s.Executed, c.Executed)
	maps.Copy(s.heads, c.Heads)
	maps.Copy(s.children, c.Children)
	maps.Copy(s.onions, c.Onions)
	maps.Copy(s.begun, c.Begun)
	s.heirs = c.Heirs
	if c.Begun == nil { // of an earlier version
		for epoch, k := range s.Keys {
			s.begun[epoch] = k.Head
		}
	}
	for _, f := range c.Lineage {
		t, err := ParseTransition(f)
		if err != nil {
			return err
		}
		s.Lineage = append(s.Lineage, t)
	}
	if c.Frozen != "" {
		s.Frozen = &Frozen{Reason: c.Frozen}
		for _, f := range c.FrozenEvents {
			e, err := ParseEvent(f)
			if err != nil {
				return err
			}
			s.Frozen.Events = append(s.Frozen.Events, e)
		}
	}
	for d, n := range c.Bases {
		s.author(d).raise(n)
	}
	return nil
}

func (s *State) fill(c Filled) error {
	e, err := ParseEvent(c.Event)
	if err != nil {
		return err
	}
	if s.Entries[e.ID] != nil {
		return ErrFrame
	}
	if e.Tombstone {
		e.Fingerprint, _ = c.Event["author_fingerprint"].(string)
		e.SigningKey, _ = c.Event["author_signing_key"].(string)
	}
	s.Entries[e.ID] = &Entry{Event: e, Verdict: c.Verdict, Grave: c.Grave, Buried: c.Buried, Forgotten: c.Forgotten}
	s.author(e.Device).add(e.Sequence, e.ID)
	if c.Verdict != Accepted || c.Forgotten || e.Kind.Control() {
		return nil
	}
	if e.Target != "" {
		s.targets[e.Target] = append(s.targets[e.Target], e.ID)
	}
	switch e.Kind {
	case ReadReceipt:
		s.noteRead(e)
	case System:
		s.noteOnion(e)
	}
	if e.Kind.Timeline() {
		i, _ := slices.BinarySearchFunc(s.Order, e, func(id string, e Event) int { return s.Entries[id].Event.Compare(e) })
		s.Order = slices.Insert(s.Order, i, e.ID)
	}
	return nil
}
