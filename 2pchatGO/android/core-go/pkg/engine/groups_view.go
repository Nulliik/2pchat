package engine

import (
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"slices"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"twopchat/core/pkg/group"
)

// What the application sees of groups. No key and no frame is in it.

const (
	maxGroupPage   = 100
	maxGroupUnread = 999
	maxGroupFound  = 200
	previewRunes   = 160
	maxGroupLog    = 200
)

// GroupSummary is a row of the list of groups.
type GroupSummary struct {
	ID      string     `json:"id"`
	Title   string     `json:"title"`
	Avatar  string     `json:"avatar,omitempty"` // changes with the picture
	Members int        `json:"members"`
	State   string     `json:"state"`
	Role    string     `json:"role,omitempty"`
	Unread  int        `json:"unread,omitempty"`
	Mention bool       `json:"mention,omitempty"`
	Muted   bool       `json:"muted,omitempty"`
	Last    *GroupPost `json:"last,omitempty"`
	Time    int64      `json:"time,omitempty"`
	// What this device may do now.
	CanPost  bool `json:"canPost,omitempty"`
	CanMedia bool `json:"canMedia,omitempty"`
}

// States of a group.
const (
	GroupActive  = "active"
	GroupJoining = "joining"
	GroupLeft    = "left"
	GroupBanned  = "banned"
	GroupFrozen  = "frozen"
	GroupBroken  = "broken" // the store is damaged or cannot be written
)

// GroupMember is one row of the members.
type GroupMember struct {
	Fingerprint string `json:"fingerprint"`
	Name        string `json:"name"`
	Role        string `json:"role"`
	Status      string `json:"status"`
	Rights      int64  `json:"rights"`
	Me          bool   `json:"me,omitempty"`
	Suspect     bool   `json:"suspect,omitempty"`
	Reachable   bool   `json:"reachable,omitempty"`
	// What this device may do with the member.
	CanRemove   bool `json:"canRemove,omitempty"`
	CanBan      bool `json:"canBan,omitempty"`
	CanRole     bool `json:"canRole,omitempty"`
	CanRestrict bool `json:"canRestrict,omitempty"`
}

// GroupDetails is all about one group but its messages.
type GroupDetails struct {
	GroupSummary
	About      string        `json:"about,omitempty"`
	Wallpaper  string        `json:"wallpaper,omitempty"` // changes with the picture
	Dim        int64         `json:"dim,omitempty"`
	Blur       bool          `json:"blur,omitempty"`
	AdminsOnly bool          `json:"adminsOnly,omitempty"`
	TorOnly    bool          `json:"torOnly,omitempty"`
	Tor        bool          `json:"tor,omitempty"`
	Frozen     string        `json:"frozen,omitempty"`
	Pinned     string        `json:"pinned,omitempty"`
	Read       string        `json:"read,omitempty"`
	People     []GroupMember `json:"people"`
	Waiting    int           `json:"waiting,omitempty"` // wishes that the owner has yet to carry out
	CanReact   bool          `json:"canReact,omitempty"`
	CanPin     bool          `json:"canPin,omitempty"`
	CanInvite  bool          `json:"canInvite,omitempty"`
	CanInfo    bool          `json:"canInfo,omitempty"`
	Receipts   bool          `json:"receipts,omitempty"`
	Successor  *GroupHeir    `json:"successor,omitempty"`
}

// GroupReaction is an emoji under a message.
type GroupReaction struct {
	Emoji string   `json:"emoji"`
	Mine  bool     `json:"mine,omitempty"`
	By    []string `json:"by"`
}

// GroupOption of a poll.
type GroupOption struct {
	Text  string   `json:"text"`
	Mine  bool     `json:"mine,omitempty"`
	Votes int      `json:"votes"`
	By    []string `json:"by"` // empty in an anonymous poll
}

// GroupAttachment of a message.
type GroupAttachment struct {
	Name string `json:"name"`
	Mime string `json:"mime,omitempty"`
	Size int64  `json:"size"`
	Have int64  `json:"have"`
}

