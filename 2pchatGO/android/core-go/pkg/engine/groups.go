package engine

import (
	"crypto/sha256"
	"encoding/binary"
	"errors"
	"maps"
	"math/rand/v2"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"twopchat/core/pkg/group"
	"twopchat/core/pkg/protocol"
	"twopchat/core/pkg/session"
)

// Groups have no server. Every device keeps the log of events in its own store,
// sends what it made until each member confirmed it, passes on what came to it
// first, and asks others for what it has missed.
//
// What came over a session is taken as from the fingerprint that the session
// proves, whatever the frame says. What is signed is checked with the key in the
// roster of the group; see pkg/group.

// KindGroup tells of a group: ID, and Reason one of those below.
const KindGroup = "group"

const (
	GroupChanged = "changed"
	GroupMessage = "message" // Control: the event, Peer: its author
	GroupTyping  = "typing"  // Peer, Typing
	GroupInvited = "invite"
	GroupGone    = "gone"
	GroupFailed  = "failed" // the disk cannot be written
)

var (
	ErrGroups  = errors.New("groups")
	ErrNoGroup = errors.New("no group")
)

const (
	groupsDir         = "groups"
	groupQueue        = 256 // frames that wait
	groupBatch        = 64  // frames written at once
	groupSlots        = 8   // frames on their way to all peers
	groupReplies      = 256 // answers that wait for one peer
	smallGroup        = 32  // up to it everyone sends to everyone
	ackWait           = 30 * time.Second
	sendFirst         = time.Second
	sendMax           = 15 * time.Minute
	inviteRepeat      = 6 * time.Hour
	inviteTimes       = 3 // at every new session, then only from time to time
	answerRepeat      = 5 * time.Minute
	syncEvery         = 15 * time.Minute
	syncTimeout       = 15 * time.Second
	syncTimeoutTor    = time.Minute
	syncRounds        = 1000
	syncPeers         = 3
	keyRepeat         = time.Minute
	keyAnswer         = 30 * time.Second
	relayAge          = 24 * time.Hour
	maxGroups         = 256
	maxPendingInvites = 64
	maxPendingKeys    = 64
	typingRepeat      = 3 * time.Second
	proposalWait      = time.Minute
	proposalTimes     = 20  // a proposal is made anew when the chain went on
	refusedMax        = 100 // in a minute, then the member is ignored for a while
	refusedPause      = 5 * time.Minute
	// What one author may add to the log here in a day: nobody else limits it.
	flowTime     = 24 * time.Hour
	flowEvents   = 5000
	flowBytes    = 64 << 20
	formerEvents = 500 // of one who left
	formerBytes  = 4 << 20
	syncTurn     = 5 * time.Minute // of one member, then the others come first
	syncIdle     = 3               // rounds that bring nothing new
)

type groups struct {
	e      *Engine
	dir    string
	root   []byte
	signer group.Signer
	slots  chan struct{}
	sent   atomic.Int64 // frames

	mu      sync.Mutex
	all     map[string]*groupRun
	invites []*heldInvite
	damaged int // stores that could not be opened

	onions    map[string]knownOnion // of members who are no contacts
	membersAt time.Time
}

// groupRun is a group at work. Its mutex is taken before that of the engine and
// never while a frame is sent.
type groupRun struct {
	g     *groups
	id    string
	queue chan groupFrame
	wake  chan struct{}

	mu       sync.Mutex
	st       *group.Store
	closed   bool
	failed   bool
	tries    map[string]*groupTry    // of tasks
	replies  map[string][]groupReply // by fingerprint
	sending  map[string]bool         // fingerprints
	syncs    map[string]*groupSync   // by fingerprint
	syncing  *groupSync              // the one that waits for an answer
	keys     []heldKey               // came before their control event
	keyAsked time.Time
	keyMiss  time.Time
	refused  map[string]*refusals
	flows    map[string]*flow   // by author
	asked    map[string]*bucket // by device
	keyGiven map[string]time.Time
	typing   map[string]*time.Timer
	typed    time.Time
	proposed map[string]proposedAt // by intent
	dropped  map[string]bool       // proposals that failed
	nextSync time.Time
	expiryAt time.Time
	settled  bool
	fresh    freshEvents
	stale    map[string]bool      // devices that need a new invite
	renewed  map[string]time.Time // when they got it
	readWant string
	readSent time.Time

	onionAt   time.Time // when the address is told
	onionTold time.Time
	files     groupFiles

	synced time.Time // when a member last told all that is new
}

type groupFrame struct {
	from  string // fingerprint
	frame group.Frame
}

type groupTry struct {
	next    time.Time
	count   int
	session *session.Session // it was last sent over
}

type groupReply struct {
	fields group.Fields
	done   func(sent bool)
}

type groupSync struct {
	fingerprint string
	session     *session.Session // it was last asked over
	wanted      bool
	id          string
	until       time.Time
	cursors     map[string]int64 // beyond what is here, for this round
	chunk       int
	rounds      int
	idle        int             // rounds without anything new
	skip        map[string]bool // authors of whom nothing can be taken now
	began       time.Time       // this turn
	served      time.Time       // the last turn
}

// flow is what an author added lately.
type flow struct {
	since  time.Time
	events int
	bytes  int
}

type heldKey struct {
	k    group.KeyPackage
	from string // device
}

type refusals struct {
	since time.Time
	count int
	until time.Time
}

// take receives an event, unless its author has added too much lately.
func (r *groupRun) take(e group.Event, via string, now time.Time) (group.Outcome, []group.Change, error) {
	s := r.st.S
	if r.flooded(e.Device, now) {
		return group.Outcome{}, nil, group.ErrFull
	}
	out, changes, err := s.Receive(e, via, now.UnixMilli())
	// What is held of an author whose key is not known may be anyone's.
	who := s.People[e.Device]
	if (out.New || out.Held && len(changes) > 0 && who != nil && who.Key() != nil) && e.Device != s.Local {
		f := r.flows[e.Device]
		if f == nil {
			f = &flow{since: now}
			r.flows[e.Device] = f
		}
		f.events++
		f.bytes += len(e.Ciphertext) + 1024
	}
	return out, changes, err
}

