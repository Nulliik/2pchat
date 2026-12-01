package group

import (
	"crypto/ed25519"
	"encoding/base64"
	"encoding/json"
	"maps"
	"slices"
	"strconv"
	"strings"

	"twopchat/core/pkg/crypto"
)

const (
	TypeEvent             = "group_event_v1"
	TypeInvite            = "group_invite_v1"
	TypeInviteResponse    = "group_invite_response_v1"
	TypeKeyPackage        = "group_key_package_v1"
	TypeKeyRequest        = "group_key_request_v1"
	TypeRoster            = "group_roster_snapshot_v1"
	TypeStoreAck          = "group_store_ack_v1"
	TypeSyncRequest       = "group_sync_request_v1"
	TypeSyncBatch         = "group_sync_batch_v1"
	TypeAttachmentRequest = "group_attachment_request_v1"
	TypeAttachmentBlock   = "group_attachment_block_v1"
	TypeTyping            = "group_typing_v1"
)

const (
	MaxMembers     = 10_000 // in frames; this client keeps smaller groups
	MaxRosterPage  = 256
	maxRosterPages = (MaxMembers + MaxRosterPage - 1) / MaxRosterPage
	MaxSyncEvents  = 100
	MaxSyncCursors = 256
	MaxKeyEpochs   = 64
	MaxTransitions = 128
	MaxCIDs        = 4
	maxPicture     = 500_000
	maxBlock       = 720 << 10 / 4 * 3
	secretSize     = crypto.GroupAEADKeySize
)

// Frame is any frame of this package.
type Frame interface{ Fields() Fields }

// Parse reads a frame of any type.
func Parse(f Fields) (Frame, error) {
	kind, _ := f["type"].(string)
	switch kind {
	case TypeEvent:
		return check(ParseEvent(f))
	case TypeInvite:
		return check(ParseInvite(f))
	case TypeInviteResponse:
		return check(ParseInviteResponse(f))
	case TypeKeyPackage:
		return check(ParseKeyPackage(f))
	case TypeKeyRequest:
		return check(ParseKeyRequest(f))
	case TypeRoster:
		return check(ParseRosterPage(f))
	case TypeStoreAck:
		return check(ParseStoreAck(f))
	case TypeSyncRequest:
		return check(ParseSyncRequest(f))
	case TypeSyncBatch:
		return check(ParseSyncBatch(f))
	case TypeAttachmentRequest:
		return check(ParseAttachmentRequest(f))
	case TypeAttachmentBlock:
		return check(ParseAttachmentBlock(f))
	case TypeTyping:
		return check(ParseTyping(f))
	}
	return nil, ErrUnsupported
}

func check[T Frame](frame T, err error) (Frame, error) {
	if err != nil {
		return nil, err
	}
	return frame, nil
}

// Size returns the length of a frame on the wire.
func Size(f Fields) int {
	raw, err := json.Marshal(f)
	if err != nil {
		return MaxWire + 1
	}
	return len(raw)
}

// Role of a member.
type Role string

const (
	Owner          Role = "OWNER"
	Administrator  Role = "ADMINISTRATOR"
	Moderator      Role = "MODERATOR"
	Member         Role = "MEMBER"
	restrictedRole Role = "RESTRICTED"
	bannedRole     Role = "BANNED"
	leftRole       Role = "LEFT"
)

// Status of a member.
type Status string

const (
	Invited    Status = "INVITED"
	Active     Status = "ACTIVE"
	Restricted Status = "RESTRICTED"
	Banned     Status = "BANNED"
	Left       Status = "LEFT"
)

// Permission is one bit of a member's rights.
type Permission int64

const (
	PostMessages Permission = 1 << iota
	PostMedia
	AddReactions
	EditOwn
	DeleteOwn
	EditAny
	DeleteAny
	PinMessages
	ManageInfo
	InviteMembers
	RemoveMembers
	RestrictMembers
	BanMembers
	AssignRoles
	ManageLinks
	ViewLog
	PostLinks
	allPermissions Permission = 1<<17 - 1
)

// DefaultPermissions of a role.
func DefaultPermissions(role Role) Permission {
	member := PostMessages | PostMedia | PostLinks | AddReactions | EditOwn | DeleteOwn | InviteMembers
	switch role {
	case Owner, Administrator:
		return allPermissions
	case Moderator:
		return member | DeleteAny | PinMessages | RestrictMembers | BanMembers | ViewLog
	case Member:
		return member
	}
	return 0
}

