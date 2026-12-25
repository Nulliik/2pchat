package engine

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"hash"
	"io"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"

	"twopchat/core/pkg/crypto"
	"twopchat/core/pkg/group"
)

const (
	blocksDir          = "blocks"
	blockTimeout       = time.Minute
	blockTimeoutTor    = 4 * time.Minute
	blockPause         = 5 * time.Minute // for who did not answer
	maxGroupDownloads  = 200
	maxGroupBytes      = 8 << 30
	autoVoice          = 5 << 20
	autoSticker        = 5 << 20
	serveBytes         = 64 << 20 // to one member in a minute
	groupFilesAtOnce   = 2
	groupFilesCleaning = time.Hour
	blockAge           = time.Hour // of a block that no message names yet
)

// groupFiles are the attachments of a group. Blocks lie on the disk as they travel:
// encrypted with a key that only the event holds. Callers hold r.mu.
type groupFiles struct {
	r       *groupRun
	dir     string
	asked   map[string]*blockRequest // by request
	idle    map[string]time.Time     // by event and member: when it did not answer
	served  map[string]*serving
	cleanAt time.Time
	size    int64 // of all blocks; -1 until counted
}

type blockRequest struct {
	fingerprint string
	event       string
	cids        []string
	until       time.Time
	timeout     time.Duration
}

type serving struct {
	since time.Time
	bytes int64
}

func (f *groupFiles) init(r *groupRun) {
	f.r = r
	f.dir = filepath.Join(group.GroupDir(r.g.dir, r.id), blocksDir)
	f.asked, f.idle, f.served, f.size = map[string]*blockRequest{}, map[string]time.Time{}, map[string]*serving{}, -1
}

func (f *groupFiles) path(cid string) string { return filepath.Join(f.dir, group.BlockName(cid)) }

func (f *groupFiles) has(b group.Block) bool {
	info, err := os.Stat(f.path(b.CID))
	return err == nil && info.Size() == b.Size+16
}

func (f *groupFiles) read(cid string) ([]byte, error) {
	sealed, err := os.ReadFile(f.path(cid))
	if err != nil {
		return nil, ErrFile
	}
	if !group.BlockIs(cid, sealed) {
		_ = os.Remove(f.path(cid))
		return nil, ErrFile
	}
	return sealed, nil
}

func (f *groupFiles) write(cid string, sealed []byte) error {
	if group.BlockName(cid) == "" || os.MkdirAll(f.dir, 0o700) != nil {
		return ErrFile
	}
	tmp, err := os.CreateTemp(f.dir, ".new-*")
	if err != nil {
		return ErrFile
	}
	_, err = tmp.Write(sealed)
	if closeErr := tmp.Close(); err == nil {
		err = closeErr
	}
	if err == nil {
		err = os.Rename(tmp.Name(), f.path(cid))
	}
	if err != nil {
		_ = os.Remove(tmp.Name())
		return ErrFile
	}
	return nil
}

// missing returns the blocks of a message that are not here.
func (f *groupFiles) missing(event string) (cids []string, total int) {
	for _, m := range f.r.st.S.Manifests(event) {
		for _, b := range m.Blocks {
			total++
			if !f.has(b) && !slices.Contains(cids, b.CID) {
				cids = append(cids, b.CID)
			}
		}
	}
	return cids, total
}

// automatic reports whether a message is fetched without being asked for:
// voice and stickers, if they are small, and any message whose files are all
// smaller than the user's limit (see SetGroupAutoReceive).
func automatic(list []group.Manifest, limit int64) bool {
	if len(list) == 0 {
		return false
	}
	if limit > 0 && !slices.ContainsFunc(list, func(m group.Manifest) bool { return m.Size <= 0 || m.Size >= limit }) {
		return true
	}
	if len(list) != 1 {
		return false
	}
	m := list[0]
	return strings.HasPrefix(m.Mime, "audio/") && m.Size <= autoVoice ||
		strings.HasPrefix(m.Name, stickerPrefix) && strings.HasPrefix(m.Mime, "image/") && m.Size <= autoSticker
}

// maxGroupAuto bounds the limit SetGroupAutoReceive takes.
const maxGroupAuto = 100 << 20

// SetGroupAutoReceive makes group messages whose files are each smaller than
// limit bytes fetched as they arrive, as files from contacts are; 0 leaves only
// voice and stickers.
func (e *Engine) SetGroupAutoReceive(limit int64) error {
	if limit < 0 || limit > maxGroupAuto {
		return errors.New("group auto receive limit")
	}
	e.groupAuto.Store(limit)
	return nil
}