// flooded reports whether an author has added too much lately.
func (r *groupRun) flooded(device string, now time.Time) bool {
	f := r.flows[device]
	if f == nil || device == r.st.S.Local {
		return false
	}
	if now.Sub(f.since) > flowTime {
		delete(r.flows, device)
		return false
	}
	if !slices.Contains(r.st.S.Participants(), device) {
		return f.events >= formerEvents || f.bytes >= formerBytes
	}
	return f.events >= flowEvents || f.bytes >= flowBytes
}

type bucket struct {
	tokens float64
	at     time.Time
}

func (b *bucket) take(now time.Time) bool {
	b.tokens = min(20, b.tokens+now.Sub(b.at).Seconds())
	b.at = now
	if b.tokens < 1 {
		return false
	}
	b.tokens--
	return true
}

type proposedAt struct {
	event, head string
	at          time.Time
	count       int
}

func nowMillis() int64 { return time.Now().UnixMilli() }

func (e *Engine) hub() *groups { return e.groupHub.Load() }

// OpenGroups reads the groups of this device, which root seals, and announces that
// this device takes part in groups. It is called once, before routes start.
func (e *Engine) OpenGroups(root []byte) error {
	if len(root) != 32 || e.cfg.StateDir == "" || e.hub() != nil {
		return ErrGroups
	}
	g := &groups{
		e: e, dir: filepath.Join(e.cfg.StateDir, groupsDir), root: slices.Clone(root),
		signer: group.Signer{Key: e.identity.Signing}, slots: make(chan struct{}, groupSlots), all: map[string]*groupRun{},
		onions: map[string]knownOnion{},
	}
	if os.MkdirAll(g.dir, 0o700) != nil || e.loadSigning(root) != nil {
		return ErrGroups
	}
	e.mu.Lock()
	// A session that began before would never learn of it.
	if e.closed || len(e.routes) > 0 || !e.groupHub.CompareAndSwap(nil, g) {
		e.mu.Unlock()
		return ErrGroups
	}
	// Close waits for this, and for the workers that start here.
	e.wg.Add(1)
	defer e.wg.Done()
	e.mu.Unlock()
	restored := filepath.Join(e.cfg.StateDir, restoredFile)
	_, err := os.Stat(restored)
	fresh := err == nil
	for _, dir := range group.GroupDirs(g.dir) {
		st, err := g.openDir(dir)
		if err != nil || st.S.ID == "" || group.GroupDir(g.dir, st.S.ID) != dir || st.S.Local != group.DeviceID(e.Fingerprint) {
			if st != nil {
				st.Close()
			}
			g.damaged++
			continue
		}
		if fresh && g.afterRestore(st) != nil {
			st.Close()
			g.damaged++
			continue
		}
		g.start(st)
	}
	if fresh {
		_ = os.Remove(restored)
	}
	g.loadInvites()
	e.groupsOn.Store(true)
	return nil
}

// openDir opens a store whose group is not known yet: the key comes from the name
// of the directory.
func (g *groups) openDir(dir string) (*group.Store, error) {
	key, err := group.GroupKey(g.root, filepath.Base(dir))
	if err != nil {
		return nil, err
	}
	return group.OpenStore(dir, key)
}

func (g *groups) createDir(id string, tx group.Tx) (*group.Store, error) {
	dir := group.GroupDir(g.dir, id)
	key, err := group.GroupKey(g.root, filepath.Base(dir))
	if err != nil {
		return nil, err
	}
	return group.CreateStore(dir, key, tx)
}

func (g *groups) start(st *group.Store) *groupRun {
	r := &groupRun{
		g: g, id: st.S.ID, st: st, queue: make(chan groupFrame, groupQueue), wake: make(chan struct{}, 1),
		tries: map[string]*groupTry{}, replies: map[string][]groupReply{}, sending: map[string]bool{}, syncs: map[string]*groupSync{},
		refused: map[string]*refusals{}, flows: map[string]*flow{}, asked: map[string]*bucket{}, keyGiven: map[string]time.Time{}, typing: map[string]*time.Timer{},
		proposed: map[string]proposedAt{}, dropped: map[string]bool{}, fresh: freshEvents{}, stale: map[string]bool{}, renewed: map[string]time.Time{},
	}
	r.files.init(r)
	r.returns(time.Now())
	g.mu.Lock()
	g.all[r.id] = r
	g.mu.Unlock()
	g.e.wg.Add(1)
	go r.run()
	return r
}