// Transition is the certificate by which one owner hands the group to another.
type Transition struct {
	GroupID        string
	PreviousAnchor string
	Sequence       int64
	PreviousHead   string // or empty
	OldFingerprint string
	OldDevice      string
	OldKey         string
	NewFingerprint string
	NewDevice      string
	NewKey         string
	Created        int64
	Nonce          string
	Signature      string
}

func ParseTransition(f Fields) (Transition, error) {
	r := &reader{f: f}
	t := Transition{
		GroupID: r.token("group_id"), PreviousAnchor: r.hash("previous_owner_anchor"), Sequence: r.positive("lineage_sequence"),
		PreviousHead: r.optionalHash("previous_control_head"), Created: r.positive("created_at_ms"), Nonce: r.token("nonce"),
		OldKey: r.key32("old_owner_signing_key"), NewKey: r.key32("new_owner_signing_key"),
		Signature: r.data("signature", ed25519.SignatureSize),
	}
	t.OldFingerprint, t.OldDevice = r.identity("old_owner_fingerprint", "old_owner_device_id")
	t.NewFingerprint, t.NewDevice = r.identity("new_owner_fingerprint", "new_owner_device_id")
	r.check(t.Sequence <= MaxTransitions && t.OldFingerprint != t.NewFingerprint)
	if err := r.err(); err != nil {
		return Transition{}, err
	}
	return t, nil
}

func (t Transition) canonical() string {
	s := "2pchat-group-owner-transition-v1\n1\n" + netstring(t.GroupID) + netstring(t.PreviousAnchor) +
		strconv.FormatInt(t.Sequence, 10) + "\n" + netstring(t.PreviousHead)
	for _, v := range []string{t.OldFingerprint, t.OldDevice, t.OldKey, t.NewFingerprint, t.NewDevice, t.NewKey} {
		s += netstring(v)
	}
	return s + strconv.FormatInt(t.Created, 10) + "\n" + netstring(t.Nonce)
}

// ID is the anchor of the transition after this one.
func (t Transition) ID() string {
	return sum("2pchat-group-owner-transition-id-v1\x00" + t.canonical() + "\x00" + t.Signature)
}

// RootAnchor is the anchor of the first transition.
func RootAnchor(groupID, fingerprint, signingKey string) string {
	return sum("2pchat-group-owner-root-v1\n1\n" + netstring(groupID) + netstring(fingerprint) + netstring(DeviceID(fingerprint)) + netstring(signingKey))
}

func (t Transition) Verify(key ed25519.PublicKey) error {
	return verify(key, t.OldKey, t.canonical(), t.Signature)
}

func (t Transition) Sign(s Signer) (Transition, error) {
	t.OldKey = s.Public()
	var err error
	if t.Signature, err = s.sign(t.canonical()); err != nil {
		return Transition{}, ErrSignature
	}
	return ParseTransition(t.Fields())
}

func (t Transition) Fields() Fields {
	return Fields{
		"group_id": t.GroupID, "previous_owner_anchor": t.PreviousAnchor, "lineage_sequence": t.Sequence,
		"previous_control_head": orNil(t.PreviousHead), "old_owner_fingerprint": t.OldFingerprint, "old_owner_device_id": t.OldDevice,
		"old_owner_signing_key": t.OldKey, "new_owner_fingerprint": t.NewFingerprint, "new_owner_device_id": t.NewDevice,
		"new_owner_signing_key": t.NewKey, "created_at_ms": t.Created, "nonce": t.Nonce, "signature": t.Signature,
	}
}

// Invite is group_invite_v1. It carries the secret of the epoch.
type Invite struct {
	ID, GroupID, Title, About string
	Epoch                     int64
	Secret                    string // Base64
	Head                      string // or empty
	Cursors                   map[string]int64
	Transitions               []Transition
	Created                   int64
	RosterSize                int64
	Owner, Recipient          InviteMember
	Signature                 string
	Avatar, Wallpaper         string // Base64 of a picture, or empty

	// Not signed: whoever passes the invite on can change them.
	AdminsOnly, TorOnly bool
}

// InviteMember is the owner or the recipient. The recipient has no key yet.
type InviteMember struct {
	Fingerprint, Device, Name, SigningKey string
}