// want marks a message for fetching.
func (f *groupFiles) want(event string) {
	local := f.r.st.Local
	if slices.Contains(local.Wanted, event) {
		return
	}
	local.Wanted = append(slices.Clone(local.Wanted), event)
	if n := len(local.Wanted); n > maxGroupDownloads {
		local.Wanted = local.Wanted[n-maxGroupDownloads:]
	}
	_ = f.r.st.Stage(group.Tx{Local: &local})
}

func (f *groupFiles) unwant(event string) {
	local := f.r.st.Local
	if !slices.Contains(local.Wanted, event) {
		return
	}
	local.Wanted = slices.DeleteFunc(slices.Clone(local.Wanted), func(id string) bool { return id == event })
	_ = f.r.st.Stage(group.Tx{Local: &local})
}

// expects reports whether a block was asked for, before it is read further.
func (f *groupFiles) expects(fingerprint string, b group.AttachmentBlock) bool {
	f.r.mu.Lock()
	defer f.r.mu.Unlock()
	q := f.asked[b.ID]
	return q != nil && q.fingerprint == fingerprint && slices.Contains(q.cids, b.CID)
}

func (f *groupFiles) receive(fingerprint string, b group.AttachmentBlock) bool {
	q := f.asked[b.ID]
	if q == nil || q.fingerprint != fingerprint || b.Device != group.DeviceID(fingerprint) || !slices.Contains(q.cids, b.CID) {
		return false
	}
	if f.write(b.CID, b.Data) != nil {
		delete(f.asked, b.ID)
		f.unwant(q.event)
		return true
	}
	if f.size >= 0 {
		f.size += int64(len(b.Data))
	}
	q.cids = slices.DeleteFunc(slices.Clone(q.cids), func(cid string) bool { return cid == b.CID })
	q.until = time.Now().Add(q.timeout)
	if len(q.cids) == 0 {
		delete(f.asked, b.ID)
		f.fetch(time.Now())
	}
	return true
}

// answer sends the blocks a member asks for.
func (f *groupFiles) answer(fingerprint string, q group.AttachmentRequest, now time.Time) {
	s, device := f.r.st.S, group.DeviceID(fingerprint)
	entry := s.Entries[q.EventID]
	if q.Device != device || entry == nil || !s.People[device].In(entry.Event.Epoch) || !slices.Contains(s.Participants(), device) {
		return
	}
	allowed := map[string]bool{}
	for _, m := range s.Manifests(q.EventID) {
		for _, b := range m.Blocks {
			allowed[b.CID] = true
		}
	}
	for _, cid := range q.CIDs {
		if !allowed[cid] {
			f.r.refuse(device, now)
			return
		}
	}
	budget := f.served[device]
	if budget == nil || now.Sub(budget.since) > time.Minute {
		budget = &serving{since: now}
		f.served[device] = budget
	}
	for _, cid := range q.CIDs {
		sealed, err := f.read(cid)
		if err != nil {
			continue
		}
		if budget.bytes += int64(len(sealed)); budget.bytes > serveBytes || len(f.r.replies[fingerprint]) > 2*group.MaxCIDs {
			return
		}
		f.r.reply(fingerprint, group.AttachmentBlock{ID: q.ID, GroupID: f.r.id, Device: s.Local, CID: cid, Data: sealed}.Fields(), nil)
	}
}

func (f *groupFiles) due(now time.Time) {
	for id, q := range f.asked {
		if now.After(q.until) {
			delete(f.asked, id)
			f.idle[q.event+group.DeviceID(q.fingerprint)] = now
		}
	}
	f.fetch(now)
	if now.After(f.cleanAt) {
		f.cleanAt = now.Add(groupFilesCleaning)
		f.clean(now)
	}
}