func (g *groups) get(id string) *groupRun {
	if g == nil {
		return nil
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	return g.all[id]
}

func (g *groups) runs() []*groupRun {
	if g == nil {
		return nil
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	return slices.Collect(maps.Values(g.all))
}

// close waits for nothing: the workers end with the context of the engine.
func (g *groups) close() {
	if g == nil {
		return
	}
	for _, r := range g.runs() {
		r.mu.Lock()
		r.closed = true
		for _, t := range r.typing {
			t.Stop()
		}
		_ = r.st.Flush()
		r.st.Close()
		r.mu.Unlock()
	}
	clear(g.root)
}

// groupOnline wakes the groups when something about a peer has changed.
func (e *Engine) groupOnline(string) {
	for _, r := range e.hub().runs() {
		r.poke()
	}
}

// receiveGroup handles a frame from p, if it is one of groups.
func (e *Engine) receiveGroup(p *peer, s *session.Session, msg map[string]any) bool {
	kind, _ := msg["type"].(string)
	if !strings.HasPrefix(kind, "group_") {
		return false
	}
	g := e.hub()
	if g == nil || !e.groupsOn.Load() {
		return true
	}
	frame, err := group.Parse(msg)
	if err != nil {
		return true
	}
	switch f := frame.(type) {
	case group.Invite:
		g.receiveInvite(p, s, f)
		return true
	case group.InviteResponse:
		// Kotlin names its signing key nowhere else.
		e.claim(p, s, f.Key)
	}
	r := g.get(frameGroup(frame))
	if r == nil {
		return true
	}
	if b, ok := frame.(group.AttachmentBlock); ok && !r.files.expects(p.fingerprint, b) {
		return true
	}
	select {
	case r.queue <- groupFrame{p.fingerprint, frame}:
	default: // the sender has no answer and will send it again
	}
	return true
}

func (e *Engine) claim(p *peer, s *session.Session, text string) {
	key := decodeSigningKey(text)
	if key == nil {
		return
	}
	e.mu.Lock()
	defer e.mu.Unlock()
	e.claimLocked(p, s, key)
}

func frameGroup(frame group.Frame) string {
	switch f := frame.(type) {
	case group.Event:
		return f.GroupID
	case group.InviteResponse:
		return f.GroupID
	case group.KeyPackage:
		return f.GroupID
	case group.KeyRequest:
		return f.GroupID
	case group.RosterPage:
		return f.GroupID
	case group.StoreAck:
		return f.GroupID
	case group.SyncRequest:
		return f.GroupID
	case group.SyncBatch:
		return f.GroupID
	case group.AttachmentRequest:
		return f.GroupID
	case group.AttachmentBlock:
		return f.GroupID
	case group.TypingNote:
		return f.GroupID
	}
	return ""
}

// groupLink is the session over which group frames may go to a peer.
type groupLink struct {
	p *peer
	s *session.Session
}

// groupLink returns the session with fingerprint for frames of a group, or nil.
func (e *Engine) groupLink(fingerprint string, torOnly bool) *groupLink {
	e.mu.Lock()
	defer e.mu.Unlock()
	p := e.peers[fingerprint]
	if e.closed || p == nil || !p.online() || !p.contact && !e.members[fingerprint] || torOnly && p.route != Onion {
		return nil
	}
	// Before the peer knows what this device can do, it drops such frames without a
	// word, and the sender would wait for minutes.
	if n := p.session.NegotiatedProtocol(); n == nil || !p.presented || !n.Supports(protocol.GroupSuiteV1) {
		return nil
	}
	return &groupLink{p, p.session}
}

func (e *Engine) isContact(fingerprint string) bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	p := e.peers[fingerprint]
	return p != nil && p.contact
}

// sendGroup sends a frame of a group. What people write to each other goes first.
func (e *Engine) sendGroup(link *groupLink, fields group.Fields) error {
	select {
	case e.hub().slots <- struct{}{}:
		defer func() { <-e.hub().slots }()
	case <-e.ctx.Done():
		return ErrClosed
	}
	for {
		link.p.sendMu.Lock()
		if link.p.urgent.Load() == 0 {
			break
		}
		link.p.sendMu.Unlock()
		select {
		case <-time.After(5 * time.Millisecond):
		case <-e.ctx.Done():
			return ErrClosed
		}
	}
	e.hub().sent.Add(1)
	_, err := link.s.SendReliable(copyFields(fields))
	link.p.sendMu.Unlock()
	return err
}

// --- the worker ---

func (r *groupRun) poke() {
	select {
	case r.wake <- struct{}{}:
	default:
	}
}

func (r *groupRun) run() {
	defer r.g.e.wg.Done()
	period := min(r.g.e.cfg.Tick, time.Second)
	ticker := time.NewTicker(period)
	defer ticker.Stop()
	for {
		var frames []groupFrame
		select {
		case <-r.g.e.ctx.Done():
			return
		case f := <-r.queue:
			frames = append(frames, f)
			for len(frames) < groupBatch {
				select {
				case f := <-r.queue:
					frames = append(frames, f)
					continue
				default:
				}
				break
			}
		case <-r.wake:
		case <-ticker.C:
		}
		if !r.step(frames) {
			return
		}
	}
}

// step handles frames and does what is due. It returns false when the group is
// gone.
func (r *groupRun) step(frames []groupFrame) bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.closed {
		return false
	}
	if r.failed || r.st.Damaged {
		return true
	}
	now := time.Now()
	changed := false
	var after []func() // once all of it is on the disk
	for _, f := range frames {
		c, then := r.receive(f, now)
		changed = changed || c
		if then != nil {
			after = append(after, then)
		}
	}
	if len(frames) > 0 {
		changed = r.settle(now) || changed
	} else {
		changed = r.due(now) || changed
	}
	if err := r.st.Flush(); err != nil {
		r.fail()
		return true
	}
	for _, f := range after {
		f()
	}
	if changed {
		r.note(GroupChanged)
	}
	r.pump(now)
	return true
}

func (r *groupRun) fail() {
	r.failed = true
	r.note(GroupFailed)
}

func (r *groupRun) note(reason string) {
	r.g.e.bus.publish(Event{Kind: KindGroup, ID: r.id, Reason: reason})
}

// stage applies changes and adds the tasks that follow from them. Callers hold
// r.mu.
func (r *groupRun) stage(changes []group.Change, via string, relay bool, now time.Time) error {
	if len(changes) == 0 {
		return nil
	}
	s := r.st.S
	if err := r.st.Stage(group.Tx{Changes: changes}); err != nil {
		return err
	}
	var tasks []group.Task
	ms := now.UnixMilli()
	for _, c := range changes {
		switch {
		case c.Place != nil:
			id, _ := c.Place.Event["event_id"].(string)
			entry := s.Entries[id]
			if entry == nil {
				continue
			}
			tasks = append(tasks, r.placed(entry, via, relay, now)...)
		case c.Key != nil && s.IsOwner() && c.Key.Head != "":
			if head := s.Entries[c.Key.Head]; head == nil || head.Event.Device != s.Local {
				continue
			}
			for _, d := range s.Participants() {
				if d != s.Local {
					tasks = append(tasks, group.Task{To: d, Type: group.TaskKey, ID: keyTask(c.Key.Epoch), Created: ms})
				}
			}
		}
	}
	return r.st.Stage(group.Tx{Add: tasks})
}

func keyTask(epoch int64) string {
	return string(binary.BigEndian.AppendUint64(nil, uint64(epoch)))
}