func ParseInvite(f Fields) (Invite, error) {
	r := &reader{f: f}
	r.frame(TypeInvite)
	in := Invite{
		ID: r.token("invite_id"), GroupID: r.token("group_id"), Title: r.text("title", maxName), About: r.optional("description"),
		Epoch: r.positive("epoch"), Secret: r.data("epoch_secret", secretSize), Head: r.optionalHash("control_head"),
		Cursors: r.cursors("history_cursors", MaxSyncCursors), Created: r.positive("created_at_ms"), RosterSize: r.integer("roster_size"),
		Signature: r.data("signature", ed25519.SignatureSize), AdminsOnly: r.flag("admin_only_posting"), TorOnly: r.flag("tor_only_group"),
	}
	r.check(units(in.About) <= maxAbout && in.RosterSize >= 2 && in.RosterSize <= MaxMembers)
	// Without this a title and a description could trade lines.
	r.check(!strings.ContainsAny(in.Title, "\r\n"))
	if r.f["owner_transitions"] != nil {
		for _, item := range r.list("owner_transitions", 0, MaxTransitions) {
			t, err := ParseTransition(item.f)
			if err != nil {
				r.fail()
				break
			}
			in.Transitions = append(in.Transitions, t)
		}
	}
	owner, key := r.key32("owner_fingerprint"), r.key32("sender_signing_key")
	r.check(r.str("sender_fingerprint") == owner && r.str("coordinator_fingerprint") == owner)
	for _, item := range r.list("members", 2, 2) {
		var m InviteMember
		m.Fingerprint, m.Device = item.identity("fingerprint", "device_id")
		m.Name = item.text("peer_name", maxName)
		role, status := item.str("role"), item.str("status")
		if m.SigningKey = item.optional("signing_key"); m.SigningKey != "" {
			item.key32("signing_key")
		}
		switch {
		case role == string(Owner) && status == string(Active):
			in.Owner = m
		case role == string(Member) && status == string(Invited):
			in.Recipient = m
		default:
			item.fail()
		}
		r.check(!item.failed)
	}
	r.check(in.Owner.Fingerprint == owner && in.Owner.SigningKey == key && in.Recipient.Fingerprint != "" && in.Recipient.Fingerprint != owner)
	// A picture without its mark is not covered by the signature.
	for name, to := range map[string]*string{"group_avatar": &in.Avatar, "group_wallpaper": &in.Wallpaper} {
		if r.flag(name + "_signed") {
			*to = r.bounded(name+"_data", 1, maxPicture)
		}
	}
	if err := r.suite("crypto_suite"); err != nil {
		return Invite{}, err
	}
	return in, nil
}

func (in Invite) canonical() string {
	owner := in.Owner.Fingerprint
	s := lines("2pchat-group-invite-signature-v1", version, in.ID, in.GroupID, in.Title, in.About, in.Epoch, in.Secret,
		owner, owner, in.Owner.SigningKey, owner, in.Head) + "\n"
	for _, device := range slices.Sorted(maps.Keys(in.Cursors)) {
		s += device + "=" + strconv.FormatInt(in.Cursors[device], 10) + "\n"
	}
	s += strconv.Itoa(len(in.Transitions)) + "\n"
	for _, t := range in.Transitions {
		s += t.canonical() + t.Signature + "\n"
	}
	s += lines(in.Created, in.RosterSize, Suite) + "\n"
	for _, m := range in.members() {
		s += strings.Join([]string{m.Fingerprint, strings.ReplaceAll(m.Name, "|", ""), m.Device, m.SigningKey, m.role, m.status}, "|") + "\n"
	}
	if in.Avatar != "" {
		s += "group_avatar_signed=v1\ngroup_avatar_data=" + in.Avatar + "\n"
	}
	if in.Wallpaper != "" {
		s += "group_wallpaper_signed=v1\ngroup_wallpaper_data=" + in.Wallpaper + "\n"
	}
	return s
}

type inviteRow struct {
	InviteMember
	role, status string
}

func (in Invite) members() []inviteRow {
	rows := []inviteRow{{in.Owner, string(Owner), string(Active)}, {in.Recipient, string(Member), string(Invited)}}
	slices.SortFunc(rows, func(a, b inviteRow) int { return strings.Compare(a.Fingerprint, b.Fingerprint) })
	return rows
}

// Verify checks the signature with the owner's key.
func (in Invite) Verify(key ed25519.PublicKey) error {
	return verify(key, in.Owner.SigningKey, in.canonical(), in.Signature)
}

func (in Invite) Sign(s Signer) (Invite, error) {
	in.Owner.SigningKey = s.Public()
	var err error
	if in.Signature, err = s.sign(in.canonical()); err != nil {
		return Invite{}, ErrSignature
	}
	return ParseInvite(in.Fields())
}