// GroupPost is a message as it is now.
type GroupPost struct {
	ID        string            `json:"id"`
	From      string            `json:"from"`
	Name      string            `json:"name"`
	Kind      string            `json:"kind"`
	Text      string            `json:"text,omitempty"`
	Time      int64             `json:"time"`
	Mine      bool              `json:"mine,omitempty"`
	Edited    bool              `json:"edited,omitempty"`
	EditedBy  string            `json:"editedBy,omitempty"` // name
	Deleted   bool              `json:"deleted,omitempty"`
	ReplyTo   string            `json:"replyTo,omitempty"`
	ReplyName string            `json:"replyName,omitempty"`
	ReplyText string            `json:"replyText,omitempty"`
	ReplyKind string            `json:"replyKind,omitempty"`
	Reactions []GroupReaction   `json:"reactions,omitempty"`
	Options   []GroupOption     `json:"options,omitempty"`
	Anonymous bool              `json:"anonymous,omitempty"`
	Files     []GroupAttachment `json:"files,omitempty"`
	Fetching  bool              `json:"fetching,omitempty"`
	Pinned    bool              `json:"pinned,omitempty"`
	State     string            `json:"state,omitempty"` // of an own one
	Pending   int               `json:"pending,omitempty"`
	ReadBy    []string          `json:"readBy,omitempty"` // fingerprints
	CanEdit   bool              `json:"canEdit,omitempty"`
	CanDelete bool              `json:"canDelete,omitempty"`
}

// States of an own message.
const (
	GroupWaiting = "waiting" // for the secret of the epoch
	GroupSending = "sending"
	GroupSent    = "sent"
	GroupRead    = "read"
)

func pictureMark(data string) string {
	if data == "" {
		return ""
	}
	h := sha256.Sum256([]byte(data))
	return hex.EncodeToString(h[:8])
}

func (r *groupRun) stateName() string {
	s := r.st.S
	switch {
	case r.failed || r.st.Damaged:
		return GroupBroken
	case s.Me() == nil || s.Me().Status == group.Left:
		return GroupLeft
	case s.Me().Status == group.Banned:
		return GroupBanned
	case s.Frozen != nil:
		return GroupFrozen
	case s.Me().Status == group.Joining:
		return GroupJoining
	}
	return GroupActive
}

// Groups returns the groups of this device.
func (e *Engine) Groups() []GroupSummary {
	out := []GroupSummary{}
	for _, r := range e.hub().runs() {
		r.mu.Lock()
		if !r.closed && !r.st.Local.Hidden && r.st.S.Owner != "" {
			out = append(out, r.summary())
		}
		r.mu.Unlock()
	}
	slices.SortFunc(out, func(a, b GroupSummary) int {
		if a.Time != b.Time {
			return int(min(max(b.Time-a.Time, -1), 1))
		}
		return strings.Compare(a.ID, b.ID)
	})
	return out
}

// GroupList is all that the list of groups shows.
type GroupList struct {
	On      bool           `json:"on"`
	Groups  []GroupSummary `json:"groups"`
	Invites []GroupInvite  `json:"invites"`
	Damaged int            `json:"damaged,omitempty"` // stores that could not be opened
}

// GroupList returns the groups and the invites.
func (e *Engine) GroupList() *GroupList {
	out := &GroupList{On: e.hub() != nil, Groups: e.Groups(), Invites: e.GroupInvites()}
	if e.hub() != nil {
		e.hub().mu.Lock()
		out.Damaged = e.hub().damaged
		e.hub().mu.Unlock()
	}
	return out
}

func (r *groupRun) summary() GroupSummary {
	s := r.st.S
	out := GroupSummary{ID: r.id, Title: s.Info.Title, Avatar: pictureMark(s.Info.Avatar), Members: len(s.Participants()), State: r.stateName(), Muted: r.st.Local.Muted,
		CanPost: s.CanPost(group.PostMessages), CanMedia: s.CanPost(group.PostMedia)}
	if me := s.Me(); me != nil {
		out.Role = string(me.Role)
	}
	for i := len(s.Order) - 1; i >= 0; i-- {
		id := s.Order[i]
		if i == len(s.Order)-1 {
			m := r.message(id, false)
			m.Text = clip(m.Text)
			out.Last, out.Time = &m, m.Time
		}
		if id == r.st.Local.Read || out.Unread >= maxGroupUnread {
			break
		}
		e := s.Entries[id]
		if e.Event.Device == s.Local {
			break // who writes has read what is above
		}
		if !e.Buried {
			out.Unread++
			out.Mention = out.Mention || r.mentions(id)
		}
	}
	if out.Time == 0 {
		if head := s.Entries[s.Head]; head != nil {
			out.Time = head.Event.Clock.Physical
		}
	}
	return out
}

// mentions reports whether a message names this device or answers it.
func (r *groupRun) mentions(id string) bool {
	s := r.st.S
	if target := s.Entries[s.Entries[id].Event.Target]; target != nil && target.Event.Device == s.Local {
		return true
	}
	me := s.Me()
	if me == nil || me.Name == "" {
		return false
	}
	return namedIn(s.TextOf(id).Text, me.Name)
}

