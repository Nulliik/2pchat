package group

import (
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"maps"
	"slices"
	"strings"
)

var (
	// ErrDenied: the rules of the group do not allow it.
	ErrDenied = errors.New("denied")
	// ErrNoKey: the secret of the epoch is not here yet.
	ErrNoKey = errors.New("no key")
	// ErrStale: the answer is to an invite that is out of date.
	ErrStale = errors.New("stale")
)

const (
	InviteLifetime = 7 * 24 * 3600 * 1000 // ms
	MaxPeople      = 256                  // of a group this client takes part in
	MaxText        = 64_000               // UTF-16 units of a message
)

func randomHex() string {
	b := make([]byte, 32)
	_, _ = rand.Read(b) // never fails
	return hex.EncodeToString(b)
}

func newSecret() []byte {
	b := make([]byte, secretSize)
	_, _ = rand.Read(b)
	return b
}

// NewGroup begins a group of this device alone.
func NewGroup(id, fingerprint, name string, info Info, k Signer) Change {
	d := DeviceID(fingerprint)
	return Change{Create: &Create{ID: id, Local: d, Owner: d, Info: info, Epoch: 1, Secret: newSecret(), People: []Person{{
		Device: d, Fingerprint: fingerprint, Name: name, SigningKey: k.Public(), Role: Owner, Permissions: allPermissions, Status: Active,
		Intervals: []Interval{{Joined: 1}},
	}}}}
}

// Open makes a state of the changes of a log.
func Open(changes []Change) (*State, error) {
	s := newState()
	for _, c := range changes {
		if err := s.Apply(c); err != nil {
			return nil, err
		}
	}
	return s, nil
}

// Emit makes an event of this device. It is judged as those of others are.
func (s *State) Emit(k Signer, kind Kind, content Fields, target string, now int64) (Event, []Change, error) {
	me := s.Me()
	if s.Frozen != nil {
		return Event{}, nil, ErrFrozen
	}
	if !me.participates() || me.SigningKey != k.Public() {
		return Event{}, nil, ErrDenied
	}
	secret := s.Keys[s.Epoch].Secret
	if secret == nil {
		return Event{}, nil, ErrNoKey
	}
	raw, err := json.Marshal(content)
	if err != nil || len(raw) > MaxPlaintext {
		return Event{}, nil, ErrFrame
	}
	e, err := Event{
		GroupID: s.ID, Epoch: s.Epoch, Kind: kind, Fingerprint: me.Fingerprint, Sequence: s.NextOwn, Previous: s.LastOwn, Head: s.Head,
		Clock: s.Clock.Tick(now), Target: target,
	}.Seal(k, secret, raw)
	if err != nil {
		return Event{}, nil, err
	}
	out, changes, err := s.Receive(e, s.Local, now)
	if err != nil {
		return Event{}, nil, err
	}
	if !out.New || len(changes) != 1 || changes[0].Place == nil || changes[0].Place.Verdict != Accepted {
		return Event{}, nil, ErrDenied
	}
	return e, changes, nil
}

// Text makes a message, or a reply to one.
func (s *State) Text(k Signer, text, replyTo string, now int64) (Event, []Change, error) {
	text = strings.TrimSpace(text)
	if text == "" || units(text) > MaxText {
		return Event{}, nil, ErrFrame
	}
	if replyTo == "" {
		return s.Emit(k, Message, Fields{"text": text}, "", now)
	}
	return s.Emit(k, Reply, Fields{"text": text, "reply_to": replyTo}, replyTo, now)
}

// EditText changes a message.
func (s *State) EditText(k Signer, id, text string, now int64) (Event, []Change, error) {
	text = strings.TrimSpace(text)
	if text == "" || units(text) > MaxText {
		return Event{}, nil, ErrFrame
	}
	return s.Emit(k, Edit, Fields{"text": text}, id, now)
}

// Erase deletes a message for everyone.
func (s *State) Erase(k Signer, id string, now int64) (Event, []Change, error) {
	target := s.Entries[id]
	if target == nil {
		return Event{}, nil, ErrDenied
	}
	t := target.Event
	return s.Emit(k, Delete, Fields{"target_event_id": t.ID, "target_author_device_id": t.Device, "target_author_sequence": t.Sequence,
		"target_previous_author_event": t.Previous, "target_hlc_physical_ms": t.Clock.Physical, "target_hlc_logical": t.Clock.Logical}, id, now)
}