func (in Invite) Fields() Fields {
	owner := in.Owner.Fingerprint
	cursors := Fields{}
	for device, n := range in.Cursors {
		cursors[device] = n
	}
	transitions, members := []any{}, []any{}
	for _, t := range in.Transitions {
		transitions = append(transitions, t.Fields())
	}
	for _, m := range in.members() {
		members = append(members, Fields{"fingerprint": m.Fingerprint, "peer_name": m.Name, "device_id": m.Device,
			"signing_key": m.SigningKey, "role": m.role, "status": m.status})
	}
	f := Fields{
		"type": TypeInvite, "version": version, "invite_id": in.ID, "group_id": in.GroupID, "title": in.Title, "description": in.About,
		"admin_only_posting": in.AdminsOnly, "epoch": in.Epoch, "epoch_secret": in.Secret, "owner_fingerprint": owner,
		"sender_fingerprint": owner, "sender_signing_key": in.Owner.SigningKey, "coordinator_fingerprint": owner,
		"control_head": orNil(in.Head), "history_cursors": cursors, "owner_transitions": transitions, "created_at_ms": in.Created,
		"roster_size": in.RosterSize, "crypto_suite": Suite, "members": members, "signature": in.Signature,
	}
	if in.TorOnly {
		f["tor_only_group"] = true
	}
	for name, picture := range map[string]string{"group_avatar": in.Avatar, "group_wallpaper": in.Wallpaper} {
		if picture != "" {
			f[name+"_data"], f[name+"_signed"] = picture, true
		}
	}
	return f
}

// InviteResponse is group_invite_response_v1.
type InviteResponse struct {
	InviteID, GroupID              string
	Accepted                       bool
	Fingerprint, Device, Name, Key string
	Created                        int64
	SupportsV2                     bool
	Signature                      string
}

func ParseInviteResponse(f Fields) (InviteResponse, error) {
	r := &reader{f: f}
	r.frame(TypeInviteResponse)
	_, present := f["accepted"].(bool)
	r.check(present)
	a := InviteResponse{
		InviteID: r.token("invite_id"), GroupID: r.token("group_id"), Accepted: r.flag("accepted"), Name: r.text("member_peer_name", maxName),
		Key: r.key32("member_signing_key"), Created: r.positive("created_at_ms"), SupportsV2: r.flag("supports_v2"),
		Signature: r.data("signature", ed25519.SignatureSize),
	}
	a.Fingerprint, a.Device = r.identity("member_fingerprint", "member_device_id")
	if err := r.err(); err != nil {
		return InviteResponse{}, err
	}
	return a, nil
}

func (a InviteResponse) canonical() string {
	s := lines("2pchat-group-invite-response-v1", version, a.InviteID, a.GroupID, a.Accepted, a.Fingerprint, a.Name, a.Device, a.Key, a.Created)
	if a.SupportsV2 {
		s += "\nsupports_v2=true"
	}
	return s
}

func (a InviteResponse) Verify(key ed25519.PublicKey) error {
	return verify(key, a.Key, a.canonical(), a.Signature)
}

func (a InviteResponse) Sign(s Signer) (InviteResponse, error) {
	a.Key, a.Device, a.SupportsV2 = s.Public(), DeviceID(a.Fingerprint), false
	var err error
	if a.Signature, err = s.sign(a.canonical()); err != nil {
		return InviteResponse{}, ErrSignature
	}
	return ParseInviteResponse(a.Fields())
}

func (a InviteResponse) Fields() Fields {
	f := Fields{"type": TypeInviteResponse, "version": version, "invite_id": a.InviteID, "group_id": a.GroupID, "accepted": a.Accepted,
		"member_fingerprint": a.Fingerprint, "member_peer_name": a.Name, "member_device_id": a.Device, "member_signing_key": a.Key,
		"created_at_ms": a.Created, "signature": a.Signature}
	if a.SupportsV2 {
		f["supports_v2"] = true
	}
	return f
}

// KeyPackage is group_key_package_v1: the secret of an epoch for one member.
type KeyPackage struct {
	GroupID             string
	Epoch               int64
	Secret              string // Base64
	Recipient           string // device
	Head                string // control event that began the epoch
	Fingerprint, Device string // of the sender
	Key                 string
	Created             int64
	Signature           string
	RosterHash          string // or empty
	Suite               string // or empty
}

