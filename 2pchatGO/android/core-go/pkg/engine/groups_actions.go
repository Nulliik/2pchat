package engine

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"twopchat/core/pkg/crypto"
	"twopchat/core/pkg/group"
	"twopchat/core/pkg/session"
)

const (
	invitesFile  = "invites"
	readRepeat   = 30 * time.Second
	maxDeclined  = 256
	maxOwnName   = 160
	inviteLabel  = "2pchat-group-invites-v1"
	staleRepeat  = 10 * time.Second
	maxIntents   = 500
	maxEmojiSize = 64
)

func newGroupID() string {
	b := make([]byte, 16)
	_, _ = rand.Read(b) // never fails
	return hex.EncodeToString(b)
}

// heldInvite waits for the user. Declined ones are kept so that the owner learns
// of it, and afterwards so that a copy on its way does not ask the user again.
type heldInvite struct {
	Frame    group.Fields
	From     string
	Name     string `json:",omitempty"` // of this device, for the answer
	Declined bool   `json:",omitempty"`
	Told     bool   `json:",omitempty"` // the owner knows
	in       group.Invite
	sending  bool
	next     time.Time
}

// GroupInvite is an invite as the application sees it.
type GroupInvite struct {
	ID      string `json:"id"`
	From    string `json:"from"`
	Title   string `json:"title"`
	About   string `json:"about,omitempty"`
	Avatar  string `json:"avatar,omitempty"`
	Members int64  `json:"members"`
	TorOnly bool   `json:"torOnly,omitempty"`
	Created int64  `json:"created"`
}

func (g *groups) invitesKey() []byte {
	key, _ := crypto.HKDFSHA256(g.root, nil, []byte(inviteLabel), 32)
	return key
}

func (g *groups) loadInvites() {
	sealed, err := os.ReadFile(filepath.Join(g.dir, invitesFile))
	if err != nil {
		return
	}
	raw, err := crypto.XChaCha20Poly1305Decrypt(g.invitesKey(), sealed, []byte(inviteLabel))
	if err != nil {
		return
	}
	defer crypto.Zeroize(raw)
	var list []*heldInvite
	if json.Unmarshal(raw, &list) != nil {
		return
	}
	for _, h := range list {
		if h.in, err = group.ParseInvite(h.Frame); err == nil {
			g.invites = append(g.invites, h)
		}
	}
}

// saveInvitesLocked writes the invites. Callers hold g.mu.
func (g *groups) saveInvitesLocked() {
	raw, err := json.Marshal(g.invites)
	if err != nil {
		return
	}
	defer crypto.Zeroize(raw)
	sealed, err := crypto.XChaCha20Poly1305Encrypt(g.invitesKey(), raw, []byte(inviteLabel))
	if err == nil {
		g.e.saveState(filepath.Join(groupsDir, invitesFile), sealed)
	}
}

// receiveInvite handles an invite that came over a session with p. Only a contact
// may invite, over its own session, with the key that the session proves.
func (g *groups) receiveInvite(p *peer, s *session.Session, in group.Invite) {
	if in.Owner.Fingerprint != p.fingerprint || in.Recipient.Fingerprint != g.e.Fingerprint || !g.e.isContact(p.fingerprint) {
		return
	}
	g.e.claim(p, s, in.Owner.SigningKey)
	key := g.e.SigningKey(p.fingerprint)
	if key == nil || in.Verify(key) != nil {
		return
	}
	if r := g.get(in.GroupID); r != nil {
		if !r.offered(in) {
			return
		}
	} else if group.CheckInvite(nil, in, g.e.Fingerprint, nowMillis()) != nil {
		return
	}
	// g.mu comes before the mutex of a group.
	g.mu.Lock()
	defer g.mu.Unlock()
	for _, h := range g.invites {
		if h.in.ID == in.ID {
			h.Told = false // it seems not to know
			return
		}
		if h.in.GroupID == in.GroupID && !h.Declined && h.in.Created > in.Created {
			return
		}
	}
	g.invites = slices.DeleteFunc(g.invites, func(h *heldInvite) bool {
		return h.in.GroupID == in.GroupID && !h.Declined || nowMillis()-h.in.Created > group.InviteLifetime
	})
	waiting, oldest := 0, -1
	for i, h := range g.invites {
		if !h.Declined {
			waiting++
		} else if oldest < 0 {
			oldest = i
		}
	}
	if waiting >= maxPendingInvites {
		return
	}
	if len(g.invites)-waiting >= maxDeclined {
		g.invites = slices.Delete(g.invites, oldest, oldest+1)
	}
	g.invites = append(g.invites, &heldInvite{Frame: in.Fields(), From: p.fingerprint, in: in})
	g.saveInvitesLocked()
	g.e.bus.publish(Event{Kind: KindGroup, ID: in.GroupID, Reason: GroupInvited, Control: in.ID, Peer: p.fingerprint})
}