// control makes an event of the owner that begins a new epoch if next is set.
func (s *State) control(k Signer, kind Kind, content Fields, target string, next bool, now int64) (Event, []Change, error) {
	if !s.IsOwner() {
		return Event{}, nil, ErrDenied
	}
	if s.Returning {
		return Event{}, nil, ErrNoKey
	}
	if next {
		content["next_epoch"] = s.Epoch + 1
	}
	e, changes, err := s.Emit(k, kind, content, target, now)
	if err == nil && next {
		changes = append(changes, Change{Key: &KeyChange{s.Epoch + 1, newSecret(), e.ID}})
	}
	return e, changes, err
}

// Invite adds someone who has yet to accept. proposal is the event that asked for
// it, or empty.
func (s *State) Invite(k Signer, fingerprint, name, proposal string, now int64) (Event, []Change, error) {
	name = CleanName(name)
	if _, ok := unbase64(fingerprint); !ok || name == "" || units(name) > maxName {
		return Event{}, nil, ErrFrame
	}
	present := 0
	for _, p := range s.People {
		if p.participates() || p.Status == Invited {
			present++
		}
	}
	if present >= MaxPeople {
		return Event{}, nil, ErrDenied
	}
	device := DeviceID(fingerprint)
	return s.control(k, MemberAdded, withProposal(Fields{"member_device_id": device, "fingerprint": fingerprint, "peer_name": name, "signing_key": "",
		"role": string(Member), "permissions": int64(DefaultPermissions(Member)), "status": string(Invited)}, proposal), or(proposal, device), true, now)
}

func withProposal(f Fields, proposal string) Fields {
	if proposal != "" {
		f["proposal_event_id"] = proposal
	}
	return f
}

func or(a, b string) string {
	if a != "" {
		return a
	}
	return b
}

// MakeInvite makes the invite of someone who was added. It holds the secret of the
// epoch and goes over the session with the recipient only.
func (s *State) MakeInvite(k Signer, device string, now int64) (Invite, []Change, error) {
	p, me := s.People[device], s.Me()
	secret := s.Keys[s.Epoch].Secret
	if !s.IsOwner() || p == nil || p.Status != Invited || secret == nil || s.Frozen != nil {
		return Invite{}, nil, ErrDenied
	}
	size := int64(1)
	for _, p := range s.People {
		if p.participates() {
			size++
		}
	}
	in, err := Invite{
		ID: randomHex(), GroupID: s.ID, Title: s.Info.Title, About: s.Info.About, Epoch: s.Epoch, Secret: base64.StdEncoding.EncodeToString(secret),
		Head: s.Head, Cursors: map[string]int64{s.Local: s.NextOwn - 1, device: s.peek(device).last}, Transitions: s.Lineage, Created: now, RosterSize: size,
		Owner:     InviteMember{me.Fingerprint, me.Device, me.Name, me.SigningKey},
		Recipient: InviteMember{p.Fingerprint, p.Device, p.Name, p.SigningKey},
		Avatar:    s.Info.Avatar, AdminsOnly: s.Info.AdminsOnly, TorOnly: s.Info.TorOnly,
	}.Sign(k)
	if err == nil && Size(in.Fields()) > MaxSend {
		in.Avatar = ""
		in, err = in.Sign(k)
	}
	if err != nil {
		return Invite{}, nil, err
	}
	return in, []Change{{Issue: &IssueOf{in.ID, Issued{device, s.Head, s.Epoch, now}}}}, nil
}

// CheckInvite judges an invite for this device before the user sees it. The caller
// has verified it with the proven key of the owner, over whose session it came. s
// is nil when nothing is known of the group.
func CheckInvite(s *State, in Invite, fingerprint string, now int64) error {
	if in.Recipient.Fingerprint != fingerprint || in.Created > now+MaxSkew || now-in.Created > InviteLifetime || in.RosterSize > MaxPeople {
		return ErrRefused
	}
	if err := checkLineage(in); err != nil {
		return err
	}
	if s == nil || s.Me() == nil || s.Owner == "" {
		return nil
	}
	me := s.Me()
	switch me.Status {
	case Left, Banned, Joining:
	default:
		return ErrRefused
	}
	if in.Epoch < s.Epoch || me.Status == Joining && s.Owner != in.Owner.Device {
		return ErrStale
	}
	owner := s.People[s.Owner]
	if in.Owner.Fingerprint == owner.Fingerprint && in.Owner.SigningKey == owner.SigningKey {
		return nil
	}
	// Another owner: the certificates must lead from the one known here.
	anchor := s.anchor()
	if slices.ContainsFunc(in.Transitions, func(t Transition) bool { return t.PreviousAnchor == anchor && t.OldKey == owner.SigningKey }) {
		return nil
	}
	return ErrRefused
}