func ParseKeyPackage(f Fields) (KeyPackage, error) {
	r := &reader{f: f}
	r.frame(TypeKeyPackage)
	k := KeyPackage{
		GroupID: r.token("group_id"), Epoch: r.positive("epoch"), Secret: r.data("epoch_secret", secretSize), Recipient: r.hash("recipient_device_id"),
		Head: r.hash("control_head"), Key: r.key32("sender_signing_key"), Created: r.positive("created_at_ms"),
		Signature: r.data("signature", ed25519.SignatureSize), RosterHash: r.optionalHash("roster_hash"), Suite: r.optional("suite"),
	}
	k.Fingerprint, k.Device = r.identity("sender_fingerprint", "sender_device_id")
	if err := r.err(); err != nil {
		return KeyPackage{}, err
	}
	if k.Suite != "" && k.Suite != Suite {
		return KeyPackage{}, ErrSuite
	}
	return k, nil
}

func (k KeyPackage) canonical() string {
	s := lines("2pchat-group-key-package-v1", version, k.GroupID, k.Epoch, k.Secret, k.Recipient, k.Head, k.Fingerprint, k.Device, k.Key, k.Created)
	if k.RosterHash != "" {
		s += "\nroster_hash=" + k.RosterHash
	}
	if k.Suite != "" {
		s += "\nsuite=" + k.Suite
	}
	return s
}

func (k KeyPackage) Verify(key ed25519.PublicKey) error {
	return verify(key, k.Key, k.canonical(), k.Signature)
}

func (k KeyPackage) Sign(s Signer) (KeyPackage, error) {
	k.Key, k.Device = s.Public(), DeviceID(k.Fingerprint)
	var err error
	if k.Signature, err = s.sign(k.canonical()); err != nil {
		return KeyPackage{}, ErrSignature
	}
	return ParseKeyPackage(k.Fields())
}

func (k KeyPackage) Fields() Fields {
	f := Fields{"type": TypeKeyPackage, "version": version, "group_id": k.GroupID, "epoch": k.Epoch, "epoch_secret": k.Secret,
		"recipient_device_id": k.Recipient, "control_head": k.Head, "sender_fingerprint": k.Fingerprint, "sender_device_id": k.Device,
		"sender_signing_key": k.Key, "created_at_ms": k.Created, "signature": k.Signature}
	if k.RosterHash != "" {
		f["roster_hash"] = k.RosterHash
	}
	if k.Suite != "" {
		f["suite"] = k.Suite
	}
	return f
}

// KeyRequest is group_key_request_v1.
type KeyRequest struct {
	ID, GroupID, Device string
	Epochs              []int64
	Created             int64
	Signature           string
}

func ParseKeyRequest(f Fields) (KeyRequest, error) {
	r := &reader{f: f}
	r.frame(TypeKeyRequest)
	q := KeyRequest{
		ID: r.token("request_id"), GroupID: r.token("group_id"), Device: r.hash("requester_device_id"), Created: r.positive("created_at_ms"),
		Signature: r.data("signature", ed25519.SignatureSize),
	}
	items, ok := f["requested_epochs"].([]any)
	r.check(ok && len(items) >= 1 && len(items) <= MaxKeyEpochs)
	if r.failed {
		return KeyRequest{}, ErrFrame
	}
	for _, item := range items {
		n, ok := whole(item)
		r.check(ok && n > 0 && !slices.Contains(q.Epochs, n))
		q.Epochs = append(q.Epochs, n)
	}
	slices.Sort(q.Epochs)
	if err := r.err(); err != nil {
		return KeyRequest{}, err
	}
	return q, nil
}

func (q KeyRequest) canonical() string {
	epochs := make([]string, 0, len(q.Epochs))
	for _, n := range q.Epochs {
		epochs = append(epochs, strconv.FormatInt(n, 10))
	}
	return lines("2pchat-group-key-request-v1", version, q.ID, q.GroupID, q.Device, strings.Join(epochs, ","), q.Created)
}

// Verify checks the signature; the frame does not name a key.
func (q KeyRequest) Verify(key ed25519.PublicKey) error {
	return verify(key, encodeKey(key), q.canonical(), q.Signature)
}

func (q KeyRequest) Sign(s Signer) (KeyRequest, error) {
	slices.Sort(q.Epochs)
	var err error
	if q.Signature, err = s.sign(q.canonical()); err != nil {
		return KeyRequest{}, ErrSignature
	}
	return ParseKeyRequest(q.Fields())
}

func (q KeyRequest) Fields() Fields {
	epochs := make([]any, 0, len(q.Epochs))
	for _, n := range q.Epochs {
		epochs = append(epochs, n)
	}
	return Fields{"type": TypeKeyRequest, "version": version, "request_id": q.ID, "group_id": q.GroupID, "requester_device_id": q.Device,
		"requested_epochs": epochs, "created_at_ms": q.Created, "signature": q.Signature}
}

func encodeKey(key ed25519.PublicKey) string { return base64.StdEncoding.EncodeToString(key) }

