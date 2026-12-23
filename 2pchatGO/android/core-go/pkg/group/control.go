package group

import (
	"slices"
	"strings"
	"unicode"
)

// control is the content of a control event, with only the fields its kind has.
// Whatever else an event carries is not looked at.
type control struct {
	kind                      Kind
	device, fingerprint, name string
	key                       string
	status                    Status
	role                      Role
	permissions               Permission
	next                      int64 // epoch, or 0
	voluntary                 bool
	info                      Info // of GroupUpdated
	hasAvatar, hasWallpaper   bool
	hasAdminsOnly, hasTorOnly bool
	transition                Transition
	last                      int64 // event of the removed that the owner knew of
	// alien: an epoch where none belongs. Kotlin follows it, this client cannot.
	alien bool
}

func parseControl(kind Kind, f Fields) (control, error) {
	r := &reader{f: f}
	c := control{kind: kind}
	if next, ok := whole(f["next_epoch"]); ok {
		c.next = next
	}
	if kind != GroupUpdated {
		c.device = r.hash("member_device_id")
	}
	switch kind {
	case MemberAdded:
		c.fingerprint, c.status, c.role = r.key32("fingerprint"), Status(r.str("status")), Role(r.str("role"))
		c.name = r.text("peer_name", maxName)
		c.permissions = Permission(r.integer("permissions"))
		c.key = r.optional("signing_key")
		r.check(c.device == DeviceID(c.fingerprint) && c.role == Member && c.permissions == DefaultPermissions(Member) && c.next > 0)
		switch c.status {
		case Invited:
		case Active:
			c.key = r.key32("signing_key")
			r.check(r.integer("joined_epoch") == c.next)
		default:
			r.fail()
		}
	case MemberRemoved:
		c.status, c.voluntary = Left, r.flag("voluntary")
		if r.optional("status") == string(Banned) {
			c.status = Banned
		}
		c.last = r.optionalInteger("member_last_sequence")
		r.check(c.next > 0)
	case RoleChanged:
		c.role, c.permissions = Role(r.str("role")), Permission(r.integer("permissions"))
		r.check((c.role == Administrator || c.role == Moderator || c.role == Member) && c.permissions == DefaultPermissions(c.role))
		c.alien = c.next != 0
	case MemberRestricted:
		c.permissions = Permission(r.integer("permissions"))
		r.check(c.permissions&^DefaultPermissions(Member) == 0)
		c.alien = c.next != 0
	case OwnershipTransferred:
		t, ok := f["owner_transition"].(Fields)
		r.check(ok)
		if r.failed {
			return c, ErrFrame
		}
		var err error
		if c.transition, err = ParseTransition(t); err != nil {
			return c, err
		}
		c.alien = c.next != 0
	case GroupUpdated:
		c.info.Title = r.text("title", maxName)
		c.info.About = r.optional("description")
		r.check(units(c.info.About) <= maxAbout)
		c.info.Title = CleanName(c.info.Title)
		r.check(c.info.Title != "")
		_, c.hasAdminsOnly = f["admin_only_posting"]
		_, c.hasTorOnly = f["tor_only_group"]
		c.info.AdminsOnly, c.info.TorOnly = r.flag("admin_only_posting"), r.flag("tor_only_group")
		// Only pictures themselves count; a path names a file of another device.
		if data, ok := f["avatar_data"].(string); ok {
			_, good := pictureBytes(data)
			c.info.Avatar, c.hasAvatar = data, good
		}
		if data, ok := f["wallpaper_data"].(string); ok {
			if _, good := pictureBytes(data); good {
				c.info.Wallpaper, c.hasWallpaper = data, true
				if dim, ok := whole(f["wallpaper_dimming"]); ok && dim <= 100 {
					c.info.Dim = dim
				}
				c.info.Blur = r.flag("wallpaper_blur")
			}
		} else if path, ok := f["wallpaper_uri"].(string); ok && path == "" {
			c.hasWallpaper = true
		}
		if suite, ok := f["crypto_suite"].(string); ok && suite != Suite {
			return c, ErrSuite
		}
	default:
		return c, ErrKind
	}
	return c, r.err()
}

// allowed reports whether an author may make a control event now. The head and the
// epoch of the event are checked before.
func (s *State) allowed(by *Person, c control, e Event) bool {
	if !by.participates() {
		return false
	}
	target := s.People[c.device]
	if by.Device != s.Owner {
		// In this suite administrators of the Kotlin client remove members
		// themselves, and a successor claims the group. Nothing else comes from
		// anyone but the owner.
		if c.kind == OwnershipTransferred {
			ok, _ := s.claimed(by, c, e)
			return ok
		}
		if c.kind != MemberRemoved || by.Role != Administrator {
			return false
		}
	}
	switch c.kind {
	case MemberAdded:
		if target != nil && (target.Fingerprint != c.fingerprint) {
			return false
		}
		if c.status == Invited {
			return target == nil || target.Status == Left || target.Status == Banned
		}
		// Someone who was invited before this device joined is unknown here.
		return target == nil || target.Status == Invited || target.Status == Joining || target.Status == Left || target.Status == Banned
	case MemberRemoved:
		if c.device == by.Device {
			return c.voluntary && by.Device != s.Owner
		}
		need := RemoveMembers
		if c.status == Banned {
			need = BanMembers
		}
		return target != nil && target.Status != Left && target.Status != Banned && by.may(need) && by.above(target)
	case RoleChanged:
		return target.participates() && by.may(AssignRoles) && by.above(target) && rank(by.Role) > rank(c.role)
	case MemberRestricted:
		return target.participates() && by.may(RestrictMembers) && by.above(target)
	case GroupUpdated:
		return by.may(ManageInfo) && !(s.Info.TorOnly && c.hasTorOnly && !c.info.TorOnly)
	case OwnershipTransferred:
		return s.allowedTransfer(by, target, c.transition, e)
	}
	return false
}

