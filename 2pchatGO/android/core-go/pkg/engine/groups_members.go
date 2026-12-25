package engine

import (
	"maps"
	"math/rand/v2"
	"slices"
	"time"

	"twopchat/core/pkg/group"
	"twopchat/core/pkg/preview"
)

// Members who are no contacts of each other connect only if both chose so in that
// group, and only over Tor; see members.go. Who chose it names the onion address
// of the device in an event of the group. Nothing of it reaches the book of
// contacts, and nothing about a member of one group passes for another group in
// which one of the two chose otherwise.

const (
	maxMemberLinks  = 16 // outgoing, of this device
	memberAddress   = time.Hour
	onionPause      = 30 * time.Second
	membersEvery    = 2 * time.Second
	onionMinimumGap = time.Minute
)

type knownOnion struct {
	address string
	at      time.Time
}

// onionAddress returns the onion address of this device, if Tor runs.
func (e *Engine) onionAddress() string {
	e.mu.Lock()
	defer e.mu.Unlock()
	if !e.allowedLocked(Onion) {
		return ""
	}
	for _, address := range e.local {
		if route, ok := routeOf(address); ok && route == Onion {
			return address
		}
	}
	return ""
}

func (e *Engine) onionAllowed() bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	return e.allowedLocked(Onion)
}

// onionOf returns the address a member named, if it is one.
func onionOf(s *group.State, device string) string {
	address := s.Onion(device)
	if address == "" || len(address) > maxEndpointLength {
		return ""
	}
	canonical, err := preview.PresenceAddress(Onion, address)
	if err != nil {
		return ""
	}
	return canonical
}

// torWith reports whether this device and a member both chose Tor in this group.
// Callers hold r.mu.
func (r *groupRun) torWith(fingerprint string) bool {
	s := r.st.S
	device := group.DeviceID(fingerprint)
	p := s.People[device]
	return r.st.Local.Tor && s.IsMember() && s.Frozen == nil && p != nil && slices.Contains(s.Participants(), device) && onionOf(s, device) != ""
}

// link returns the session over which frames of this group may go to a member.
func (r *groupRun) link(fingerprint string) *groupLink {
	link := r.g.e.groupLink(fingerprint, r.st.S.Info.TorOnly)
	if link == nil || !r.g.e.isContact(fingerprint) && !r.torWith(fingerprint) {
		return nil
	}
	return link
}

// reachable reports whether a member may have a session with this device at all.
func (r *groupRun) reachable(fingerprint string) bool {
	return r.g.e.isContact(fingerprint) || r.torWith(fingerprint) && r.g.e.onionAllowed()
}

// tellOnion names the address of this device to the group, or takes it back.
func (r *groupRun) tellOnion(now time.Time) bool {
	s := r.st.S
	if !s.IsMember() || s.Frozen != nil || s.Keys[s.Epoch].Secret == nil {
		return false
	}
	told, epoch := s.OnionNote(s.Local)
	want := ""
	if r.st.Local.Tor {
		if want = r.g.e.onionAddress(); want == "" {
			return false // Tor does not run now
		}
		// Those who came later have not seen it.
		if told == want && !s.JoinedAfter(epoch) {
			r.onionAt = time.Time{}
			return false
		}
		// Several may join at once, and all of their events say the same.
		if r.onionAt.IsZero() {
			pause := min(onionPause, 10*r.g.e.cfg.Tick)
			r.onionAt = now.Add(time.Duration(rand.Int64N(int64(pause) + 1)))
		}
		if now.Before(r.onionAt) || now.Sub(r.onionTold) < min(onionMinimumGap, 10*r.g.e.cfg.Tick) {
			return false
		}
	} else if told == "" {
		return false
	}
	_, changes, err := s.Emit(r.g.signer, group.System, group.Fields{"onion": want}, "", now.UnixMilli())
	r.onionAt, r.onionTold = time.Time{}, now
	return err == nil && r.stage(changes, "", false, now) == nil
}

// updateMembers tells the engine which members it may connect to.
func (g *groups) updateMembers(now time.Time) {
	if g == nil {
		return
	}
	g.mu.Lock()
	if now.Sub(g.membersAt) < min(membersEvery, 5*g.e.cfg.Tick) {
		g.mu.Unlock()
		return
	}
	g.membersAt = now
	g.mu.Unlock()
	found, only := map[string]string{}, map[string]bool{}
	if g.e.onionAllowed() {
		for _, r := range g.runs() {
			r.mu.Lock()
			if !r.closed {
				for _, d := range r.st.S.Participants() {
					if r.st.S.Info.TorOnly && r.st.S.IsMember() && r.st.S.Frozen == nil {
						only[r.st.S.People[d].Fingerprint] = true
					}
					fp := r.st.S.People[d].Fingerprint
					if d != r.st.S.Local && found[fp] == "" && r.torWith(fp) && !g.e.isContact(fp) {
						found[fp] = onionOf(r.st.S, d)
					}
				}
			}
			r.mu.Unlock()
		}
	}
	g.e.mu.Lock()
	g.e.torGroups = only
	g.e.mu.Unlock()
	g.mu.Lock()
	defer g.mu.Unlock()
	same := len(found) == len(g.onions)
	for fp, address := range found {
		was, ok := g.onions[fp]
		switch {
		case ok && was.address == address:
			continue
		case ok && now.Sub(was.at) < memberAddress:
			// One who changes it all the time could make this device dial others.
			found[fp] = was.address
			continue
		}
		g.onions[fp] = knownOnion{address, now}
		same = false
	}
	maps.DeleteFunc(g.onions, func(fp string, _ knownOnion) bool { return found[fp] == "" })
	if same {
		return
	}
	list := slices.Sorted(maps.Keys(found))
	if len(list) > maxMembers {
		list = list[:maxMembers]
	}
	if g.e.SetMembers(list) == nil {
		g.e.setMemberAddresses(found)
	}
}

func (e *Engine) setMemberAddresses(addresses map[string]string) {
	e.mu.Lock()
	defer e.mu.Unlock()
	for fingerprint, address := range addresses {
		if e.closed || !e.members[fingerprint] {
			continue
		}
		p := e.peerLocked(fingerprint, Onion)
		if !p.contact && !e.pairingLocked(fingerprint) && !slices.Equal(p.endpoints, []string{address}) {
			p.endpoints = []string{address}
			p.retryAt(time.Time{})
		}
	}
}

// dialMembersLocked dials members who are no contacts, not too many: those after
// this device in the order of fingerprints, so that all are dialed by someone.
// Callers hold e.mu.
func (e *Engine) dialMembersLocked(now time.Time) {
	if len(e.members) == 0 || e.closed {
		return
	}
	all := slices.Sorted(maps.Keys(e.members))
	at, _ := slices.BinarySearch(all, e.Fingerprint)
	links := 0
	for i := range all {
		p := e.peers[all[(at+i)%len(all)]]
		if p == nil || p.contact || e.pairingLocked(p.fingerprint) || len(p.endpoints) == 0 {
			continue
		}
		if links++; links > maxMemberLinks {
			return
		}
		if !p.online() {
			e.startRoundsLocked(p, now, false)
		}
	}
}