// RosterMember is one row of a roster.
type RosterMember struct {
	Device, Fingerprint, Name, Peer, SigningKey string
	Role                                        Role
	Permissions                                 Permission
	Status                                      Status
	Joined                                      int64
	Removed                                     int64 // epoch, or 0
	Sequence                                    int64
	Created, Updated                            int64
}

// RosterPage is group_roster_snapshot_v1.
type RosterPage struct {
	Recipient, GroupID, Head string
	Epoch                    int64
	Page, Pages              int64
	Fingerprint, Device, Key string // of the owner
	Created                  int64
	Members                  []RosterMember // by device
	Signature                string
}

func ParseRosterPage(f Fields) (RosterPage, error) {
	r := &reader{f: f}
	r.frame(TypeRoster)
	p := RosterPage{
		Recipient: r.hash("recipient_device_id"), GroupID: r.token("group_id"), Head: r.hash("control_head"), Epoch: r.positive("epoch"),
		Page: r.integer("page_index"), Pages: r.positive("total_pages"), Key: r.key32("owner_signing_key"), Created: r.positive("created_at_ms"),
		Signature: r.data("signature", ed25519.SignatureSize),
	}
	p.Fingerprint, p.Device = r.identity("owner_fingerprint", "owner_device_id")
	r.check(p.Pages <= maxRosterPages && p.Page < p.Pages)
	seen := map[string]bool{}
	for _, item := range r.list("members", 1, MaxRosterPage) {
		m := RosterMember{
			Name: item.text("display_name", maxName), Peer: item.text("peer_name", maxName), SigningKey: item.key32("signing_key"),
			Role: Role(item.str("role")), Permissions: Permission(item.integer("permissions")), Status: Status(item.str("status")),
			Joined: item.positive("joined_epoch"), Removed: item.optionalInteger("removed_epoch"), Sequence: item.integer("last_author_sequence"),
			Created: item.positive("created_at_ms"), Updated: item.positive("updated_at_ms"),
		}
		m.Fingerprint, m.Device = item.identity("fingerprint", "device_id")
		item.check(!seen[m.Device] && m.Permissions&^allPermissions == 0 && m.Joined <= p.Epoch && m.Updated >= m.Created && m.sound())
		item.check(item.f["removed_epoch"] == nil || m.Removed >= m.Joined && m.Removed <= p.Epoch)
		isOwner := m.Device == p.Device
		item.check(isOwner == (m.Role == Owner) && (!isOwner || m.SigningKey == p.Key && m.Status == Active))
		seen[m.Device] = true
		if item.failed {
			r.fail()
			break
		}
		p.Members = append(p.Members, m)
	}
	if err := r.err(); err != nil {
		return RosterPage{}, err
	}
	slices.SortFunc(p.Members, func(a, b RosterMember) int { return strings.Compare(a.Device, b.Device) })
	return p, nil
}

// sound reports whether role, status and end of membership agree.
func (m RosterMember) sound() bool {
	switch m.Status {
	case Invited:
		return m.Role == Member && m.Removed == 0
	case Active:
		return (m.Role == Owner || m.Role == Administrator || m.Role == Moderator || m.Role == Member) && m.Removed == 0
	case Restricted:
		return (m.Role == Member || m.Role == restrictedRole) && m.Removed == 0
	case Banned:
		return m.Role == bannedRole && m.Removed > 0 && m.Permissions == 0
	case Left:
		return m.Role == leftRole && m.Removed > 0 && m.Permissions == 0
	}
	return false
}

func (p RosterPage) canonical() string {
	q := func(values ...string) (s string) {
		for _, v := range values {
			s += quote(v) + "\n"
		}
		return s
	}
	var b strings.Builder
	b.WriteString("2pchat-group-roster-snapshot-signature-v1\n1\n" + q(p.Recipient, p.GroupID, p.Head) + lines(p.Epoch, p.Page, p.Pages) + "\n" +
		q(p.Fingerprint, p.Device, p.Key) + lines(p.Created, len(p.Members)) + "\n")
	for _, m := range p.Members {
		removed := m.Removed
		if removed == 0 {
			removed = -1
		}
		b.WriteString(q(m.Device, m.Fingerprint, m.Name, m.Peer, m.SigningKey))
		b.WriteString(lines(string(m.Role), int64(m.Permissions), string(m.Status), m.Joined, removed, m.Sequence, m.Created, m.Updated) + "\n")
	}
	return b.String()
}

func (p RosterPage) Verify(key ed25519.PublicKey) error {
	return verify(key, p.Key, p.canonical(), p.Signature)
}