// placed returns the tasks for an event that is new in the log.
func (r *groupRun) placed(entry *group.Entry, via string, relay bool, now time.Time) []group.Task {
	s, e, ms := r.st.S, entry.Event, now.UnixMilli()
	var out []group.Task
	add := func(device string) {
		out = append(out, group.Task{To: device, Type: group.TaskEvent, ID: e.ID, Created: ms})
	}
	own := e.Device == s.Local
	if own {
		for _, d := range r.recipients(entry) {
			add(d)
		}
	} else {
		if entry.Verdict == group.Accepted && e.Kind.Timeline() {
			r.g.e.bus.publish(Event{Kind: KindGroup, ID: r.id, Reason: GroupMessage, Control: e.ID, Peer: e.Fingerprint})
			if e.Kind == group.Media && automatic(s.Manifests(e.ID), r.g.e.groupAuto.Load()) {
				r.files.want(e.ID)
			}
		}
		if relay && !entry.Grave && entry.Verdict == group.Accepted && now.Sub(time.UnixMilli(e.Clock.Physical)) < relayAge {
			r.fresh[e.ID] = freshEvent{e, now.Add(r.relayDelay()), map[string]bool{via: true, e.Device: true}}
			if len(s.Participants()) > smallGroup {
				for _, d := range r.ring(e, via) {
					add(d)
				}
			}
		}
	}
	if own && e.Kind == group.MemberAdded {
		if f := s.Content(e.ID); f["status"] == string(group.Active) {
			if d, _ := f["member_device_id"].(string); d != "" {
				// The pages are made now: the new member knows this head only.
				pages, _ := s.MakeRoster(r.g.signer, d, ms)
				for _, page := range pages {
					out = append(out, group.Task{To: d, Type: group.TaskRoster, ID: e.ID + string(rune('a'+page.Page)), Frame: page.Fields(), Created: ms})
				}
			}
		}
	}
	return out
}

// recipients returns to whom an event of this device is sent. The others get it
// from them.
func (r *groupRun) recipients(entry *group.Entry) []string {
	s, e := r.st.S, entry.Event
	var all []string
	for _, d := range s.Participants() {
		if d != s.Local && r.reachable(s.People[d].Fingerprint) {
			all = append(all, d)
		}
	}
	if e.Kind.Control() {
		if e.Kind == group.MemberRemoved {
			d, _ := s.Content(e.ID)["member_device_id"].(string)
			if p := s.People[d]; p != nil && d != s.Local && p.In(e.Epoch) && r.reachable(p.Fingerprint) && !slices.Contains(all, d) {
				all = append(all, d)
			}
		}
		return all
	}
	if len(s.Participants()) <= smallGroup {
		return all
	}
	// Three by lot, the same for all events of everyone, and three neighbours.
	chosen := slices.Clone(all)
	slices.SortFunc(chosen, func(a, b string) int { return strings.Compare(lot(e.ID, a), lot(e.ID, b)) })
	chosen = chosen[:min(3, len(chosen))]
	for _, d := range r.ring(e, "") {
		if !slices.Contains(chosen, d) {
			chosen = append(chosen, d)
		}
	}
	return chosen
}

func lot(event, device string) string {
	h := sha256.Sum256([]byte(event + "\x00" + device))
	return string(h[:])
}

// ring returns the three members after this device whom it may reach, and who may
// have the event.
func (r *groupRun) ring(e group.Event, via string) []string {
	s := r.st.S
	all := s.Participants()
	at, _ := slices.BinarySearch(all, s.Local)
	var out []string
	for i := 1; i < len(all) && len(out) < 3; i++ {
		d := all[(at+i)%len(all)]
		p := s.People[d]
		if d != s.Local && d != via && d != e.Device && p.In(e.Epoch) && r.reachable(p.Fingerprint) {
			out = append(out, d)
		}
	}
	return out
}

// receive handles one frame. The second result is called when the changes are on
// the disk. Callers hold r.mu.
func (r *groupRun) receive(f groupFrame, now time.Time) (changed bool, then func()) {
	s := r.st.S
	from := group.DeviceID(f.from)
	member := s.People[from]
	if member == nil && from != s.Local {
		return false, nil
	}
	if r.ignored(from, now) {
		return false, nil
	}
	if r.link(f.from) == nil {
		return false, nil // the session is gone, or is not for this group
	}
	ms := now.UnixMilli()
	switch f.frame.(type) {
	case group.Event, group.SyncRequest:
		r.joined(from)
	}
	switch frame := f.frame.(type) {
	case group.Event:
		r.fresh.knows(frame.ID, from)
		out, changes, err := r.take(frame, from, now)
		if serr := r.stage(changes, from, true, now); serr != nil {
			return false, nil
		}
		if errors.Is(err, group.ErrRefused) || errors.Is(err, group.ErrEquivocation) {
			r.refuse(from, now)
		}
		if out.Held {
			r.wantSync(f.from)
		}
		if !out.Stored {
			return len(changes) > 0, nil
		}
		ack := group.StoreAck{GroupID: r.id, EventID: frame.ID, Recipient: s.Local, Received: ms}.Fields()
		return len(changes) > 0, func() { r.reply(f.from, ack, nil) }

	case group.StoreAck:
		if frame.Recipient != from {
			return false, nil
		}
		r.fresh.knows(frame.EventID, from)
		t := group.Task{To: from, Type: group.TaskEvent, ID: frame.EventID}
		if _, ok := r.st.Tasks[t.Key()]; ok {
			_ = r.st.Stage(group.Tx{Done: []string{t.Key()}})
			delete(r.tries, t.Key())
		}
		return false, nil

	case group.InviteResponse:
		return r.receiveAnswer(f.from, frame, now), nil

	case group.KeyPackage:
		held, changes, err := s.ReceiveKey(frame, from)
		if err != nil {
			r.refuse(from, now)
		}
		if held && len(r.keys) < maxPendingKeys {
			r.keys = append(r.keys, heldKey{frame, from})
			r.wantSync(f.from)
		}
		_ = r.stage(changes, from, false, now)
		return len(changes) > 0, nil

	case group.RosterPage:
		held, changes, _ := s.ReceivePage(frame, from, ms)
		if held {
			r.wantSync(f.from)
		}
		_ = r.stage(changes, from, false, now)
		return len(changes) > 0, nil

	case group.KeyRequest:
		epochs := s.AllowedEpochs(frame, from, ms)
		if len(epochs) == 0 || now.Sub(r.keyGiven[from]) < keyAnswer {
			return false, nil
		}
		r.keyGiven[from] = now
		var tx group.Tx
		for _, n := range epochs {
			tx.Add = append(tx.Add, group.Task{To: from, Type: group.TaskKey, ID: keyTask(n), Created: ms})
		}
		_ = r.st.Stage(tx)
		return false, nil

	case group.SyncRequest:
		if batch := r.answerSync(frame, from, now); batch != nil {
			return false, func() { r.reply(f.from, batch, nil) }
		}

	case group.SyncBatch:
		return r.receiveBatch(f.from, frame, now), nil

	case group.AttachmentRequest:
		r.files.answer(f.from, frame, now)

	case group.AttachmentBlock:
		return r.files.receive(f.from, frame), nil

	case group.TypingNote:
		if frame.Device == from && member != nil && member.Status == group.Active {
			r.setTyping(f.from, frame.On)
		}
	}
	return false, nil
}