func checkLineage(in Invite) error {
	if len(in.Transitions) == 0 {
		return nil
	}
	first := in.Transitions[0]
	anchor, fingerprint, key := RootAnchor(in.GroupID, first.OldFingerprint, first.OldKey), first.OldFingerprint, first.OldKey
	for i, t := range in.Transitions {
		old, _ := unbase64(key)
		if t.GroupID != in.GroupID || t.Sequence != int64(i+1) || t.PreviousAnchor != anchor || t.OldFingerprint != fingerprint || t.OldKey != key ||
			t.Verify(old) != nil || t.Created > in.Created+MaxSkew {
			return ErrRefused
		}
		anchor, fingerprint, key = t.ID(), t.NewFingerprint, t.NewKey
	}
	if fingerprint != in.Owner.Fingerprint || key != in.Owner.SigningKey {
		return ErrRefused
	}
	return nil
}

// Join makes the change by which this device takes part in what an invite offers,
// and the answer to it.
func Join(s *State, in Invite, k Signer, name string, now int64) (InviteResponse, Change, error) {
	if err := CheckInvite(s, in, in.Recipient.Fingerprint, now); err != nil {
		return InviteResponse{}, Change{}, err
	}
	secret, _ := unbase64(in.Secret)
	c := Create{ID: in.GroupID, Local: in.Recipient.Device, Owner: in.Owner.Device, Epoch: in.Epoch, Head: in.Head, Secret: secret, Cursors: in.Cursors,
		InviteID: in.ID, Info: Info{Title: CleanName(in.Title), About: in.About, Avatar: in.Avatar, Wallpaper: in.Wallpaper, AdminsOnly: in.AdminsOnly, TorOnly: in.TorOnly},
		People: []Person{
			{Device: in.Owner.Device, Fingerprint: in.Owner.Fingerprint, Name: CleanName(in.Owner.Name), SigningKey: in.Owner.SigningKey, Role: Owner,
				Permissions: allPermissions, Status: Active, Intervals: []Interval{{Joined: in.Epoch}}},
			{Device: in.Recipient.Device, Fingerprint: in.Recipient.Fingerprint, Name: CleanName(name), SigningKey: k.Public(), Role: Member,
				Permissions: DefaultPermissions(Member), Status: Joining},
		}}
	for _, t := range in.Transitions {
		c.Lineage = append(c.Lineage, t.Fields())
	}
	answer, err := Answer(in, k, name, true, now)
	if err != nil {
		return InviteResponse{}, Change{}, err
	}
	if s != nil && s.Local != "" {
		if s.Info.TorOnly {
			c.Info.TorOnly = true
		}
		return answer, Change{Join: &c}, nil
	}
	return answer, Change{Create: &c}, nil
}

// Answer makes the answer to an invite.
func Answer(in Invite, k Signer, name string, accept bool, now int64) (InviteResponse, error) {
	return InviteResponse{InviteID: in.ID, GroupID: in.GroupID, Accepted: accept, Fingerprint: in.Recipient.Fingerprint, Name: name, Created: now}.Sign(k)
}