func (p RosterPage) Sign(s Signer) (RosterPage, error) {
	p.Key, p.Device = s.Public(), DeviceID(p.Fingerprint)
	slices.SortFunc(p.Members, func(a, b RosterMember) int { return strings.Compare(a.Device, b.Device) })
	var err error
	if p.Signature, err = s.sign(p.canonical()); err != nil {
		return RosterPage{}, ErrSignature
	}
	return ParseRosterPage(p.Fields())
}

func (p RosterPage) Fields() Fields {
	members := make([]any, 0, len(p.Members))
	for _, m := range p.Members {
		var removed any
		if m.Removed > 0 {
			removed = m.Removed
		}
		members = append(members, Fields{"device_id": m.Device, "fingerprint": m.Fingerprint, "display_name": m.Name, "peer_name": m.Peer,
			"signing_key": m.SigningKey, "role": string(m.Role), "permissions": int64(m.Permissions), "status": string(m.Status),
			"joined_epoch": m.Joined, "removed_epoch": removed, "last_author_sequence": m.Sequence, "created_at_ms": m.Created, "updated_at_ms": m.Updated})
	}
	return Fields{"type": TypeRoster, "version": version, "recipient_device_id": p.Recipient, "group_id": p.GroupID, "control_head": p.Head,
		"epoch": p.Epoch, "page_index": p.Page, "total_pages": p.Pages, "owner_fingerprint": p.Fingerprint, "owner_device_id": p.Device,
		"owner_signing_key": p.Key, "created_at_ms": p.Created, "members": members, "signature": p.Signature}
}

// StoreAck is group_store_ack_v1: the recipient holds the event.
type StoreAck struct {
	GroupID, EventID, Recipient string
	Received                    int64
}

func ParseStoreAck(f Fields) (StoreAck, error) {
	r := &reader{f: f}
	r.frame(TypeStoreAck)
	a := StoreAck{r.token("group_id"), r.token("event_id"), r.hash("recipient_device_id"), r.integer("received_at_ms")}
	if err := r.err(); err != nil {
		return StoreAck{}, err
	}
	return a, nil
}

func (a StoreAck) Fields() Fields {
	return Fields{"type": TypeStoreAck, "version": version, "group_id": a.GroupID, "event_id": a.EventID, "recipient_device_id": a.Recipient, "received_at_ms": a.Received}
}

// SyncRequest is group_sync_request_v1. Signature may be empty.
type SyncRequest struct {
	ID, GroupID, Device string
	Cursors             map[string]int64
	Created             int64
	SupportsV2          bool
	Signature           string
}

func ParseSyncRequest(f Fields) (SyncRequest, error) {
	r := &reader{f: f}
	r.frame(TypeSyncRequest)
	q := SyncRequest{
		ID: r.token("request_id"), GroupID: r.token("group_id"), Device: r.hash("requester_device_id"), Cursors: r.cursors("cursors", MaxSyncCursors),
		Created: r.optionalInteger("created_at_ms"), SupportsV2: r.flag("supports_v2"), Signature: r.optional("signature"),
	}
	if q.Signature != "" {
		r.data("signature", ed25519.SignatureSize)
	}
	r.check(!q.SupportsV2 || q.Signature != "")
	if err := r.err(); err != nil {
		return SyncRequest{}, err
	}
	return q, nil
}

func (q SyncRequest) canonical() string {
	cursors := make([]string, 0, len(q.Cursors))
	for _, device := range slices.Sorted(maps.Keys(q.Cursors)) {
		cursors = append(cursors, device+":"+strconv.FormatInt(q.Cursors[device], 10))
	}
	s := lines("2pchat-group-sync-request-v1", version, q.ID, q.GroupID, q.Device, q.Created, strings.Join(cursors, ","))
	if q.SupportsV2 {
		s += "\nsupports_v2=true"
	}
	return s
}

func (q SyncRequest) Verify(key ed25519.PublicKey) error {
	return verify(key, encodeKey(key), q.canonical(), q.Signature)
}

func (q SyncRequest) Sign(s Signer) (SyncRequest, error) {
	q.SupportsV2 = false
	var err error
	if q.Signature, err = s.sign(q.canonical()); err != nil {
		return SyncRequest{}, ErrSignature
	}
	return ParseSyncRequest(q.Fields())
}

