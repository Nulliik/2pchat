package group

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"strings"
	"testing"
)

// What members sign themselves is wrong in form: the signature is good, so only
// the parser stands in the way.

func (e Event) forge(t *testing.T, s Signer) error {
	t.Helper()
	e.ID = sum(e.canonical())
	e.Signature, _ = s.sign(e.canonical())
	parsed, err := ParseEvent(overWire(t, e.Fields()))
	if err != nil {
		return err
	}
	return parsed.Verify(newKeys(t, 1).pub())
}

func overWire(t *testing.T, f Fields) Fields {
	t.Helper()
	raw, err := json.Marshal(f)
	if err != nil {
		t.Fatal(err)
	}
	var out Fields
	if err := json.Unmarshal(raw, &out); err != nil {
		t.Fatal(err)
	}
	return out
}

func TestForgedEvents(t *testing.T) {
	owner, other := newKeys(t, 1), newKeys(t, 2)
	good := samples(t)["event"].(Event)
	if err := good.forge(t, owner.Signer); err != nil {
		t.Fatal(err)
	}
	for what, change := range map[string]func(*Event){
		"foreign device":    func(e *Event) { e.Device = DeviceID(other.fingerprint) },
		"foreign name":      func(e *Event) { e.Fingerprint = other.fingerprint },
		"names another key": func(e *Event) { e.SigningKey = other.Public() },
		"long ciphertext":   func(e *Event) { e.Ciphertext = base64.StdEncoding.EncodeToString(make([]byte, MaxPlaintext+17)) },
		"short ciphertext":  func(e *Event) { e.Ciphertext = base64.StdEncoding.EncodeToString(make([]byte, 15)) },
		"nonce":             func(e *Event) { e.Nonce = base64.StdEncoding.EncodeToString(make([]byte, 13)) },
		"clock":             func(e *Event) { e.Clock.Logical = maxLogical + 1 },
		"no time":           func(e *Event) { e.Clock.Physical = 0 },
		"no epoch":          func(e *Event) { e.Epoch = 0 },
		"group":             func(e *Event) { e.GroupID = "a b" },
		"target":            func(e *Event) { e.Target = "x" },
		"head":              func(e *Event) { e.Head = strings.Repeat("A", 64) },
		"none before":       func(e *Event) { e.Previous = "" },
		"kind":              func(e *Event) { e.Kind = "genesis" },
	} {
		e := good
		change(&e)
		if e.forge(t, owner.Signer) == nil {
			t.Error(what)
		}
	}
	if good.forge(t, other.Signer) == nil {
		t.Error("signed by another")
	}
	e := good
	e.Tombstone = true
	if e.Verify(owner.pub()) == nil {
		t.Error("a tombstone was verified")
	}
	if _, err := e.Open(bytes.Repeat([]byte{7}, 32)); err == nil {
		t.Error("a tombstone was opened")
	}
	// An event of another group is sound and still not part of this batch.
	foreign, err := Event{GroupID: "h", Epoch: 1, Kind: Message, Fingerprint: owner.fingerprint, Sequence: 1, Clock: Clock{1, 0}}.
		Seal(owner.Signer, bytes.Repeat([]byte{7}, 32), []byte("{}"))
	if err != nil {
		t.Fatal(err)
	}
	b, err := ParseSyncBatch(overWire(t, SyncBatch{ID: "r", GroupID: "g", Events: []Event{good, foreign}}.Fields()))
	if err != nil || len(b.Events) != 1 || b.Skipped != 1 {
		t.Errorf("%+v %v", b, err)
	}
}

func TestForgedInvites(t *testing.T) {
	owner, other := newKeys(t, 1), newKeys(t, 2)
	good := samples(t)["invite"].(Invite)
	for what, change := range map[string]func(*Invite){
		"to oneself":     func(in *Invite) { in.Recipient = in.Owner },
		"owner's device": func(in *Invite) { in.Owner.Device = in.Recipient.Device },
		"device":         func(in *Invite) { in.Recipient.Device = in.Owner.Device },
		"size":           func(in *Invite) { in.RosterSize = MaxMembers + 1 },
		"alone":          func(in *Invite) { in.RosterSize = 1 },
		"secret":         func(in *Invite) { in.Secret = base64.StdEncoding.EncodeToString(make([]byte, 31)) },
		"about":          func(in *Invite) { in.About = strings.Repeat("x", maxAbout+1) },
		"name":           func(in *Invite) { in.Recipient.Name = "" },
		"cursor":         func(in *Invite) { in.Cursors = map[string]int64{"x": 1} },
		"picture":        func(in *Invite) { in.Avatar = base64.StdEncoding.EncodeToString(make([]byte, maxPicture+1)) },
		"recipient key":  func(in *Invite) { in.Recipient.SigningKey = "x" },
	} {
		in := good
		change(&in)
		if _, err := in.Sign(owner.Signer); err == nil {
			t.Error(what)
		}
	}
	for what, change := range map[string]func(Fields){
		"sender":        func(f Fields) { f["sender_fingerprint"] = other.fingerprint },
		"coordinator":   func(f Fields) { f["coordinator_fingerprint"] = other.fingerprint },
		"two owners":    func(f Fields) { f["members"].([]any)[1].(Fields)["role"] = "OWNER" },
		"three members": func(f Fields) { f["members"] = append(f["members"].([]any), f["members"].([]any)[0]) },
	} {
		f := overWire(t, good.Fields())
		change(f)
		if _, err := ParseInvite(f); err == nil {
			t.Error(what)
		}
	}
	// A picture that the owner did not mark as signed is nobody's.
	f := overWire(t, good.Fields())
	delete(f, "group_avatar_signed")
	in, err := ParseInvite(f)
	if err != nil || in.Avatar != "" || in.Verify(owner.pub()) == nil {
		t.Error("unsigned picture", err)
	}
	plain := good
	plain.Avatar, plain.Wallpaper = "", ""
	if plain, err = plain.Sign(owner.Signer); err != nil {
		t.Fatal(err)
	}
	f = overWire(t, plain.Fields())
	f["group_avatar_data"] = base64.StdEncoding.EncodeToString([]byte("another"))
	if in, err := ParseInvite(f); err != nil || in.Avatar != "" || in.Verify(owner.pub()) != nil {
		t.Error("added picture", err)
	}
}