// joined ends the sending of the roster: only who has it asks and speaks.
func (r *groupRun) joined(device string) {
	var tx group.Tx
	for k, t := range r.st.Tasks {
		if t.To == device && t.Type == group.TaskRoster {
			tx.Done = append(tx.Done, k)
			delete(r.tries, k)
		}
	}
	_ = r.st.Stage(tx)
}

func (r *groupRun) ignored(device string, now time.Time) bool {
	n := r.refused[device]
	return n != nil && now.Before(n.until)
}

func (r *groupRun) refuse(device string, now time.Time) {
	n := r.refused[device]
	if n == nil || now.Sub(n.since) > time.Minute {
		n = &refusals{since: now}
		r.refused[device] = n
	}
	if n.count++; n.count > refusedMax {
		n.until = now.Add(refusedPause)
	}
}

// settle does what a change may have made possible. Callers hold r.mu.
func (r *groupRun) settle(now time.Time) bool {
	changed := false
	for again := true; again; {
		again = false
		s := r.st.S
		keys := r.keys
		r.keys = nil
		for _, k := range keys {
			held, changes, _ := s.ReceiveKey(k.k, k.from)
			if held {
				r.keys = append(r.keys, k)
			}
			if len(changes) > 0 && r.stage(changes, k.from, false, now) == nil {
				again = true
			}
		}
		for _, h := range s.Ready() {
			if _, ok := s.Held[h.Event.ID]; !ok {
				continue
			}
			_, changes, _ := s.Retry(h, now.UnixMilli())
			if len(changes) > 0 && r.stage(changes, h.Via, true, now) == nil {
				again = true
			}
		}
		again = r.speak(now) || again
		again = r.propose(now) || again
		again = r.execute(now) || again
		changed = changed || again
	}
	r.tidy(now)
	r.leave(now)
	return changed
}

// tidy ends the invites and answers that have done their work.
func (r *groupRun) tidy(now time.Time) {
	var tx group.Tx
	for k, t := range r.st.Tasks {
		if t.Type != group.TaskInvite && t.Type != group.TaskAnswer {
			continue
		}
		if fields, _ := r.frameOf(t, now); fields == nil {
			tx.Done = append(tx.Done, k)
			delete(r.tries, k)
		}
	}
	_ = r.st.Stage(tx)
}

// speak sends what waited for the secret of the epoch.
func (r *groupRun) speak(now time.Time) bool {
	s, spoke := r.st.S, false
	for _, in := range slices.Clone(r.st.Intents) {
		if in.Kind == group.System || s.Frozen != nil || s.Keys[s.Epoch].Secret == nil {
			continue
		}
		_, changes, err := s.Emit(r.g.signer, in.Kind, in.Content, in.Target, now.UnixMilli())
		if errors.Is(err, group.ErrNoKey) {
			continue
		}
		if err == nil && r.stage(changes, "", false, now) != nil {
			return false
		}
		_ = r.st.Stage(group.Tx{Said: in.ID})
		spoke = true
	}
	return spoke
}

// propose asks the owner for what the user wants changed, one after another: a
// proposal counts only with the present head of the chain of control events.
func (r *groupRun) propose(now time.Time) bool {
	s := r.st.S
	if s.Frozen != nil || s.Keys[s.Epoch].Secret == nil || !s.IsMember() || s.IsOwner() {
		return false
	}
	for _, in := range r.st.Intents {
		if in.Kind != group.System {
			continue
		}
		was, sent := r.proposed[in.ID]
		if sent && !s.Executed[was.event] && was.head == s.Head && now.UnixMilli()-in.Created < group.InviteLifetime {
			// The owner may not want it, or be away: that must not hold up the rest.
			if now.Sub(was.at) < min(proposalWait, 20*r.g.e.cfg.Tick) {
				return false
			}
			continue
		}
		if !sent || !s.Executed[was.event] {
			e, changes, err := s.Emit(r.g.signer, group.System, in.Content, in.Target, now.UnixMilli())
			if err == nil && now.UnixMilli()-in.Created < group.InviteLifetime && was.count < proposalTimes {
				if r.stage(changes, "", false, now) != nil {
					return false
				}
				r.proposed[in.ID] = proposedAt{e.ID, s.Head, now, was.count + 1}
				return true
			}
		}
		delete(r.proposed, in.ID)
		_ = r.st.Stage(group.Tx{Said: in.ID})
		return true
	}
	return false
}