func (q SyncRequest) Fields() Fields {
	cursors := Fields{}
	for device, n := range q.Cursors {
		cursors[device] = n
	}
	f := Fields{"type": TypeSyncRequest, "version": version, "request_id": q.ID, "group_id": q.GroupID, "requester_device_id": q.Device,
		"created_at_ms": q.Created, "cursors": cursors}
	if q.SupportsV2 {
		f["supports_v2"] = true
	}
	if q.Signature != "" {
		f["signature"] = q.Signature
	}
	return f
}

// SyncBatch is group_sync_batch_v1. Events are those that could be read; Skipped
// counts the others, so that one bad event does not hide the rest.
type SyncBatch struct {
	ID, GroupID string
	Events      []Event
	Skipped     int
	More        bool
}

func ParseSyncBatch(f Fields) (SyncBatch, error) {
	r := &reader{f: f}
	r.frame(TypeSyncBatch)
	b := SyncBatch{ID: r.token("request_id"), GroupID: r.token("group_id"), More: r.flag("has_more")}
	for _, item := range r.list("events", 0, MaxSyncEvents) {
		e, err := ParseEvent(item.f)
		if err != nil || e.GroupID != b.GroupID {
			b.Skipped++
			continue
		}
		b.Events = append(b.Events, e)
	}
	if err := r.err(); err != nil {
		return SyncBatch{}, err
	}
	return b, nil
}

func (b SyncBatch) Fields() Fields {
	events := make([]any, 0, len(b.Events))
	for _, e := range b.Events {
		events = append(events, e.Fields())
	}
	return Fields{"type": TypeSyncBatch, "version": version, "request_id": b.ID, "group_id": b.GroupID, "has_more": b.More, "events": events}
}

// AttachmentRequest is group_attachment_request_v1.
type AttachmentRequest struct {
	ID, GroupID, EventID, Device string
	CIDs                         []string
}

func ParseAttachmentRequest(f Fields) (AttachmentRequest, error) {
	r := &reader{f: f}
	r.frame(TypeAttachmentRequest)
	q := AttachmentRequest{r.token("request_id"), r.token("group_id"), r.hash("event_id"), r.hash("requester_device_id"), r.strs("cids", 1, MaxCIDs)}
	for i, cid := range q.CIDs {
		r.check(validHash(cid) && !slices.Contains(q.CIDs[:i], cid))
	}
	if err := r.err(); err != nil {
		return AttachmentRequest{}, err
	}
	return q, nil
}

func (q AttachmentRequest) Fields() Fields {
	cids := make([]any, 0, len(q.CIDs))
	for _, cid := range q.CIDs {
		cids = append(cids, cid)
	}
	return Fields{"type": TypeAttachmentRequest, "version": version, "request_id": q.ID, "group_id": q.GroupID, "event_id": q.EventID,
		"requester_device_id": q.Device, "cids": cids}
}

// AttachmentBlock is group_attachment_block_v1.
type AttachmentBlock struct {
	ID, GroupID, Device, CID string
	Data                     []byte
}

// ParseAttachmentBlock checks that the block is the one its name says.
func ParseAttachmentBlock(f Fields) (AttachmentBlock, error) {
	r := &reader{f: f}
	r.frame(TypeAttachmentBlock)
	b := AttachmentBlock{ID: r.token("request_id"), GroupID: r.token("group_id"), Device: r.hash("sender_device_id"), CID: r.hash("cid")}
	b.Data, _ = unbase64(r.bounded("ciphertext", 16, maxBlock))
	r.check(sum(string(b.Data)) == b.CID)
	if err := r.err(); err != nil {
		return AttachmentBlock{}, err
	}
	return b, nil
}

func (b AttachmentBlock) Fields() Fields {
	return Fields{"type": TypeAttachmentBlock, "version": version, "request_id": b.ID, "group_id": b.GroupID, "sender_device_id": b.Device,
		"cid": b.CID, "ciphertext": base64.StdEncoding.EncodeToString(b.Data)}
}

// TypingNote is group_typing_v1.
type TypingNote struct {
	GroupID, Device string
	On              bool
	At              int64
}

func ParseTyping(f Fields) (TypingNote, error) {
	r := &reader{f: f}
	r.frame(TypeTyping)
	n := TypingNote{r.token("group_id"), r.hash("device_id"), r.flag("is_typing"), r.optionalInteger("timestamp")}
	if err := r.err(); err != nil {
		return TypingNote{}, err
	}
	return n, nil
}

// Fields leaves out the name that Kotlin adds: it is taken from the roster.
func (n TypingNote) Fields() Fields {
	return Fields{"type": TypeTyping, "version": version, "group_id": n.GroupID, "device_id": n.Device, "display_name": "", "is_typing": n.On, "timestamp": n.At}
}