// offered judges an invite to a group that is known here, and reports whether the
// user is to be asked.
func (r *groupRun) offered(in group.Invite) bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.closed || r.failed || group.CheckInvite(r.st.S, in, r.g.e.Fingerprint, nowMillis()) != nil {
		return false
	}
	if me := r.st.S.Me(); me != nil && me.Status == group.Joining {
		// The user accepted already; the first invite was out of date.
		if r.st.S.Responded != in.ID {
			_ = r.join(in, me.Name)
			r.poke()
		}
		return false
	}
	return true
}

// GroupInvites returns the invites that wait for the user.
func (e *Engine) GroupInvites() []GroupInvite {
	g := e.hub()
	out := []GroupInvite{}
	if g == nil {
		return out
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	for _, h := range g.invites {
		if h.Declined || nowMillis()-h.in.Created > group.InviteLifetime {
			continue
		}
		out = append(out, GroupInvite{ID: h.in.ID, From: h.From, Title: group.CleanName(h.in.Title), About: h.in.About, Avatar: h.in.Avatar,
			Members: h.in.RosterSize, TorOnly: h.in.TorOnly, Created: h.in.Created})
	}
	return out
}

func (g *groups) takeInvite(id string) *heldInvite {
	for _, h := range g.invites {
		if h.in.ID == id && !h.Declined {
			return h
		}
	}
	return nil
}

func validName(name string) string {
	name = group.CleanName(name)
	if name == "" || len(name) > maxOwnName {
		return ""
	}
	return name
}

// GroupAccept joins the group of an invite under a name.
func (e *Engine) GroupAccept(inviteID, name string, tor bool) (string, error) {
	g := e.hub()
	if g == nil {
		return "", ErrGroups
	}
	if name = validName(name); name == "" {
		return "", ErrPeer
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	h := g.takeInvite(inviteID)
	if h == nil {
		return "", ErrNoGroup
	}
	r := g.all[h.in.GroupID]
	if r == nil {
		if len(g.all) >= maxGroups {
			return "", ErrGroups
		}
		tx, err := g.joinTx(nil, h.in, name)
		if err != nil {
			return "", err
		}
		tx.Local = &group.Local{Tor: tor}
		st, err := g.createDir(h.in.GroupID, tx)
		if err != nil {
			return "", ErrGroups
		}
		g.mu.Unlock()
		r = g.start(st)
		g.mu.Lock()
	} else {
		r.mu.Lock()
		err := r.join(h.in, name)
		if err == nil {
			local := r.st.Local
			local.Tor, local.Hidden = tor, false
			err = r.st.Commit(group.Tx{Local: &local})
		}
		r.mu.Unlock()
		if err != nil {
			return "", err
		}
	}
	g.invites = slices.DeleteFunc(g.invites, func(o *heldInvite) bool { return o.in.GroupID == h.in.GroupID })
	g.saveInvitesLocked()
	r.note(GroupChanged)
	r.poke()
	return r.id, nil
}

func (g *groups) joinTx(s *group.State, in group.Invite, name string) (group.Tx, error) {
	answer, join, err := group.Join(s, in, g.signer, name, nowMillis())
	if err != nil {
		return group.Tx{}, err
	}
	return group.Tx{Changes: []group.Change{join}, Add: []group.Task{{To: in.Owner.Device, Type: group.TaskAnswer, ID: in.ID, Frame: answer.Fields(), Created: nowMillis()}}}, nil
}

// join takes an invite to a group that is known already. Callers hold r.mu.
func (r *groupRun) join(in group.Invite, name string) error {
	tx, err := r.g.joinTx(r.st.S, in, name)
	if err != nil {
		return err
	}
	for k, t := range r.st.Tasks {
		if t.Type == group.TaskAnswer {
			tx.Done = append(tx.Done, k)
		}
	}
	if err := r.st.Commit(tx); err != nil {
		r.fail()
		return ErrGroups
	}
	return nil
}

// GroupDecline refuses an invite.
func (e *Engine) GroupDecline(inviteID, name string) error {
	g := e.hub()
	if g == nil {
		return ErrGroups
	}
	if name = validName(name); name == "" {
		return ErrPeer
	}
	g.mu.Lock()
	h := g.takeInvite(inviteID)
	if h == nil {
		g.mu.Unlock()
		return ErrNoGroup
	}
	h.Declined, h.Name = true, name
	g.saveInvitesLocked()
	g.mu.Unlock()
	g.sendDeclined()
	return nil
}

// sendDeclined answers the invites that the user declined.
func (g *groups) sendDeclined() {
	if g == nil {
		return
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	now := time.Now()
	for _, h := range g.invites {
		if !h.Declined || h.Told || h.sending || now.Before(h.next) {
			continue
		}
		link := g.e.groupLink(h.From, h.in.TorOnly)
		if link == nil {
			continue
		}
		answer, err := group.Answer(h.in, g.signer, h.Name, false, nowMillis())
		if err != nil {
			continue
		}
		h.sending = true
		g.e.wg.Add(1)
		go func() {
			defer g.e.wg.Done()
			err := g.e.sendGroup(link, answer.Fields())
			g.mu.Lock()
			defer g.mu.Unlock()
			h.sending, h.next = false, time.Now().Add(time.Minute)
			if err == nil {
				h.Told = true
				g.saveInvitesLocked()
			}
		}()
	}
}

// receiveAnswer handles the answer to an invite of this device. Callers hold r.mu.
func (r *groupRun) receiveAnswer(from string, a group.InviteResponse, now time.Time) bool {
	key := r.g.e.SigningKey(from)
	if key == nil || a.Fingerprint != from || a.Verify(key) != nil {
		return false
	}
	changes, err := r.st.S.Admit(r.g.signer, a, now.UnixMilli())
	if errors.Is(err, group.ErrStale) {
		r.stale[a.Device] = true
		r.renew(now)
		return false
	}
	if err != nil {
		return false
	}
	_ = r.stage(changes, "", false, now)
	return len(changes) > 0
}

// renew sends new invites to those who answered one that was out of date.
func (r *groupRun) renew(now time.Time) {
	for d := range r.stale {
		if now.Sub(r.renewed[d]) >= min(staleRepeat, 10*r.g.e.cfg.Tick) {
			delete(r.stale, d)
			r.renewed[d] = now
			r.sendInvite(d, now)
		}
	}
}

// sendInvite makes an invite for a member who was added. Callers hold r.mu.
func (r *groupRun) sendInvite(device string, now time.Time) {
	in, changes, err := r.st.S.MakeInvite(r.g.signer, device, now.UnixMilli())
	if err != nil {
		return
	}
	tx := group.Tx{Changes: changes, Add: []group.Task{{To: device, Type: group.TaskInvite, ID: in.ID, Frame: in.Fields(), Created: now.UnixMilli()}}}
	for k, t := range r.st.Tasks {
		if t.To == device && t.Type == group.TaskInvite {
			tx.Done = append(tx.Done, k)
			delete(r.tries, k)
		}
	}
	_ = r.st.Stage(tx)
}

// GroupPerson names a contact.
type GroupPerson struct {
	Fingerprint string `json:"fingerprint"`
	Name        string `json:"name"`
}

// GroupCreate begins a group and invites contacts.
func (e *Engine) GroupCreate(title, name string, info group.Info, tor bool, people []GroupPerson) (string, error) {
	g := e.hub()
	if g == nil {
		return "", ErrGroups
	}
	name = validName(name)
	info.Title = group.CleanName(title)
	if name == "" || group.CheckInfo(info) != nil {
		return "", ErrPeer
	}
	for _, p := range people {
		if !e.isContact(p.Fingerprint) || validName(p.Name) == "" {
			return "", ErrPeer
		}
	}
	id := newGroupID()
	st, err := g.createDir(id, group.Tx{Changes: []group.Change{group.NewGroup(id, e.Fingerprint, name, info, g.signer)}, Local: &group.Local{Tor: tor}})
	if err != nil {
		return "", ErrGroups
	}
	r := g.start(st)
	if err := r.invite(people); err != nil {
		return id, err
	}
	r.note(GroupChanged)
	return id, nil
}

// invite adds contacts and sends them invites.
func (r *groupRun) invite(people []GroupPerson) error {
	if len(people) == 0 {
		return nil
	}
	_, err := r.act(func(s *group.State, now time.Time) (string, error) {
		// All are added first: every addition makes the invites before it stale.
		for _, p := range people {
			_, changes, err := s.Invite(r.g.signer, p.Fingerprint, p.Name, "", now.UnixMilli())
			if err != nil {
				return "", err
			}
			if err := r.stage(changes, "", false, now); err != nil {
				return "", err
			}
		}
		for _, p := range people {
			r.sendInvite(group.DeviceID(p.Fingerprint), now)
		}
		return "", nil
	})
	return err
}

// act runs an action of the user. What it staged is on the disk when act returns
// without an error.
func (r *groupRun) act(do func(*group.State, time.Time) (string, error)) (string, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.closed {
		return "", ErrClosed
	}
	if r.failed || r.st.Damaged {
		return "", ErrGroups
	}
	now := time.Now()
	id, err := do(r.st.S, now)
	if err == nil {
		r.settle(now)
	}
	if ferr := r.st.Flush(); ferr != nil {
		r.fail()
		return "", ErrGroups
	}
	if err != nil {
		return "", err
	}
	r.note(GroupChanged)
	r.pump(now)
	return id, nil
}

// GroupCommand is an action of the user in a group.
type GroupCommand struct {
	Do      string   `json:"do"`
	Text    string   `json:"text,omitempty"`
	Event   string   `json:"event,omitempty"`
	Peer    string   `json:"peer,omitempty"`
	Name    string   `json:"name,omitempty"`
	Role    string   `json:"role,omitempty"`
	Rights  int64    `json:"rights,omitempty"`
	On      bool     `json:"on,omitempty"`
	Days    int64    `json:"days,omitempty"` // of silence, for "successor"
	Options []string `json:"options,omitempty"`
	Option  int      `json:"option,omitempty"`
	// Of "update".
	Title      *string `json:"title,omitempty"`
	About      *string `json:"about,omitempty"`
	Avatar     *string `json:"avatar,omitempty"`
	Wallpaper  *string `json:"wallpaper,omitempty"`
	Dim        int64   `json:"dim,omitempty"`
	Blur       bool    `json:"blur,omitempty"`
	AdminsOnly *bool   `json:"adminsOnly,omitempty"`
	TorOnly    *bool   `json:"torOnly,omitempty"`

	People []GroupPerson `json:"people,omitempty"`
	Files  []GroupFile   `json:"files,omitempty"`
}

// GroupDo runs a command. It returns the event it made, if any.
func (e *Engine) GroupDo(id string, c GroupCommand) (string, error) {
	r := e.hub().get(id)
	if r == nil {
		return "", ErrNoGroup
	}
	switch c.Do {
	case "typing":
		return "", r.sendTyping(c.On)
	case "gone":
		return "", r.remove()
	case "forget":
		return r.forget()
	case "invite":
		return r.inviteOrPropose(c.People)
	case "media":
		return r.sendMedia(c)
	case "download":
		return "", r.download(c)
	}
	device := ""
	if c.Peer != "" {
		device = group.DeviceID(c.Peer)
	}
	return r.act(func(s *group.State, now time.Time) (string, error) {
		k, ms := r.g.signer, now.UnixMilli()
		switch c.Do {
		case "text":
			return r.say(s, c, now)
		case "edit":
			return r.made(now)(s.EditText(k, c.Event, c.Text, ms))
		case "delete":
			return r.made(now)(s.Erase(k, c.Event, ms))
		case "react":
			kind := group.ReactionAdd
			if !c.On {
				kind = group.ReactionRemove
			}
			if c.Text == "" || len(c.Text) > maxEmojiSize || s.Entries[c.Event] == nil {
				return "", group.ErrDenied
			}
			return r.made(now)(s.Emit(k, kind, group.Fields{"emoji": c.Text}, c.Event, ms))
		case "pin":
			kind := group.Pin
			if !c.On {
				kind = group.Unpin
			}
			if s.Entries[c.Event] == nil {
				return "", group.ErrDenied
			}
			return r.made(now)(s.Emit(k, kind, group.Fields{}, c.Event, ms))
		case "poll":
			return r.made(now)(s.MakePoll(k, c.Text, c.Options, c.On, ms))
		case "vote":
			return r.made(now)(s.Vote(k, c.Event, c.Option, ms))
		case "read":
			return "", r.read(c.Event, c.On, now)
		case "mute":
			local := r.st.Local
			local.Muted = c.On
			return "", r.st.Stage(group.Tx{Local: &local})
		case "tor":
			local := r.st.Local
			local.Tor = c.On
			return "", r.st.Stage(group.Tx{Local: &local})
		case "remove", "ban":
			p := group.Proposal{Action: "remove", Device: device, Status: group.Left}
			if c.Do == "ban" {
				p.Status = group.Banned
			}
			return r.ask(s, p, now)
		case "role":
			return r.ask(s, group.Proposal{Action: "set_role", Device: device, Role: group.Role(c.Role)}, now)
		case "restrict":
			return r.ask(s, group.Proposal{Action: "restrict", Device: device, Permissions: group.Permission(c.Rights)}, now)
		case "update":
			return r.update(s, c, now)
		case "transfer":
			return r.made(now)(s.Transfer(k, device, ms))
		case "successor": // none without a peer
			return r.made(now)(s.Appoint(k, device, c.Days, ms))
		case "claim":
			if !r.informed(now) {
				return "", group.ErrNoKey
			}
			return r.made(now)(s.Claim(k, ms))
		case "leave":
			return "", r.depart(s, now)
		case "resign": // the owner ends the group for everyone
			return "", r.end(s, now)
		}
		return "", ErrPeer
	})
}

// made stages what an action of the state made.
func (r *groupRun) made(now time.Time) func(group.Event, []group.Change, error) (string, error) {
	return func(e group.Event, changes []group.Change, err error) (string, error) {
		if err != nil {
			return "", err
		}
		return e.ID, r.stage(changes, "", false, now)
	}
}

// say sends a message, now or when the secret of the epoch is here.
func (r *groupRun) say(s *group.State, c GroupCommand, now time.Time) (string, error) {
	e, changes, err := s.Text(r.g.signer, c.Text, c.Event, now.UnixMilli())
	if !errors.Is(err, group.ErrNoKey) {
		return r.made(now)(e, changes, err)
	}
	if len(r.st.Intents) >= maxIntents {
		return "", group.ErrFull
	}
	in := group.Intent{ID: newGroupID(), Kind: group.Message, Content: group.Fields{"text": strings.TrimSpace(c.Text)}, Created: now.UnixMilli()}
	if c.Event != "" {
		in.Kind, in.Target, in.Content["reply_to"] = group.Reply, c.Event, c.Event
	}
	return in.ID, r.st.Stage(group.Tx{Intent: &in})
}

// ask makes a change as the owner, or asks the owner for it.
func (r *groupRun) ask(s *group.State, p group.Proposal, now time.Time) (string, error) {
	if s.IsOwner() {
		changes, err := s.Execute(r.g.signer, "", p, now.UnixMilli())
		if err != nil {
			return "", err
		}
		return "", r.stage(changes, "", false, now)
	}
	if s.Frozen != nil {
		return "", group.ErrFrozen
	}
	content, target, ok := s.ProposalFields(p)
	if !ok || !s.May(p) {
		return "", group.ErrDenied
	}
	if len(r.st.Intents) >= maxIntents {
		return "", group.ErrFull
	}
	in := group.Intent{ID: newGroupID(), Kind: group.System, Content: content, Target: target, Created: now.UnixMilli()}
	return "", r.st.Stage(group.Tx{Intent: &in})
}

func (r *groupRun) inviteOrPropose(people []GroupPerson) (string, error) {
	for _, p := range people {
		if validName(p.Name) == "" || !validFingerprint(p.Fingerprint) || p.Fingerprint == r.g.e.Fingerprint {
			return "", ErrPeer
		}
	}
	r.mu.Lock()
	owner := r.st.S.IsOwner()
	r.mu.Unlock()
	if owner {
		for _, p := range people {
			if !r.g.e.isContact(p.Fingerprint) {
				return "", ErrPeer
			}
		}
		return "", r.invite(people)
	}
	return r.act(func(s *group.State, now time.Time) (string, error) {
		for _, p := range people {
			if _, err := r.ask(s, group.Proposal{Action: "invite", Fingerprint: p.Fingerprint, Device: group.DeviceID(p.Fingerprint), Name: group.CleanName(p.Name)}, now); err != nil {
				return "", err
			}
		}
		return "", nil
	})
}

func (r *groupRun) update(s *group.State, c GroupCommand, now time.Time) (string, error) {
	info := s.Info
	if c.Title != nil {
		info.Title = group.CleanName(*c.Title)
	}
	if c.About != nil {
		info.About = strings.TrimSpace(*c.About)
	}
	if c.Avatar != nil {
		info.Avatar = *c.Avatar
	}
	if c.Wallpaper != nil {
		info.Wallpaper, info.Dim, info.Blur = *c.Wallpaper, c.Dim, c.Blur
	}
	if c.AdminsOnly != nil {
		info.AdminsOnly = *c.AdminsOnly
	}
	if c.TorOnly != nil {
		info.TorOnly = *c.TorOnly
	}
	if err := group.CheckInfo(info); err != nil {
		return "", err
	}
	return r.ask(s, group.Proposal{Action: "update_info", Info: info, Avatar: c.Avatar != nil, Wallpaper: c.Wallpaper != nil,
		SetAdminsOnly: c.AdminsOnly != nil, SetTorOnly: c.TorOnly != nil}, now)
}

// depart asks to be removed, and hides the group at once.
func (r *groupRun) depart(s *group.State, now time.Time) error {
	if s.IsOwner() && len(s.Participants()) > 1 {
		return group.ErrDenied
	}
	if s.IsOwner() {
		return r.end(s, now)
	}
	local := r.st.Local
	local.Hidden = true
	if err := r.st.Stage(group.Tx{Local: &local}); err != nil {
		return err
	}
	if !s.IsMember() || s.Frozen != nil {
		return nil
	}
	_, err := r.ask(s, group.Proposal{Action: "leave", Device: s.Local}, now)
	if errors.Is(err, group.ErrDenied) {
		return nil
	}
	return err
}

// end removes everyone. The group stays in the store until all have been told.
func (r *groupRun) end(s *group.State, now time.Time) error {
	if !s.IsOwner() {
		return group.ErrDenied
	}
	for d, p := range s.People {
		if d == s.Local || !slices.Contains([]group.Status{group.Active, group.Restricted, group.Invited}, p.Status) {
			continue
		}
		_, changes, err := s.Remove(r.g.signer, d, false, "", now.UnixMilli())
		if err != nil {
			return err
		}
		if err := r.stage(changes, "", false, now); err != nil {
			return err
		}
	}
	local := r.st.Local
	local.Hidden = true
	return r.st.Stage(group.Tx{Local: &local})
}

// forget clears the history on this device.
func (r *groupRun) forget() (string, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.closed || r.failed || r.st.Damaged {
		return "", ErrGroups
	}
	local := r.st.Local
	local.Read, local.Wanted = "", nil
	err := r.st.Stage(group.Tx{Local: &local})
	if err == nil {
		err = r.st.Forget()
	}
	if err != nil {
		r.fail()
		return "", ErrGroups
	}
	r.files.clear()
	r.note(GroupChanged)
	return "", nil
}

// remove drops what is left of a group that this device is not in any more.
func (r *groupRun) remove() error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.closed {
		return ErrClosed
	}
	if r.st.S.IsMember() && !r.st.Damaged && r.st.S.Frozen == nil {
		return group.ErrDenied
	}
	if r.st.Damaged || r.failed {
		return ErrGroups
	}
	local := group.Local{Hidden: true}
	if err := r.st.Leave(); err != nil {
		r.fail()
		return ErrGroups
	}
	if err := r.st.Commit(group.Tx{Local: &local}); err != nil {
		r.fail()
		return ErrGroups
	}
	r.files.clear()
	r.note(GroupGone)
	return nil
}

func (r *groupRun) read(id string, receipt bool, now time.Time) error {
	s := r.st.S
	entry := s.Entries[id]
	if entry == nil || !entry.Event.Kind.Timeline() {
		return group.ErrDenied
	}
	if last := s.Entries[r.st.Local.Read]; last != nil && entry.Event.Compare(last.Event) <= 0 {
		return nil
	}
	local := r.st.Local
	local.Read = id
	if err := r.st.Stage(group.Tx{Local: &local}); err != nil {
		return err
	}
	if receipt && entry.Event.Device != s.Local && len(s.Participants()) <= smallGroup {
		r.readWant = id
	}
	return nil
}

// sendRead tells the others what was read, not too often. Callers hold r.mu.
func (r *groupRun) sendRead(now time.Time) bool {
	if r.readWant == "" || now.Sub(r.readSent) < min(readRepeat, 30*r.g.e.cfg.Tick) {
		return false
	}
	id := r.readWant
	r.readWant, r.readSent = "", now
	_, changes, err := r.st.S.Emit(r.g.signer, group.ReadReceipt, group.Fields{}, id, now.UnixMilli())
	return err == nil && r.stage(changes, "", false, now) == nil
}

func (r *groupRun) sendTyping(on bool) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	s, now := r.st.S, time.Now()
	if r.closed || !s.IsMember() || s.Frozen != nil || len(s.Participants()) > smallGroup {
		return nil
	}
	if on && now.Sub(r.typed) < min(typingRepeat, typingRefresh(r.g.e.cfg.TypingTTL)) {
		return nil
	}
	r.typed = now
	if !on {
		r.typed = time.Time{}
	}
	note := group.TypingNote{GroupID: r.id, Device: s.Local, On: on, At: now.UnixMilli()}.Fields()
	for _, d := range s.Participants() {
		if fp := s.People[d].Fingerprint; d != s.Local && r.link(fp) != nil && len(r.replies[fp]) == 0 {
			r.reply(fp, note, nil)
		}
	}
	return nil
}