// execute carries out proposals as the owner.
func (r *groupRun) execute(now time.Time) bool {
	s := r.st.S
	if !s.IsOwner() {
		return false
	}
	proposals := s.Proposals()
	for _, id := range slices.Sorted(maps.Keys(proposals)) {
		p := proposals[id]
		if r.dropped[id] || p.Action == "invite" && !r.g.e.isContact(p.Fingerprint) {
			continue
		}
		changes, err := s.Execute(r.g.signer, id, p, now.UnixMilli())
		if errors.Is(err, group.ErrNoKey) {
			return false
		}
		if err != nil || r.stage(changes, "", false, now) != nil {
			r.dropped[id] = true
			continue
		}
		if p.Action == "invite" {
			r.sendInvite(group.DeviceID(p.Fingerprint), now)
		}
		return true
	}
	return false
}

// leave ends the group for this device when it was removed.
func (r *groupRun) leave(now time.Time) {
	s := r.st.S
	me := s.Me()
	if me == nil || me.Status != group.Left && me.Status != group.Banned {
		return
	}
	var tx group.Tx
	for k, t := range r.st.Tasks {
		// What was said before the end may still be on its way, but not for ever.
		if t.Type != group.TaskEvent || r.st.Local.Hidden && now.UnixMilli()-t.Created > int64(time.Hour/time.Millisecond) {
			tx.Done = append(tx.Done, k)
		}
	}
	_ = r.st.Stage(tx)
	for _, in := range slices.Clone(r.st.Intents) {
		_ = r.st.Stage(group.Tx{Said: in.ID})
	}
	if r.st.Local.Hidden && len(r.st.Tasks) == 0 && s.Owner != "" {
		if err := r.st.Leave(); err == nil {
			r.files.clear()
		}
	}
}

// due does what depends on the time. Callers hold r.mu.
func (r *groupRun) due(now time.Time) bool {
	s := r.st.S
	changed := false
	r.returns(now)
	if !r.settled {
		r.settled = true
		changed = r.settle(now)
	}
	if len(r.st.Intents) > 0 && (r.speak(now) || r.propose(now)) {
		changed = true
		r.settle(now)
	}
	changed = r.sendRead(now) || changed
	changed = r.tellOnion(now) || changed
	changed = r.tellHeir(now) || changed
	r.leave(now)
	if now.After(r.expiryAt) {
		r.expiryAt = now.Add(time.Hour)
		for _, d := range s.ExpiredInvites(now.UnixMilli()) {
			if _, changes, err := s.Remove(r.g.signer, d, false, "", now.UnixMilli()); err == nil && r.stage(changes, "", false, now) == nil {
				changed = true
			}
		}
	}
	r.renew(now)
	r.askKeys(now)
	r.passOn(now)
	r.sync(now)
	r.files.due(now)
	return changed
}

// askKeys asks the owner for secrets that are missing.
func (r *groupRun) askKeys(now time.Time) {
	s := r.st.S
	missing := s.MissingKeys()
	if len(missing) == 0 || s.IsOwner() {
		r.keyMiss = time.Time{}
		return
	}
	if r.keyMiss.IsZero() {
		r.keyMiss = now
	}
	owner := s.People[s.Owner]
	wait := min(5*time.Second, 5*r.g.e.cfg.Tick)
	if owner == nil || now.Sub(r.keyMiss) < wait || now.Sub(r.keyAsked) < keyRepeat || r.link(owner.Fingerprint) == nil {
		return
	}
	q, err := group.KeyRequest{ID: newGroupID(), GroupID: r.id, Device: s.Local, Epochs: missing[:min(len(missing), 64)], Created: now.UnixMilli()}.Sign(r.g.signer)
	if err != nil {
		return
	}
	r.keyAsked = now
	r.reply(owner.Fingerprint, q.Fields(), nil)
}

// --- sending ---

// reply queues a frame that is not repeated. Callers hold r.mu.
func (r *groupRun) reply(fingerprint string, fields group.Fields, done func(bool)) {
	if len(r.replies[fingerprint]) >= groupReplies {
		if done != nil {
			done(false)
		}
		return
	}
	r.replies[fingerprint] = append(r.replies[fingerprint], groupReply{fields, done})
	r.startSender(fingerprint)
}

// pump starts a sender for everyone for whom something is due. Callers hold r.mu.
func (r *groupRun) pump(now time.Time) {
	s := r.st.S
	links := map[string]*groupLink{}
	for key, t := range r.st.Tasks {
		p := s.People[t.To]
		if p == nil || r.sending[p.Fingerprint] {
			continue
		}
		link, seen := links[t.To]
		if !seen {
			link = r.link(p.Fingerprint)
			links[t.To] = link
		}
		if link != nil && r.isDue(key, t, link.s, now) {
			r.startSender(p.Fingerprint)
		}
	}
}

func (r *groupRun) isDue(key string, t group.Task, s *session.Session, now time.Time) bool {
	try := r.tries[key]
	if try == nil || try.session != s && (t.Type != group.TaskInvite || try.count < inviteTimes) {
		return true
	}
	return !now.Before(try.next)
}

func (r *groupRun) startSender(fingerprint string) {
	if r.sending[fingerprint] || r.closed {
		return
	}
	r.sending[fingerprint] = true
	r.g.e.wg.Add(1)
	go r.sender(fingerprint)
}

// sender sends to one member what is due, one frame after another.
func (r *groupRun) sender(fingerprint string) {
	defer r.g.e.wg.Done()
	for {
		r.mu.Lock()
		if r.closed || r.g.e.ctx.Err() != nil {
			r.sending[fingerprint] = false
			r.mu.Unlock()
			return
		}
		link := r.link(fingerprint)
		if list := r.replies[fingerprint]; len(list) > 0 {
			if len(list) == 1 {
				delete(r.replies, fingerprint)
			} else {
				r.replies[fingerprint] = list[1:]
			}
			r.mu.Unlock()
			sent := link != nil && r.g.e.sendGroup(link, list[0].fields) == nil
			if list[0].done != nil {
				list[0].done(sent)
			}
			continue
		}
		key, fields := r.next(fingerprint, link)
		if key == "" {
			r.sending[fingerprint] = false
			r.mu.Unlock()
			return
		}
		r.mu.Unlock()
		err := r.g.e.sendGroup(link, fields)
		r.mu.Lock()
		r.sent(key, link.s, err)
		r.mu.Unlock()
	}
}