// fetch asks for what is wanted, each message of one member at a time.
func (f *groupFiles) fetch(now time.Time) {
	if len(f.r.st.Local.Wanted) == 0 || !f.r.st.S.IsMember() {
		return
	}
	s := f.r.st.S
	for _, event := range f.r.st.Local.Wanted {
		if len(f.asked) >= groupFilesAtOnce {
			return
		}
		if slices.ContainsFunc(slices.Collect(maps.Values(f.asked)), func(q *blockRequest) bool { return q.event == event }) {
			continue
		}
		missing, total := f.missing(event)
		if len(missing) == 0 {
			f.unwant(event)
			if total > 0 {
				f.r.note(GroupChanged)
			}
			f.fetch(now)
			return
		}
		if f.size >= 0 && f.size+int64(len(missing))*group.BlockSize > maxGroupBytes {
			f.unwant(event)
			return
		}
		author := s.Entries[event].Event.Device
		others := slices.DeleteFunc(s.Participants(), func(d string) bool { return d == s.Local || now.Sub(f.idle[event+d]) < blockPause })
		slices.SortStableFunc(others, func(a, b string) int {
			if (a == author) != (b == author) && f.idle[event+author].IsZero() {
				if a == author {
					return -1
				}
				return 1
			}
			return f.idle[event+a].Compare(f.idle[event+b])
		})
		for _, d := range others {
			fp := s.People[d].Fingerprint
			link := f.r.link(fp)
			if link == nil {
				continue
			}
			timeout := blockTimeout
			if sessionRoute(link.s) == Onion {
				timeout = blockTimeoutTor
			}
			q := group.AttachmentRequest{ID: newGroupID(), GroupID: f.r.id, EventID: event, Device: s.Local, CIDs: missing[:min(len(missing), group.MaxCIDs)]}
			f.asked[q.ID] = &blockRequest{fp, event, q.CIDs, now.Add(timeout), timeout}
			f.r.reply(fp, q.Fields(), nil)
			break
		}
	}
}

// clean removes blocks that no message names any more.
func (f *groupFiles) clean(now time.Time) {
	items, err := os.ReadDir(f.dir)
	if err != nil {
		f.size = 0
		return
	}
	named := map[string]bool{}
	s := f.r.st.S
	for _, id := range s.Order {
		for _, m := range s.Manifests(id) {
			for _, b := range m.Blocks {
				named[b.CID] = true
			}
		}
	}
	f.size = 0
	for _, item := range items {
		info, err := item.Info()
		if err != nil {
			continue
		}
		if !named[item.Name()] && now.Sub(info.ModTime()) > blockAge {
			_ = os.Remove(filepath.Join(f.dir, item.Name()))
			continue
		}
		f.size += info.Size()
	}
}

func (f *groupFiles) clear() {
	clear(f.asked)
	f.size = 0
	_ = os.RemoveAll(f.dir)
}

// GroupFile is a file to send: a path, or its content.
type GroupFile struct {
	Path string `json:"path,omitempty"`
	Data []byte `json:"data,omitempty"`
	Name string `json:"name"`
	Mime string `json:"mime,omitempty"`
	// Meta names a stored file instead: one of Peer, or one sent from here.
	Meta     string `json:"meta,omitempty"`
	Peer     string `json:"peer,omitempty"`
	Outgoing bool   `json:"outgoing,omitempty"`
	// Group, Event and Index name an attachment of a group instead.
	Group string `json:"group,omitempty"`
	Event string `json:"event,omitempty"`
	Index int    `json:"index,omitempty"`
}

// sendMedia encrypts files and sends a message with them.
func (r *groupRun) sendMedia(c GroupCommand) (string, error) {
	if len(c.Files) == 0 || len(c.Files) > group.MaxFiles {
		return "", ErrFile
	}
	r.mu.Lock()
	ok := !r.closed && !r.failed && !r.st.Damaged && r.st.S.CanPost(group.PostMedia)
	r.mu.Unlock()
	if !ok {
		return "", group.ErrDenied
	}
	var manifests []group.Manifest
	for _, file := range c.Files {
		m, err := r.seal(file)
		if err != nil {
			return "", err
		}
		manifests = append(manifests, m)
	}
	return r.act(func(s *group.State, now time.Time) (string, error) {
		return r.made(now)(s.Attach(r.g.signer, manifests, c.Text, now.UnixMilli()))
	})
}