// Admit handles an answer. The caller has verified it with the key that the
// session with its sender proves. It returns ErrStale if a new invite is due.
func (s *State) Admit(k Signer, a InviteResponse, now int64) ([]Change, error) {
	issued, ok := s.Issued[a.InviteID]
	p := s.People[a.Device]
	if !s.IsOwner() || !ok || issued.Device != a.Device || p == nil || p.Fingerprint != a.Fingerprint || a.Created < issued.Created-MaxSkew || a.Created > now+MaxSkew {
		return nil, ErrRefused
	}
	if !a.Accepted {
		if p.Status != Invited {
			return nil, nil
		}
		_, changes, err := s.Remove(k, a.Device, false, "", now)
		return changes, err
	}
	switch {
	case p.participates():
		if p.SigningKey != a.Key {
			return nil, ErrRefused
		}
		return nil, nil // it did not see the roster yet
	case p.Status != Invited || p.SigningKey != "" && p.SigningKey != a.Key:
		return nil, ErrRefused
	case issued.Epoch != s.Epoch || issued.Head != s.Head:
		return nil, ErrStale
	}
	// The invite bore what the owner calls them; they say themselves how the group does.
	name := CleanName(a.Name)
	if units(name) > maxName {
		name = ""
	}
	_, changes, err := s.control(k, MemberAdded, Fields{"member_device_id": a.Device, "fingerprint": a.Fingerprint, "peer_name": or(name, p.Name),
		"signing_key": a.Key, "role": string(Member), "permissions": int64(DefaultPermissions(Member)), "status": string(Active),
		"joined_epoch": s.Epoch + 1}, a.Device, true, now)
	return changes, err
}

// Remove removes or bans a member, or takes an invite back.
func (s *State) Remove(k Signer, device string, ban bool, proposal string, now int64) (Event, []Change, error) {
	status := Left
	if ban {
		status = Banned
	}
	f := Fields{"member_device_id": device, "status": string(status)}
	if n := s.peek(device).contig; n > 0 {
		// So that those who were away still see what it said before.
		f["member_last_sequence"] = n
	}
	return s.control(k, MemberRemoved, withProposal(f, proposal), or(proposal, device), true, now)
}

// SetRole of a member.
func (s *State) SetRole(k Signer, device string, role Role, proposal string, now int64) (Event, []Change, error) {
	return s.control(k, RoleChanged, withProposal(Fields{"member_device_id": device, "role": string(role), "permissions": int64(DefaultPermissions(role))}, proposal), or(proposal, device), false, now)
}

// Restrict a member to some of the rights of one.
func (s *State) Restrict(k Signer, device string, rights Permission, proposal string, now int64) (Event, []Change, error) {
	return s.control(k, MemberRestricted, withProposal(Fields{"member_device_id": device, "permissions": int64(rights)}, proposal), or(proposal, device), false, now)
}

// Update changes the settings. Pictures are sent only if they change.
func (s *State) Update(k Signer, info Info, avatar, wallpaper bool, proposal string, now int64) (Event, []Change, error) {
	return s.control(k, GroupUpdated, withProposal(updateFields(s.Info, info, avatar, wallpaper), proposal), proposal, false, now)
}

func updateFields(was, info Info, avatar, wallpaper bool) Fields {
	f := Fields{"title": info.Title, "description": info.About}
	if info.Title != was.Title {
		f["title_changed"] = true
	}
	if info.About != was.About {
		f["description_changed"] = true
	}
	if info.AdminsOnly != was.AdminsOnly {
		f["admin_only_posting"] = info.AdminsOnly
	}
	if info.TorOnly && !was.TorOnly {
		f["tor_only_group"] = true
	}
	if avatar {
		// Kotlin reads the picture only where it finds a path too.
		f["avatar_uri"], f["avatar_data"] = "group", info.Avatar
	}
	if wallpaper {
		f["wallpaper_dimming"], f["wallpaper_blur"] = info.Dim, info.Blur
		if info.Wallpaper == "" {
			f["wallpaper_uri"] = ""
		} else {
			f["wallpaper_uri"], f["wallpaper_data"] = "group", info.Wallpaper
		}
	}
	return f
}

// Transfer hands the group to another member.
func (s *State) Transfer(k Signer, device string, now int64) (Event, []Change, error) {
	me, to := s.Me(), s.People[device]
	if !s.IsOwner() || to == nil {
		return Event{}, nil, ErrDenied
	}
	t, err := Transition{GroupID: s.ID, PreviousAnchor: s.anchor(), Sequence: int64(len(s.Lineage) + 1), PreviousHead: s.Head,
		OldFingerprint: me.Fingerprint, OldDevice: me.Device, NewFingerprint: to.Fingerprint, NewDevice: to.Device, NewKey: to.SigningKey,
		Created: now, Nonce: randomHex()}.Sign(k)
	if err != nil {
		return Event{}, nil, err
	}
	return s.control(k, OwnershipTransferred, Fields{"member_device_id": device, "owner_transition": t.Fields()}, t.ID(), false, now)
}

// May reports whether this device may ask for a change.
func (s *State) May(p Proposal) bool { return s.permits(s.Me(), p) }

