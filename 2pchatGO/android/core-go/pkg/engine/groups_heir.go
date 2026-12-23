package engine

import (
	"time"

	"twopchat/core/pkg/group"
)

const (
	heirEvery   = 24 * time.Hour
	informedFor = time.Hour
)

// GroupHeir is the successor of the owner.
type GroupHeir struct {
	Fingerprint string `json:"fingerprint"`
	Name        string `json:"name"`
	Me          bool   `json:"me,omitempty"`
	Days        int64  `json:"days"`
	From        int64  `json:"from"` // when the group may be claimed
	// Ready: this device may claim it now.
	Ready bool `json:"ready,omitempty"`
}

func (r *groupRun) heir(now time.Time) *GroupHeir {
	s := r.st.S
	t, ok := s.Successor()
	if !ok || !s.IsMember() || s.Frozen != nil {
		return nil
	}
	days, from := s.Silence()
	me := t.NewDevice == s.Local
	return &GroupHeir{Fingerprint: t.NewFingerprint, Name: r.name(t.NewDevice), Me: me, Days: days, From: from,
		Ready: me && now.UnixMilli() >= from && r.informed(now)}
}

// informed reports whether this device knows what the others do: who was away
// itself would take the owner for lost. With nobody else there is no one to ask.
func (r *groupRun) informed(now time.Time) bool {
	return now.Sub(r.synced) < informedFor || len(r.st.S.Participants()) <= 2
}

// returns finds out whether this owner was away for so long that the successor may
// have taken over. Callers hold r.mu, or are the only ones to know r.
func (r *groupRun) returns(now time.Time) {
	s := r.st.S
	if named, at, _ := s.HeirNamed(); !named || now.UnixMilli()-at < group.MinSilence*heirEvery.Milliseconds() {
		return
	}
	if _, from := s.Silence(); from > 0 && s.IsOwner() && now.UnixMilli() >= from {
		s.Returning = true
	}
}

// tellHeir repeats who the successor is: once a day, for those who came later, and
// when the successor is gone. An owner who returns first asks the others. Callers
// hold r.mu.
func (r *groupRun) tellHeir(now time.Time) bool {
	s := r.st.S
	named, at, epoch := s.HeirNamed()
	if !named || !s.IsOwner() || s.Returning || s.Frozen != nil || s.Keys[s.Epoch].Secret == nil {
		return false
	}
	_, there := s.Successor()
	if there && now.UnixMilli()-at < heirEvery.Milliseconds() && !s.JoinedAfter(epoch) {
		return false
	}
	_, changes, err := s.RepeatHeir(r.g.signer, now.UnixMilli())
	return err == nil && r.stage(changes, "", false, now) == nil
}