func (r *groupRun) seal(file GroupFile) (group.Manifest, error) {
	var copied *GroupMedia
	if file.Group != "" {
		media, err := r.g.e.OpenGroupFile(file.Group, file.Event, file.Index)
		if err != nil {
			return group.Manifest{}, ErrFile
		}
		defer media.Close()
		copied, file.Name, file.Mime = media, media.m.Name, media.m.Mime
	}
	if file.Meta != "" && file.Name == "" {
		if ref, err := parseFile(file.Meta); err == nil {
			file.Name = ref.FileName
		}
	}
	if file.Mime == "" {
		file.Mime = mimeOf(file.Name)
	}
	m := group.NewManifest(file.Name, file.Mime)
	if m.Name == "" {
		return m, ErrFile
	}
	var in io.Reader = bytes.NewReader(file.Data)
	size := int64(len(file.Data))
	if copied != nil {
		pr, done := copied.stream()
		defer done()
		in, size = pr, copied.Size()
	} else if file.Meta != "" {
		stored, err := r.g.e.OpenMedia(StoredFile{Peer: file.Peer, Outgoing: file.Outgoing, Meta: file.Meta})
		if err != nil {
			return m, ErrFile
		}
		defer stored.Close()
		in, size = io.NewSectionReader(stored, 0, stored.Size()), stored.Size()
	} else if file.Path != "" {
		opened, err := os.Open(file.Path)
		if err != nil {
			return m, ErrFile
		}
		defer opened.Close()
		info, err := opened.Stat()
		if err != nil || !info.Mode().IsRegular() || info.Size() > group.MaxAttachment {
			return m, ErrFile
		}
		in, size = opened, info.Size()
	}
	// Pictures and videos go without what they say about where and by whom they
	// were made, as in a conversation of two.
	in, size, err := sendable(in, size)
	if err != nil {
		return m, ErrFile
	}
	h := sha256.New()
	buffer := make([]byte, group.BlockSize)
	defer crypto.Zeroize(buffer)
	for {
		n, err := io.ReadFull(in, buffer)
		if n > 0 {
			h.Write(buffer[:n])
			sealed, serr := m.SealBlock(buffer[:n])
			if serr != nil {
				return m, ErrFile
			}
			if werr := r.files.write(m.Blocks[len(m.Blocks)-1].CID, sealed); werr != nil {
				return m, werr
			}
		}
		if err == io.EOF || err == io.ErrUnexpectedEOF {
			break
		}
		if err != nil {
			return m, ErrFile
		}
	}
	if m.Size != size {
		return m, ErrFile // it changed meanwhile
	}
	m.Hash = hex.EncodeToString(h.Sum(nil))
	return m, nil
}

// mimeOf names the kind of a file, as Kotlin expects it.
func mimeOf(name string) string {
	switch strings.ToLower(filepath.Ext(name)) {
	case ".jpg", ".jpeg":
		return "image/jpeg"
	case ".png":
		return "image/png"
	case ".webp":
		return "image/webp"
	case ".gif":
		return "image/gif"
	case ".mp4", ".m4v":
		return "video/mp4"
	case ".m4a":
		return "audio/mp4"
	case ".aac":
		return "audio/aac"
	case ".ogg", ".opus":
		return "audio/ogg"
	case ".mp3":
		return "audio/mpeg"
	case ".wav":
		return "audio/wav"
	}
	return "application/octet-stream"
}

// ReadGroupSticker returns an attachment that is a sticker.
func (e *Engine) ReadGroupSticker(id, event string, index int) ([]byte, error) {
	data, err := e.ReadGroupFile(id, event, index)
	if err != nil || !validSticker(data) {
		return nil, ErrFile
	}
	return data, nil
}

// download fetches the attachments of a message, or stops that.
func (r *groupRun) download(c GroupCommand) error {
	_, err := r.act(func(s *group.State, now time.Time) (string, error) {
		if len(s.Manifests(c.Event)) == 0 {
			return "", ErrFile
		}
		if c.On {
			r.files.want(c.Event)
			r.files.fetch(now)
		} else {
			r.files.unwant(c.Event)
			maps.DeleteFunc(r.files.asked, func(_ string, q *blockRequest) bool { return q.event == c.Event })
		}
		return "", nil
	})
	return err
}

// GroupMedia reads a complete attachment piece by piece.
type GroupMedia struct {
	e *Engine
	m group.Manifest
	f *groupFiles

	mu     sync.Mutex
	index  int
	plain  []byte
	closed bool
}