// Propose asks the owner for a change that this device may ask for.
func (s *State) Propose(k Signer, p Proposal, now int64) (Event, []Change, error) {
	f, target, ok := s.ProposalFields(p)
	if !ok {
		return Event{}, nil, ErrDenied
	}
	return s.Emit(k, System, f, target, now)
}

// ProposalFields returns the content of a proposal and its target.
func (s *State) ProposalFields(p Proposal) (f Fields, target string, ok bool) {
	f = Fields{"control_proposal": p.Action}
	target = p.Device
	switch p.Action {
	case "remove":
		f["member_device_id"], f["status"] = p.Device, string(p.Status)
	case "leave":
		f["member_device_id"] = s.Local
		target = s.Local
	case "set_role":
		f["member_device_id"], f["role"], f["permissions"] = p.Device, string(p.Role), int64(DefaultPermissions(p.Role))
	case "restrict":
		f["member_device_id"], f["permissions"] = p.Device, int64(p.Permissions)
	case "invite":
		f["member_device_id"], f["fingerprint"], f["peer_name"] = DeviceID(p.Fingerprint), p.Fingerprint, p.Name
		target = DeviceID(p.Fingerprint)
	case "update_info":
		for name, value := range updateFields(s.Info, p.Info, p.Avatar, p.Wallpaper) {
			f[name] = value
		}
	default:
		return nil, "", false
	}
	return f, target, true
}

// CheckInfo reports whether settings may be sent.
func CheckInfo(info Info) error {
	if info.Title == "" || info.Title != CleanName(info.Title) || units(info.Title) > maxName || units(info.About) > maxAbout || info.Dim < 0 || info.Dim > 100 {
		return ErrFrame
	}
	for _, text := range []string{info.Avatar, info.Wallpaper} {
		if _, ok := pictureBytes(text); text != "" && !ok {
			return ErrFrame
		}
	}
	return nil
}

// MakePoll asks the group. Clients do not show who voted in an anonymous poll, but
// votes are signed like all events.
func (s *State) MakePoll(k Signer, question string, options []string, anonymous bool, now int64) (Event, []Change, error) {
	list := make([]any, 0, len(options))
	for _, o := range options {
		list = append(list, strings.TrimSpace(o))
	}
	f := Fields{"question": strings.TrimSpace(question), "options": list, "anonymous": anonymous}
	if _, _, ok := parsePoll(f); !ok {
		return Event{}, nil, ErrFrame
	}
	return s.Emit(k, Poll, f, "", now)
}

// Vote for an option of a poll. A vote cannot be changed.
func (s *State) Vote(k Signer, poll string, option int, now int64) (Event, []Change, error) {
	if s.Entries[poll] == nil || s.votedBy(poll, s.Local, s.NextOwn) {
		return Event{}, nil, ErrDenied
	}
	return s.Emit(k, PollVote, Fields{"option_id": int64(option)}, poll, now)
}

// MissingKeys returns the epochs whose secret this device should have.
func (s *State) MissingKeys() []int64 {
	me := s.Me()
	if !me.participates() || s.Frozen != nil {
		return nil
	}
	seen := map[int64]bool{}
	add := func(epoch int64) {
		if _, ok := s.Keys[epoch]; !ok && epoch <= s.Epoch && epoch >= s.Cleared && me.In(epoch) {
			seen[epoch] = true
		}
	}
	add(s.Epoch)
	for _, e := range s.Held {
		add(e.Epoch)
	}
	return slices.Sorted(maps.Keys(seen))
}

// Carry out a proposal as the owner.
func (s *State) Execute(k Signer, id string, p Proposal, now int64) ([]Change, error) {
	var changes []Change
	var err error
	switch p.Action {
	case "remove", "leave":
		_, changes, err = s.Remove(k, p.Device, p.Status == Banned, id, now)
	case "set_role":
		_, changes, err = s.SetRole(k, p.Device, p.Role, id, now)
	case "restrict":
		_, changes, err = s.Restrict(k, p.Device, p.Permissions, id, now)
	case "invite":
		_, changes, err = s.Invite(k, p.Fingerprint, p.Name, id, now)
	case "update_info":
		info := s.Info
		info.Title, info.About = p.Info.Title, p.Info.About
		if p.Avatar {
			info.Avatar = p.Info.Avatar
		}
		if p.Wallpaper {
			info.Wallpaper, info.Dim, info.Blur = p.Info.Wallpaper, p.Info.Dim, p.Info.Blur
		}
		if p.SetAdminsOnly {
			info.AdminsOnly = p.Info.AdminsOnly
		}
		info.TorOnly = info.TorOnly || p.Info.TorOnly
		_, changes, err = s.Update(k, info, p.Avatar && info.Avatar != "", p.Wallpaper, id, now)
	default:
		err = ErrDenied
	}
	return changes, err
}

