package engine

import (
	"math/rand/v2"
	"time"

	"twopchat/core/pkg/group"
)

// Often only one member knows all the others, for example the owner. What comes to
// it from one must reach the rest, and nobody knows who else is told by whom. So
// everyone who hears something first waits a moment, drops from its list who has
// shown meanwhile to have it, and tells the others: by the event itself, or, where
// that would be much, by a request that shows how far the log goes here. Whoever
// sees there more than it has asks for it.

const (
	relayWait  = 2 * time.Second
	relayLarge = 6 * time.Second // in a large group
	relaySize  = 64 << 10        // of an event that is passed on as it is
	maxFresh   = 1000
)

type freshEvent struct {
	event group.Event
	due   time.Time
	knows map[string]bool // devices that have it
}

type freshEvents map[string]freshEvent

func (f freshEvents) knows(id, device string) {
	if e, ok := f[id]; ok {
		e.knows[device] = true
	}
}

func (r *groupRun) relayDelay() time.Duration {
	wait := min(relayWait, 5*r.g.e.cfg.Tick)
	if len(r.st.S.Participants()) > smallGroup {
		wait = min(relayLarge, 10*r.g.e.cfg.Tick)
	}
	return wait/4 + time.Duration(rand.Int64N(int64(wait)))
}

// compare learns from the cursors of a member what it has, and asks for what is
// missing here.
func (r *groupRun) compare(cursors map[string]int64, from string) {
	s := r.st.S
	for _, f := range r.fresh {
		if cursors[f.event.Device] >= f.event.Sequence {
			f.knows[from] = true
		}
	}
	mine := s.Cursors()
	for device, n := range cursors {
		if have, known := mine[device]; known && n > have {
			r.wantSync(s.People[from].Fingerprint)
			return
		}
	}
}

// passOn tells members of what came here first. Callers hold r.mu.
func (r *groupRun) passOn(now time.Time) {
	if len(r.fresh) == 0 {
		return
	}
	s := r.st.S
	participants := s.Participants()
	small := len(participants) <= smallGroup
	notices := map[string]map[string]int64{} // by device: authors and how far
	cursors := s.Cursors()
	for id, f := range r.fresh {
		if now.Before(f.due) && len(r.fresh) <= maxFresh {
			continue
		}
		delete(r.fresh, id)
		entry := s.Entries[id]
		if entry == nil || entry.Buried || entry.Forgotten || !s.IsMember() {
			continue
		}
		fields := entry.Event.Fields()
		whole := small && group.Size(fields) <= relaySize
		for _, d := range participants {
			p := s.People[d]
			if d == s.Local || f.knows[d] || !p.In(f.event.Epoch) || r.link(p.Fingerprint) == nil {
				continue
			}
			if whole {
				r.reply(p.Fingerprint, fields, nil)
				continue
			}
			if notices[d] == nil {
				notices[d] = map[string]int64{}
			}
			notices[d][f.event.Device] = cursors[f.event.Device]
		}
	}
	for d, authors := range notices {
		q, err := group.SyncRequest{ID: newGroupID(), GroupID: r.id, Device: s.Local, Cursors: authors, Created: now.UnixMilli()}.Sign(r.g.signer)
		if err == nil {
			r.reply(s.People[d].Fingerprint, q.Fields(), nil)
		}
	}
}