// namedIn reports whether a text has "@name" as a word of its own. The application
// marks the same ones.
func namedIn(text, name string) bool {
	word := func(r rune) bool { return r == '_' || unicode.IsLetter(r) || unicode.IsNumber(r) }
	text, name = strings.ToLower(text), "@"+strings.ToLower(name)
	for at := 0; ; {
		i := strings.Index(text[at:], name)
		if i < 0 {
			return false
		}
		at += i
		before, _ := utf8.DecodeLastRuneInString(text[:at])
		after, _ := utf8.DecodeRuneInString(text[at+len(name):])
		if !word(before) && !word(after) {
			return true
		}
		at += len(name)
	}
}

func clip(text string) string {
	text = strings.Join(strings.Fields(text), " ")
	if utf8.RuneCountInString(text) <= previewRunes {
		return text
	}
	return string([]rune(text)[:previewRunes]) + "…"
}

// GroupInfo returns the details of a group.
func (e *Engine) GroupInfo(id string) (GroupDetails, error) {
	r := e.hub().get(id)
	if r == nil {
		return GroupDetails{}, ErrNoGroup
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.closed {
		return GroupDetails{}, ErrClosed
	}
	s := r.st.S
	d := GroupDetails{GroupSummary: r.summary(), About: s.Info.About, Wallpaper: pictureMark(s.Info.Wallpaper), Dim: s.Info.Dim, Blur: s.Info.Blur,
		AdminsOnly: s.Info.AdminsOnly, TorOnly: s.Info.TorOnly, Tor: r.st.Local.Tor, Pinned: s.Pinned, Read: r.st.Local.Read, People: []GroupMember{}}
	if s.Frozen != nil {
		d.Frozen = s.Frozen.Reason
	}
	for _, in := range r.st.Intents {
		if in.Kind == group.System {
			d.Waiting++
		}
	}
	d.CanReact, d.CanPin = s.CanAct(group.AddReactions), s.CanAct(group.PinMessages)
	d.CanInvite, d.CanInfo = s.CanAct(group.InviteMembers), s.CanAct(group.ManageInfo)
	d.Successor = r.heir(time.Now())
	d.Receipts = len(s.Participants()) <= smallGroup
	for device, p := range s.People {
		if p.Status == group.Left || p.Status == group.Banned {
			continue
		}
		m := GroupMember{Fingerprint: p.Fingerprint, Name: r.name(device), Role: string(p.Role), Status: string(p.Status), Rights: int64(p.Permissions),
			Me: device == s.Local, Suspect: p.Suspect, Reachable: device == s.Local || r.reachable(p.Fingerprint)}
		if !m.Me && s.Frozen == nil {
			m.CanRemove = s.May(group.Proposal{Action: "remove", Device: device, Status: group.Left})
			m.CanBan = p.Status != group.Invited && s.May(group.Proposal{Action: "remove", Device: device, Status: group.Banned})
			m.CanRole = s.May(group.Proposal{Action: "set_role", Device: device, Role: group.Member})
			m.CanRestrict = s.May(group.Proposal{Action: "restrict", Device: device})
		}
		d.People = append(d.People, m)
	}
	rank := map[string]int{string(group.Owner): 0, string(group.Administrator): 1, string(group.Moderator): 2, string(group.Member): 3}
	slices.SortFunc(d.People, func(a, b GroupMember) int {
		if rank[a.Role] != rank[b.Role] {
			return rank[a.Role] - rank[b.Role]
		}
		return strings.Compare(strings.ToLower(a.Name)+a.Fingerprint, strings.ToLower(b.Name)+b.Fingerprint)
	})
	return d, nil
}

// GroupPicture returns the avatar or the wallpaper of a group.
func (e *Engine) GroupPicture(id, kind string) ([]byte, error) {
	r := e.hub().get(id)
	if r == nil {
		return nil, ErrNoGroup
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	text := r.st.S.Info.Avatar
	if kind == "wallpaper" {
		text = r.st.S.Info.Wallpaper
	}
	b, err := base64.StdEncoding.DecodeString(text)
	if err != nil || len(b) == 0 {
		return nil, ErrFile
	}
	return b, nil
}

func (r *groupRun) name(device string) string {
	p := r.st.S.People[device]
	if p == nil {
		return ""
	}
	if p.Name != "" {
		return p.Name
	}
	return p.Fingerprint[:min(8, len(p.Fingerprint))]
}

// GroupMessages returns messages before one, or the last ones; the oldest first.
func (e *Engine) GroupMessages(id, before string, limit int) ([]GroupPost, bool, error) {
	r := e.hub().get(id)
	if r == nil {
		return nil, false, ErrNoGroup
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.closed {
		return nil, false, ErrClosed
	}
	s := r.st.S
	limit = max(1, min(limit, maxGroupPage))
	end := len(s.Order)
	if before != "" {
		if end = r.indexOf(before); end < 0 {
			return nil, false, ErrNoGroup
		}
	}
	start := max(0, end-limit)
	out := []GroupPost{}
	for _, m := range s.Order[start:end] {
		out = append(out, r.message(m, true))
	}
	if before == "" {
		for _, in := range r.st.Intents {
			if in.Kind == group.System {
				continue
			}
			text, _ := in.Content["text"].(string)
			m := GroupPost{ID: in.ID, From: r.g.e.Fingerprint, Name: r.name(s.Local), Kind: string(in.Kind), Text: text, Time: in.Created, Mine: true, State: GroupWaiting}
			r.quote(&m, in.Target)
			out = append(out, m)
		}
	}
	return out, start > 0, nil
}

// GroupMessagesAround returns messages with one in the middle.
func (e *Engine) GroupMessagesAround(id, event string, limit int) ([]GroupPost, bool, error) {
	r := e.hub().get(id)
	if r == nil {
		return nil, false, ErrNoGroup
	}
	r.mu.Lock()
	at := -1
	after := ""
	if !r.closed {
		if at = r.indexOf(event); at >= 0 {
			if next := at + max(1, min(limit, maxGroupPage))/2; next < len(r.st.S.Order) {
				after = r.st.S.Order[next]
			}
		}
	}
	r.mu.Unlock()
	if at < 0 {
		return nil, false, ErrNoGroup
	}
	return e.GroupMessages(id, after, limit)
}

func (r *groupRun) indexOf(id string) int {
	s := r.st.S
	e := s.Entries[id]
	if e == nil {
		return -1
	}
	i, ok := slices.BinarySearchFunc(s.Order, e.Event, func(id string, e group.Event) int { return s.Entries[id].Event.Compare(e) })
	if !ok {
		return -1
	}
	return i
}

// message makes the view of a message. Callers hold r.mu.
func (r *groupRun) message(id string, full bool) GroupPost {
	s := r.st.S
	entry := s.Entries[id]
	e := entry.Event
	m := GroupPost{ID: id, Name: r.name(e.Device), Kind: string(e.Kind), Time: e.Clock.Physical, Mine: e.Device == s.Local, Deleted: entry.Buried, Pinned: s.Pinned == id}
	if p := s.People[e.Device]; p != nil {
		m.From = p.Fingerprint
	}
	if !entry.Buried {
		t := s.TextOf(id)
		m.Text, m.Edited = t.Text, t.Edited
		if t.EditedBy != "" {
			m.EditedBy = r.name(t.EditedBy)
		}
		switch e.Kind {
		case group.Poll:
			question, options, anonymous, _ := s.PollOf(id)
			m.Text, m.Anonymous = question, anonymous
			for _, o := range options {
				option := GroupOption{Text: o.Text, Mine: slices.Contains(o.By, s.Local), Votes: len(o.By), By: []string{}}
				if !anonymous {
					option.By = r.fingerprints(o.By)
				}
				m.Options = append(m.Options, option)
			}
		case group.Media:
			list := s.Manifests(id)
			for _, f := range list {
				file := GroupAttachment{Name: f.Name, Mime: f.Mime, Size: f.Size}
				for _, b := range f.Blocks {
					if full && r.files.has(b) {
						file.Have += b.Size
					}
				}
				m.Files = append(m.Files, file)
			}
			if !m.Edited && (m.Text == "📎" || len(list) > 0 && m.Text == list[0].Name) {
				m.Text = ""
			}
			m.Fetching = slices.Contains(r.st.Local.Wanted, id)
		}
	}
	if !full {
		return m
	}
	if e.Kind == group.Reply && !entry.Buried {
		target, _ := s.Content(id)["reply_to"].(string)
		if target == "" {
			target = e.Target
		}
		r.quote(&m, target)
	}
	if !entry.Buried {
		for _, x := range s.Reactions(id) {
			m.Reactions = append(m.Reactions, GroupReaction{Emoji: x.Emoji, Mine: slices.Contains(x.By, s.Local), By: r.fingerprints(x.By)})
		}
	}
	m.CanEdit, m.CanDelete = s.CanEdit(id), s.CanDelete(id)
	if m.Mine && !entry.Buried {
		for d, read := range s.Reads() {
			if target := s.Entries[read]; d != s.Local && target != nil && e.Compare(target.Event) <= 0 {
				m.ReadBy = append(m.ReadBy, s.People[d].Fingerprint)
			}
		}
		slices.Sort(m.ReadBy)
		m.State = GroupSent
		m.Pending = r.pendingOf(id)
		switch {
		case len(m.ReadBy) > 0:
			m.State = GroupRead
		case m.Pending > 0:
			m.State = GroupSending
		}
	}
	return m
}

// pendingOf returns how many members have yet to confirm an event.
func (r *groupRun) pendingOf(id string) int {
	n := 0
	for _, d := range r.st.S.Participants() {
		if _, ok := r.st.Tasks[group.Task{To: d, Type: group.TaskEvent, ID: id}.Key()]; ok {
			n++
		}
	}
	return n
}

func (r *groupRun) quote(m *GroupPost, target string) {
	e := r.st.S.Entries[target]
	if target == "" {
		return
	}
	m.ReplyTo = target
	if e == nil || !e.Event.Kind.Timeline() {
		return
	}
	q := r.message(target, false)
	m.ReplyName, m.ReplyText, m.ReplyKind = q.Name, clip(q.Text), q.Kind
	if q.Deleted {
		m.ReplyKind = "deleted"
	}
}

func (r *groupRun) fingerprints(devices []string) []string {
	out := make([]string, 0, len(devices))
	for _, d := range devices {
		if p := r.st.S.People[d]; p != nil {
			out = append(out, p.Fingerprint)
		}
	}
	return out
}

// GroupSearch finds messages, the newest first.
func (e *Engine) GroupSearch(id, text string) ([]GroupPost, error) {
	r := e.hub().get(id)
	if r == nil {
		return nil, ErrNoGroup
	}
	text = strings.ToLower(strings.TrimSpace(text))
	out := []GroupPost{}
	if text == "" {
		return out, nil
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.closed {
		return nil, ErrClosed
	}
	for _, m := range slices.Backward(r.st.S.Order) {
		if r.st.S.Entries[m].Buried {
			continue
		}
		v := r.message(m, false)
		found := strings.Contains(strings.ToLower(v.Text), text)
		for _, f := range v.Files {
			found = found || strings.Contains(strings.ToLower(f.Name), text)
		}
		if found {
			if out = append(out, v); len(out) == maxGroupFound {
				break
			}
		}
	}
	return out, nil
}

// GroupChange is a line of the log.
type GroupChange struct {
	Kind   string `json:"kind"`
	By     string `json:"by"` // name
	Peer   string `json:"peer,omitempty"`
	Name   string `json:"name,omitempty"`
	Status string `json:"status,omitempty"`
	Role   string `json:"role,omitempty"`
	Title  string `json:"title,omitempty"`
	Time   int64  `json:"time"`
}

// GroupLog returns the last changes of a group, the newest first.
func (e *Engine) GroupLog(id string) ([]GroupChange, error) {
	r := e.hub().get(id)
	if r == nil {
		return nil, ErrNoGroup
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.closed {
		return nil, ErrClosed
	}
	out := []GroupChange{}
	for _, l := range r.st.S.Log(maxGroupLog) {
		c := GroupChange{Kind: string(l.Event.Kind), By: r.name(l.Event.Device), Status: string(l.Status), Role: string(l.Role), Title: l.Title, Time: l.Event.Clock.Physical}
		if p := r.st.S.People[l.Device]; p != nil {
			c.Peer, c.Name = p.Fingerprint, r.name(l.Device)
		}
		if l.Event.Kind == group.OwnershipTransferred && l.Device == l.Event.Device {
			c.Status = "CLAIMED"
		}
		out = append(out, c)
	}
	return out, nil
}

// GroupErrorCode names an error of groups for the application.
func GroupErrorCode(err error) string {
	for known, code := range map[error]string{ErrGroups: "groups", ErrNoGroup: "noGroup", group.ErrDenied: "denied", group.ErrFrozen: "frozen",
		group.ErrNoKey: "noKey", group.ErrFull: "full", group.ErrFrame: "request", group.ErrRefused: "refused", group.ErrStale: "stale"} {
		if errors.Is(err, known) {
			return code
		}
	}
	return ""
}