// next returns the task that is due first. Tasks that make no sense any more are
// dropped. Callers hold r.mu.
func (r *groupRun) next(fingerprint string, link *groupLink) (string, group.Fields) {
	if link == nil || r.failed || r.st.Damaged {
		return "", nil
	}
	now := time.Now()
	device := group.DeviceID(fingerprint)
	type due struct {
		key string
		t   group.Task
	}
	var list []due
	for key, t := range r.st.Tasks {
		if t.To == device && r.isDue(key, t, link.s, now) {
			list = append(list, due{key, t})
		}
	}
	order := func(t group.Task) (int, int64) {
		switch t.Type {
		case group.TaskInvite, group.TaskAnswer:
			return 0, 0
		case group.TaskEvent:
			if e := r.st.S.Entries[t.ID]; e != nil {
				return 1, e.Event.Sequence
			}
			return 1, 0
		case group.TaskKey:
			return 2, 0
		}
		return 3, 0
	}
	slices.SortFunc(list, func(a, b due) int {
		if a.t.Created != b.t.Created {
			return int(min(max(a.t.Created-b.t.Created, -1), 1))
		}
		x, n := order(a.t)
		y, m := order(b.t)
		if x != y {
			return x - y
		}
		if n != m {
			return int(min(max(n-m, -1), 1))
		}
		return strings.Compare(a.key, b.key)
	})
	for _, d := range list {
		fields, later := r.frameOf(d.t, now)
		if fields != nil {
			return d.key, fields
		}
		if !later {
			_ = r.st.Stage(group.Tx{Done: []string{d.key}})
			delete(r.tries, d.key)
		}
	}
	return "", nil
}

// frameOf makes the frame of a task. later means that it cannot be made yet.
func (r *groupRun) frameOf(t group.Task, now time.Time) (fields group.Fields, later bool) {
	s := r.st.S
	p := s.People[t.To]
	if p == nil {
		return nil, false
	}
	switch t.Type {
	case group.TaskEvent:
		entry := s.Entries[t.ID]
		if entry == nil || entry.Buried || entry.Forgotten || !p.In(entry.Event.Epoch) && !entry.Event.Kind.Control() {
			return nil, false
		}
		if !slices.Contains(s.Participants(), t.To) && entry.Event.Kind != group.MemberRemoved {
			return nil, false
		}
		return entry.Event.Fields(), false
	case group.TaskKey:
		if len(t.ID) != 8 {
			return nil, false
		}
		k, err := s.MakeKey(r.g.signer, t.To, int64(binary.BigEndian.Uint64([]byte(t.ID))), now.UnixMilli())
		if err != nil {
			return nil, false
		}
		return k.Fields(), false
	case group.TaskRoster:
		if !slices.Contains(s.Participants(), t.To) {
			return nil, false
		}
		return t.Frame, false
	case group.TaskInvite:
		if p.Status != group.Invited || now.UnixMilli()-t.Created > group.InviteLifetime {
			return nil, false
		}
		return t.Frame, false
	case group.TaskAnswer:
		if s.Me() == nil || s.Me().Status != group.Joining || now.UnixMilli()-t.Created > group.InviteLifetime {
			return nil, false
		}
		return t.Frame, false
	}
	return nil, false
}

func (r *groupRun) ackWait() time.Duration { return min(ackWait, 100*r.g.e.cfg.Tick) }

// sent notes the outcome of a task. Callers hold r.mu.
func (r *groupRun) sent(key string, s *session.Session, err error) {
	t, ok := r.st.Tasks[key]
	if !ok || r.closed {
		return
	}
	try := r.tries[key]
	if try == nil {
		try = &groupTry{}
		r.tries[key] = try
	}
	try.session = s
	now := time.Now()
	if err == nil {
		switch t.Type {
		case group.TaskKey:
			_ = r.st.Stage(group.Tx{Done: []string{key}})
			delete(r.tries, key)
			return
		case group.TaskInvite:
			try.count++
			try.next = now.Add(inviteRepeat)
			return
		case group.TaskAnswer:
			// Nothing acknowledges an answer, and the owner drops one it cannot
			// take yet (full queue, session not introduced): ask again soon at
			// first, then from time to time.
			try.count++
			try.next = now.Add(min(r.ackWait()<<min(try.count-1, 10), answerRepeat))
			return
		}
		if try.count == 0 {
			try.count++
			try.next = now.Add(r.ackWait())
			return
		}
	}
	try.count++
	delay := min(sendFirst<<min(try.count-1, 10), sendMax)
	if err == nil {
		delay = max(delay, r.ackWait())
	}
	try.next = now.Add(delay + time.Duration(rand.Int64N(int64(delay)/5+1)))
}

// --- sync ---

func (r *groupRun) wantSync(fingerprint string) {
	y := r.syncs[fingerprint]
	if y == nil {
		y = &groupSync{fingerprint: fingerprint}
		r.syncs[fingerprint] = y
	}
	y.wanted = true
}

// sync asks members for what is missing here: each when a session with it begins,
// and some from time to time. Callers hold r.mu.
func (r *groupRun) sync(now time.Time) {
	s := r.st.S
	if !s.IsMember() {
		return
	}
	var online []string
	for _, d := range s.Participants() {
		if d == s.Local {
			continue
		}
		fp := s.People[d].Fingerprint
		link := r.link(fp)
		if link == nil {
			continue
		}
		online = append(online, fp)
		if y := r.syncs[fp]; y == nil || y.session != link.s {
			r.wantSync(fp)
			r.syncs[fp].session = link.s
		}
	}
	if r.nextSync.IsZero() {
		r.nextSync = now.Add(syncEvery)
	}
	if now.After(r.nextSync) {
		r.nextSync = now.Add(syncEvery*4/5 + time.Duration(rand.Int64N(int64(syncEvery)*2/5)))
		rand.Shuffle(len(online), func(i, j int) { online[i], online[j] = online[j], online[i] })
		for _, fp := range online[:min(syncPeers, len(online))] {
			r.wantSync(fp)
		}
	}
	if r.syncing != nil && now.After(r.syncing.until) {
		r.syncing = nil
	}
	if r.syncing != nil {
		return
	}
	// Who waited longest comes first, or one could keep out the others.
	slices.SortStableFunc(online, func(a, b string) int { return r.lastSync(a).Compare(r.lastSync(b)) })
	for _, fp := range online {
		if y := r.syncs[fp]; y != nil && y.wanted {
			y.wanted, y.cursors, y.chunk, y.rounds, y.idle, y.began, y.served = false, map[string]int64{}, 0, 0, 0, now, now
			y.skip = map[string]bool{}
			r.askSync(y, now)
			return
		}
	}
}