func (s *State) anchor() string {
	if n := len(s.Lineage); n > 0 {
		return s.Lineage[n-1].ID()
	}
	owner := s.People[s.Owner]
	return RootAnchor(s.ID, owner.Fingerprint, owner.SigningKey)
}

func (s *State) allowedTransfer(by, target *Person, t Transition, e Event) bool {
	if by.Device != s.Owner || target == nil || target.Status != Active || target.Device == by.Device || rank(target.Role) < 1 {
		return false
	}
	for _, p := range s.People {
		if p.Status == Invited {
			return false
		}
	}
	return t.GroupID == s.ID && len(s.Lineage) < MaxTransitions && t.Sequence == int64(len(s.Lineage)+1) && t.PreviousAnchor == s.anchor() &&
		t.PreviousHead == s.Head && e.Target == t.ID() && t.OldFingerprint == by.Fingerprint && t.OldKey == by.SigningKey &&
		t.NewFingerprint == target.Fingerprint && t.NewKey == target.SigningKey && t.Verify(by.Key()) == nil
}

// applyControl makes a control event that was accepted.
func (s *State) applyControl(e Event) error {
	f := s.Content(e.ID)
	c, err := parseControl(e.Kind, f)
	if err != nil {
		return err
	}
	s.heads[e.ID] = s.Head
	s.children[s.Head] = e.ID
	s.Head = e.ID
	if e.Target != "" {
		s.Executed[e.Target] = true
	}
	if c.next > 0 {
		s.Epoch = c.next
		s.begun[c.next] = e.ID
	}
	p := s.People[c.device]
	switch c.kind {
	case MemberAdded:
		if p == nil {
			p = &Person{Device: c.device, Fingerprint: c.fingerprint}
			s.People[c.device] = p
		}
		p.Role, p.Permissions, p.Name = Member, DefaultPermissions(Member), CleanName(c.name)
		if c.status == Invited {
			p.Status, p.InvitedAt = Invited, e.Clock.Physical
			break
		}
		if p.SigningKey == "" {
			p.SigningKey = c.key
		}
		if p.Device != s.Local || p.Status != Joining {
			p.Status = Active
		}
		p.open(c.next)
	case MemberRemoved:
		if p == nil {
			break
		}
		p.Was, p.Until = nil, 0
		if p.participates() && c.last > 0 {
			p.Was, p.Until = &Rights{p.Role, p.Permissions, p.Status}, c.last
		}
		p.Status, p.Role, p.Permissions = c.status, leftRole, 0
		if c.status == Banned {
			p.Role = bannedRole
		}
		p.close(c.next)
	case RoleChanged:
		p.Role, p.Permissions, p.Status = c.role, c.permissions, Active
	case MemberRestricted:
		p.Role, p.Permissions, p.Status = Member, c.permissions, Restricted
		if c.permissions == DefaultPermissions(Member) {
			p.Status = Active
		}
	case OwnershipTransferred:
		old := s.People[s.Owner]
		old.Role, old.Permissions = Administrator, DefaultPermissions(Administrator)
		p.Role, p.Permissions, s.Owner = Owner, DefaultPermissions(Owner), p.Device
		s.Lineage = append(s.Lineage, c.transition)
		s.heirs = Heirs{}
	case GroupUpdated:
		s.Info.Title, s.Info.About = c.info.Title, c.info.About
		if c.hasAvatar {
			s.Info.Avatar = c.info.Avatar
		}
		if c.hasWallpaper {
			s.Info.Wallpaper, s.Info.Dim, s.Info.Blur = c.info.Wallpaper, c.info.Dim, c.info.Blur
		}
		if c.hasAdminsOnly {
			s.Info.AdminsOnly = c.info.AdminsOnly
		}
		s.Info.TorOnly = s.Info.TorOnly || c.info.TorOnly
	}
	return nil
}

// Proposal is a change that a member without the right to make it asks of the
// owner. It has only the fields of its action.
type Proposal struct {
	Action            string
	Device            string
	Status            Status
	Role              Role
	Permissions       Permission
	Info              Info
	Avatar, Wallpaper bool // Info has them
	SetAdminsOnly     bool
	SetTorOnly        bool
	Fingerprint, Name string
}