func TestForgedRosters(t *testing.T) {
	owner := newKeys(t, 1)
	good := samples(t)["roster"].(RosterPage)
	if len(good.Members) != 3 {
		t.Fatal("members")
	}
	at := func(p *RosterPage, role Role) *RosterMember {
		for i := range p.Members {
			if p.Members[i].Role == role {
				return &p.Members[i]
			}
		}
		t.Fatal(role)
		return nil
	}
	for what, change := range map[string]func(*RosterPage){
		"second owner":        func(p *RosterPage) { at(p, Member).Role = Owner },
		"owner's key":         func(p *RosterPage) { at(p, Owner).SigningKey = newKeys(t, 9).Public() },
		"owner left":          func(p *RosterPage) { at(p, Owner).Role = Member },
		"restricted owner":    func(p *RosterPage) { at(p, Owner).Status = Restricted },
		"left with rights":    func(p *RosterPage) { at(p, leftRole).Permissions = PostMessages },
		"left without end":    func(p *RosterPage) { at(p, leftRole).Removed = 0 },
		"active with end":     func(p *RosterPage) { at(p, Member).Removed = 2 },
		"left as banned":      func(p *RosterPage) { at(p, leftRole).Status = Banned },
		"invited with a role": func(p *RosterPage) { m := at(p, Member); m.Status, m.Role = Invited, Administrator },
		"unknown status":      func(p *RosterPage) { at(p, Member).Status = "JOINING" },
		"unknown role":        func(p *RosterPage) { at(p, Member).Role = "ADMIN" },
		"unknown rights":      func(p *RosterPage) { at(p, Member).Permissions = 1 << 17 },
		"joined later":        func(p *RosterPage) { at(p, Member).Joined = 5 },
		"left later":          func(p *RosterPage) { at(p, leftRole).Removed = 5 },
		"left before":         func(p *RosterPage) { m := at(p, leftRole); m.Joined, m.Removed = 3, 2 },
		"updated before":      func(p *RosterPage) { m := at(p, Member); m.Created, m.Updated = 5, 4 },
		"twice":               func(p *RosterPage) { p.Members = append(p.Members, *at(p, Member)) },
		"device":              func(p *RosterPage) { at(p, Member).Device = strings.Repeat("1", 64) },
		"nobody":              func(p *RosterPage) { p.Members = nil },
		"many":                func(p *RosterPage) { p.Members = make([]RosterMember, MaxRosterPage+1) },
	} {
		p := good
		p.Members = append([]RosterMember(nil), good.Members...)
		change(&p)
		if _, err := p.Sign(owner.Signer); err == nil {
			t.Error(what)
		}
	}
}

func TestForgedControlFrames(t *testing.T) {
	owner, other := newKeys(t, 1), newKeys(t, 2)
	s := samples(t)
	// Sign fills in the device, so the wrong one is put in and signed by hand.
	response := s["response"].(InviteResponse)
	response.Device = DeviceID(owner.fingerprint)
	response.Signature, _ = other.sign(response.canonical())
	if _, err := ParseInviteResponse(overWire(t, response.Fields())); err == nil {
		t.Error("response for another device")
	}
	response = s["response"].(InviteResponse)
	f := overWire(t, response.Fields())
	delete(f, "accepted")
	if _, err := ParseInviteResponse(f); err == nil {
		t.Error("a response without an answer")
	}
	pkg := s["package"].(KeyPackage)
	pkg.Device = DeviceID(other.fingerprint)
	pkg.Signature, _ = owner.sign(pkg.canonical())
	if _, err := ParseKeyPackage(overWire(t, pkg.Fields())); err == nil {
		t.Error("package of another device")
	}
	transition := s["transition"].(Transition)
	for what, change := range map[string]func(*Transition){
		"to oneself": func(c *Transition) { c.NewFingerprint, c.NewDevice = c.OldFingerprint, c.OldDevice },
		"device":     func(c *Transition) { c.NewDevice = c.OldDevice },
		"too long":   func(c *Transition) { c.Sequence = MaxTransitions + 1 },
		"anchor":     func(c *Transition) { c.PreviousAnchor = "" },
	} {
		c := transition
		change(&c)
		if _, err := c.Sign(owner.Signer); err == nil {
			t.Error(what)
		}
	}
	// The key that a frame names must be the trusted one, also when the owner of
	// the trusted one signed it.
	pkg = s["package"].(KeyPackage)
	pkg.Key = other.Public()
	pkg.Signature, _ = owner.sign(pkg.canonical())
	if parsed, err := ParseKeyPackage(overWire(t, pkg.Fields())); err != nil || parsed.Verify(owner.pub()) == nil || parsed.Verify(other.pub()) == nil {
		t.Error("another key", err)
	}
}