// MakeKey makes the secret of an epoch ready for a member that was one then.
func (s *State) MakeKey(k Signer, device string, epoch, now int64) (KeyPackage, error) {
	p, me, key := s.People[device], s.Me(), s.Keys[epoch]
	if !s.IsOwner() || !p.participates() || !p.In(epoch) || key.Secret == nil || key.Head == "" {
		return KeyPackage{}, ErrDenied
	}
	return KeyPackage{GroupID: s.ID, Epoch: epoch, Secret: base64.StdEncoding.EncodeToString(key.Secret), Recipient: device, Head: key.Head,
		Fingerprint: me.Fingerprint, Created: now}.Sign(k)
}

// MakeRoster makes the pages for a member. Those who are only invited are listed
// too: a client must know them when they are admitted. Their key is not known yet,
// and Kotlin wants some text there.
func (s *State) MakeRoster(k Signer, device string, now int64) ([]RosterPage, error) {
	p, me := s.People[device], s.Me()
	if !s.IsOwner() || !p.participates() || s.Head == "" {
		return nil, ErrDenied
	}
	var rows []RosterMember
	for _, q := range s.People {
		if !q.participates() && q.Status != Invited {
			continue
		}
		row := RosterMember{Device: q.Device, Fingerprint: q.Fingerprint, Name: or(q.Name, "Member"), Peer: or(q.Name, "Member"), SigningKey: q.SigningKey,
			Role: q.Role, Permissions: q.Permissions, Status: q.Status, Joined: q.joined(), Sequence: s.before(q.Device, p.joined()), Created: now, Updated: now}
		if q.Status == Invited {
			row.Role, row.Joined = Member, s.Epoch
			if row.SigningKey == "" {
				row.SigningKey = base64.StdEncoding.EncodeToString(make([]byte, 32))
			}
		}
		rows = append(rows, row)
	}
	slices.SortFunc(rows, func(a, b RosterMember) int { return strings.Compare(a.Device, b.Device) })
	var pages []RosterPage
	total := int64((len(rows) + MaxRosterPage - 1) / MaxRosterPage)
	for part := range slices.Chunk(rows, MaxRosterPage) {
		page, err := RosterPage{Recipient: device, GroupID: s.ID, Head: s.Head, Epoch: s.Epoch, Page: int64(len(pages)), Pages: total,
			Fingerprint: me.Fingerprint, Created: now, Members: part}.Sign(k)
		if err != nil {
			return nil, err
		}
		pages = append(pages, page)
	}
	return pages, nil
}

// before returns the last event of an author from before an epoch: what came since
// is for those who joined in it.
func (s *State) before(device string, epoch int64) int64 {
	a := s.peek(device)
	last := a.base
	for n, id := range a.slots {
		if s.Entries[id].Event.Epoch < epoch {
			last = max(last, n)
		}
	}
	return last
}

// ExpiredInvites returns those who did not answer in time.
func (s *State) ExpiredInvites(now int64) []string {
	if !s.IsOwner() {
		return nil
	}
	var out []string
	for d, p := range s.People {
		if p.Status == Invited && now-p.InvitedAt >= InviteLifetime {
			out = append(out, d)
		}
	}
	slices.Sort(out)
	return out
}

// AllowedEpochs returns which of the epochs a member asks for it may have.
func (s *State) AllowedEpochs(q KeyRequest, from string, now int64) []int64 {
	p := s.People[from]
	if !s.IsOwner() || q.GroupID != s.ID || q.Device != from || !p.participates() || q.Verify(p.Key()) != nil || q.Created < now-MaxSkew || q.Created > now+MaxSkew {
		return nil
	}
	var out []int64
	for _, n := range q.Epochs {
		if p.In(n) && s.Keys[n].Head != "" {
			out = append(out, n)
		}
	}
	return out
}