func parseProposal(kind Kind, f Fields) (Proposal, bool) {
	r := &reader{f: f}
	p := Proposal{Action: "remove"}
	if kind == System {
		p.Action = r.str("control_proposal")
	}
	status := func() {
		p.Status = Left
		if r.optional("status") == string(Banned) {
			p.Status = Banned
		}
	}
	switch p.Action {
	case "remove":
		p.Device = r.hash("member_device_id")
		status()
	case "leave":
		p.Device = r.hash("member_device_id")
	case "set_role":
		p.Device, p.Role = r.hash("member_device_id"), Role(r.str("role"))
	case "restrict":
		p.Device, p.Permissions = r.hash("member_device_id"), Permission(r.integer("permissions"))
	case "invite":
		p.Device, p.Fingerprint, p.Name = r.hash("member_device_id"), r.key32("fingerprint"), CleanName(r.text("peer_name", maxName))
		r.check(p.Device == DeviceID(p.Fingerprint) && p.Name != "")
	case "update_info":
		c, err := parseControl(GroupUpdated, f)
		if err != nil {
			return p, false
		}
		p.Info, p.Avatar, p.Wallpaper, p.SetAdminsOnly, p.SetTorOnly = c.info, c.hasAvatar, c.hasWallpaper, c.hasAdminsOnly, c.hasTorOnly
	default:
		return p, false
	}
	return p, !r.failed
}

// permits reports whether a member may ask for a change.
func (s *State) permits(by *Person, p Proposal) bool {
	if !by.participates() {
		return false
	}
	target := s.People[p.Device]
	switch p.Action {
	case "leave":
		return p.Device == by.Device && by.Device != s.Owner
	case "remove":
		need := RemoveMembers
		if p.Status == Banned {
			need = BanMembers
		}
		return target != nil && target.Status != Left && target.Status != Banned && by.may(need) && by.above(target)
	case "set_role":
		return target.participates() && by.may(AssignRoles) && by.above(target) && rank(by.Role) > rank(p.Role) &&
			slices.Contains([]Role{Administrator, Moderator, Member}, p.Role)
	case "restrict":
		return target.participates() && by.may(RestrictMembers) && by.above(target) && p.Permissions&^DefaultPermissions(Member) == 0
	case "invite":
		return by.may(InviteMembers) && (target == nil || target.Status == Left || target.Status == Banned)
	case "update_info":
		return by.may(ManageInfo) && !(s.Info.TorOnly && p.SetTorOnly && !p.Info.TorOnly)
	}
	return false
}

// Proposals returns the proposals the owner has not answered, with their events.
func (s *State) Proposals() map[string]Proposal {
	if !s.IsOwner() || s.Frozen != nil {
		return nil
	}
	out := map[string]Proposal{}
	for id, e := range s.Entries {
		if e.Verdict != Accepted || e.Buried || e.Event.Head != s.Head || s.Executed[id] || e.Event.Kind != System && e.Event.Kind != RemovalProposed {
			continue
		}
		if p, ok := parseProposal(e.Event.Kind, s.Content(id)); ok && s.permits(s.People[e.Event.Device], p) {
			out[id] = p
		}
	}
	return out
}

// hasLink finds what Kotlin takes for an external link.
func hasLink(text string) bool {
	lower := strings.ToLower(text)
	for _, scheme := range []string{"http://", "https://", "ftp://", "mailto:"} {
		for rest := lower; ; {
			i := strings.Index(rest, scheme)
			if i < 0 {
				break
			}
			rest = rest[i+len(scheme):]
			if rest != "" && !strings.ContainsAny(rest[:1], " \t\r\n\v\f<>{}[]") {
				return true
			}
		}
	}
	// Runs of the characters of a host name that nothing joins to a word.
	runes := []rune(lower)
	for i := 0; i < len(runes); {
		if !hostRune(runes[i]) {
			i++
			continue
		}
		start := i
		for i < len(runes) && hostRune(runes[i]) {
			i++
		}
		before := ' '
		if start > 0 {
			before = runes[start-1]
		}
		if before == '@' || before == '_' || wordRune(before) {
			continue
		}
		if hostName(string(runes[start:i])) {
			return true
		}
	}
	return false
}

func hostRune(r rune) bool {
	return r >= 'a' && r <= 'z' || r >= '0' && r <= '9' || r == '-' || r == '.'
}

func wordRune(r rune) bool {
	return unicode.IsLetter(r) || unicode.IsNumber(r)
}

// hostName reports whether a run begins with a domain: labels and a top level of
// letters. "www." needs none.
func hostName(run string) bool {
	run = strings.TrimLeft(run, "-.")
	if rest, ok := strings.CutPrefix(run, "www."); ok && rest != "" && rest[0] != '-' && rest[0] != '.' {
		return true
	}
	labels := strings.Split(run, ".")
	for i, label := range labels[:len(labels)-1] {
		if label == "" || label[0] == '-' || label[len(label)-1] == '-' || len(label) > 63 {
			return false
		}
		top := labels[i+1]
		letters := 0
		for letters < len(top) && top[letters] >= 'a' && top[letters] <= 'z' {
			letters++
		}
		if letters >= 2 || strings.HasPrefix(top, "xn--") && len(top) >= 6 {
			return true
		}
	}
	return false
}