func (r *groupRun) lastSync(fingerprint string) time.Time {
	if y := r.syncs[fingerprint]; y != nil {
		return y.served
	}
	return time.Time{}
}

// askSync asks for the next events of one round.
func (r *groupRun) askSync(y *groupSync, now time.Time) {
	link := r.link(y.fingerprint)
	if link == nil || y.rounds >= syncRounds {
		r.syncing = nil
		return
	}
	if now.Sub(y.began) > syncTurn {
		// It goes on after the others.
		r.syncing, y.wanted = nil, true
		return
	}
	all := r.st.S.Cursors()
	devices := slices.Sorted(maps.Keys(all))
	cursors := map[string]int64{}
	for ; len(cursors) == 0; y.chunk++ {
		start := y.chunk * group.MaxSyncCursors
		if start >= len(devices) {
			r.syncing = nil
			r.synced, r.st.S.Returning = now, false
			return
		}
		for _, d := range devices[start:min(start+group.MaxSyncCursors, len(devices))] {
			if !y.skip[d] && !r.flooded(d, now) {
				cursors[d] = max(all[d], y.cursors[d])
			}
		}
	}
	y.chunk--
	q, err := group.SyncRequest{ID: newGroupID(), GroupID: r.id, Device: r.st.S.Local, Cursors: cursors, Created: now.UnixMilli()}.Sign(r.g.signer)
	if err != nil {
		r.syncing = nil
		return
	}
	timeout := syncTimeout
	if sessionRoute(link.s) == Onion {
		timeout = syncTimeoutTor
	}
	y.id, y.until = q.ID, now.Add(timeout)
	y.rounds++
	r.syncing = y
	r.reply(y.fingerprint, q.Fields(), nil)
}

func (r *groupRun) receiveBatch(from string, b group.SyncBatch, now time.Time) bool {
	y := r.syncing
	if y == nil || y.fingerprint != from || y.id != b.ID {
		return false
	}
	s, device := r.st.S, group.DeviceID(from)
	changed, advanced, news := false, false, false
	var graves []group.Event
	authors := map[string]bool{}
	for _, e := range b.Events {
		authors[e.Device] = true
		if e.Sequence > max(s.Cursors()[e.Device], y.cursors[e.Device]) {
			y.cursors[e.Device] = e.Sequence
			advanced = true
		}
		if e.Tombstone {
			graves = append(graves, e)
			continue
		}
		out, changes, err := r.take(e, device, now)
		news = news || out.New || out.Held && len(changes) > 0
		if errors.Is(err, group.ErrEquivocation) {
			r.refuse(device, now)
		}
		if r.stage(changes, device, true, now) != nil {
			return changed
		}
		changed = changed || len(changes) > 0
	}
	for _, e := range graves {
		out, changes, _ := r.take(e, device, now)
		news = news || out.New
		if r.stage(changes, device, false, now) != nil {
			return changed
		}
		changed = changed || len(changes) > 0
	}
	if y.idle++; news {
		y.idle = 0
	} else if y.idle >= syncIdle {
		// Others may have said something too.
		maps.Copy(y.skip, authors)
		y.idle = 0
	}
	if b.More && !advanced {
		r.syncing = nil
		return changed
	}
	if !b.More {
		y.chunk++
	}
	r.askSync(y, now)
	return changed
}

// answerSync returns the events that a member asks for.
func (r *groupRun) answerSync(q group.SyncRequest, from string, now time.Time) group.Fields {
	s := r.st.S
	p := s.People[from]
	if q.Device != from || !slices.Contains(s.Participants(), from) || !s.IsMember() {
		return nil
	}
	if q.Signature != "" && q.Verify(p.Key()) != nil {
		r.refuse(from, now)
		return nil
	}
	r.compare(q.Cursors, from)
	b := r.asked[from]
	if b == nil {
		b = &bucket{tokens: 20, at: now}
		r.asked[from] = b
	}
	if !b.take(now) {
		return nil
	}
	batch := group.SyncBatch{ID: q.ID, GroupID: r.id}
	size := 0
	for _, device := range slices.Sorted(maps.Keys(q.Cursors)) {
		// A device that is not known here brings nothing, and does no harm.
		events, more := s.Since(device, q.Cursors[device], p, group.MaxSyncEvents-len(batch.Events))
		for _, e := range events {
			n := group.Size(e.Fields())
			if len(batch.Events) > 0 && size+n > group.MaxSend-4096 {
				more = true
				break
			}
			size += n
			batch.Events = append(batch.Events, e)
		}
		if more {
			batch.More = true
			break
		}
	}
	return batch.Fields()
}

// --- typing ---

func (r *groupRun) setTyping(fingerprint string, on bool) {
	if t := r.typing[fingerprint]; t != nil {
		t.Stop()
	} else if !on {
		return
	}
	delete(r.typing, fingerprint)
	if on {
		r.typing[fingerprint] = time.AfterFunc(r.g.e.cfg.TypingTTL, func() {
			r.mu.Lock()
			defer r.mu.Unlock()
			if !r.closed {
				r.setTyping(fingerprint, false)
			}
		})
	}
	r.g.e.bus.publish(Event{Kind: KindGroup, ID: r.id, Reason: GroupTyping, Peer: fingerprint, Typing: on})
}