// OpenGroupFile opens an attachment all of whose blocks are here.
func (e *Engine) OpenGroupFile(id, event string, index int) (*GroupMedia, error) {
	r := e.hub().get(id)
	if r == nil {
		return nil, ErrNoGroup
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.closed {
		return nil, ErrClosed
	}
	list := r.st.S.Manifests(event)
	if index < 0 || index >= len(list) {
		return nil, ErrFile
	}
	for _, b := range list[index].Blocks {
		if !r.files.has(b) {
			return nil, ErrFile
		}
	}
	return &GroupMedia{e: e, m: list[index], f: &r.files, index: -1}, nil
}

// Size returns the length of the content.
func (g *GroupMedia) Size() int64 { return g.m.Size }

// ReadAt implements io.ReaderAt.
func (g *GroupMedia) ReadAt(p []byte, off int64) (int, error) {
	g.mu.Lock()
	defer g.mu.Unlock()
	if g.closed || g.e.ctx.Err() != nil {
		return 0, ErrClosed
	}
	if off < 0 {
		return 0, ErrFile
	}
	done := 0
	for done < len(p) {
		if off >= g.m.Size {
			return done, io.EOF
		}
		i := int(off / g.m.BlockSize)
		if i != g.index {
			sealed, err := g.f.read(g.m.Blocks[i].CID)
			if err != nil {
				return done, ErrFile
			}
			plain, err := g.m.OpenBlock(i, sealed)
			if err != nil {
				return done, ErrFile
			}
			crypto.Zeroize(g.plain)
			g.index, g.plain = i, plain
		}
		n := copy(p[done:], g.plain[off-int64(i)*g.m.BlockSize:])
		done += n
		off += int64(n)
	}
	return done, nil
}

// Close ends reading.
func (g *GroupMedia) Close() {
	g.mu.Lock()
	defer g.mu.Unlock()
	if !g.closed {
		g.closed = true
		crypto.Zeroize(g.plain)
		crypto.Zeroize(g.m.Key)
	}
}

// copyTo writes the content and checks it as a whole.
func (g *GroupMedia) copyTo(w io.Writer) error {
	h := sha256.New()
	if _, err := io.Copy(io.MultiWriter(w, h), io.NewSectionReader(g, 0, g.m.Size)); err != nil {
		return ErrFile
	}
	return g.check(h)
}

// stream returns the content. It ends with an error if the content as a whole is
// not what the message says.
func (g *GroupMedia) stream() (io.Reader, func()) {
	pr, pw := io.Pipe()
	done := make(chan struct{})
	go func() {
		defer close(done)
		_ = pw.CloseWithError(g.copyTo(pw))
	}()
	return pr, func() {
		_ = pr.Close()
		<-done
	}
}

// ForwardGroupFile prepares a copy of an attachment for a contact, with a key of
// its own. The content is never written in the clear.
func (e *Engine) ForwardGroupFile(id, event string, index int, label FileLabel, message string) (string, error) {
	media, err := e.OpenGroupFile(id, event, index)
	if err != nil {
		return "", err
	}
	defer media.Close()
	if e.cfg.StateDir == "" || !validID(message) || media.Size() < 1 || media.Size() > maxFileSize {
		return "", ErrFile
	}
	label.Name = media.m.Name
	in, done := media.stream()
	defer done()
	return e.sealFile(in, media.Size(), label, message)
}

func (g *GroupMedia) check(h hash.Hash) error {
	if hex.EncodeToString(h.Sum(nil)) != g.m.Hash {
		return ErrFile
	}
	return nil
}

// ExportGroupFile writes an attachment to a path.
func (e *Engine) ExportGroupFile(id, event string, index int, path string) error {
	g, err := e.OpenGroupFile(id, event, index)
	if err != nil {
		return err
	}
	defer g.Close()
	tmp, err := os.CreateTemp(filepath.Dir(path), ".2pchat-*")
	if err != nil {
		return ErrFile
	}
	err = g.copyTo(tmp)
	if closeErr := tmp.Close(); err == nil && closeErr != nil {
		err = ErrFile
	}
	if err == nil && os.Rename(tmp.Name(), path) != nil {
		err = ErrFile
	}
	if err != nil {
		_ = os.Remove(tmp.Name())
	}
	return err
}

// maxGroupRead is the largest attachment that is read at once, a picture.
const maxGroupRead = 32 << 20

// ReadGroupFile returns the content of an attachment.
func (e *Engine) ReadGroupFile(id, event string, index int) ([]byte, error) {
	g, err := e.OpenGroupFile(id, event, index)
	if err != nil {
		return nil, err
	}
	defer g.Close()
	if g.m.Size > maxGroupRead {
		return nil, ErrFile
	}
	var out sliceWriter
	if err := g.copyTo(&out); err != nil {
		return nil, err
	}
	return out, nil
}

type sliceWriter []byte

func (w *sliceWriter) Write(p []byte) (int, error) {
	*w = append(*w, p...)
	return len(p), nil
}
