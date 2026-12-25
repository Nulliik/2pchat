package engine

import (
	"bytes"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"twopchat/core/pkg/group"
)

func (n *node) posts(t *testing.T, id string) []GroupPost {
	t.Helper()
	list, _, err := n.GroupMessages(id, "", 100)
	if err != nil {
		t.Fatal(err)
	}
	return list
}

func (n *node) post(t *testing.T, id, event string) GroupPost {
	t.Helper()
	for _, m := range n.posts(t, id) {
		if m.ID == event {
			return m
		}
	}
	t.Fatal("no such message")
	return GroupPost{}
}

func TestGroupViews(t *testing.T) {
	all := nodes(t, 3)
	friends(t, all, everyPair(3)...)
	id := makeGroup(t, all)
	first := all[0].do(t, id, GroupCommand{Do: "text", Text: "  one  "})
	converged(t, id, all...)
	reply := all[1].do(t, id, GroupCommand{Do: "text", Text: "two @n0", Event: first})
	poll := all[1].do(t, id, GroupCommand{Do: "poll", Text: "which?", Options: []string{"a", " b "}})
	converged(t, id, all...)
	// Unread counts what came after the last read or own message.
	if g := all[0].Groups(); len(g) != 1 || g[0].Unread != 2 || !g[0].Mention || g[0].Members != 3 || g[0].State != GroupActive || g[0].Last.ID != poll || g[0].Title != "A group" {
		t.Fatalf("%+v", g)
	}
	all[0].do(t, id, GroupCommand{Do: "read", Event: reply, On: true})
	if g := all[0].Groups(); g[0].Unread != 1 {
		t.Fatalf("%+v", g)
	}
	all[0].do(t, id, GroupCommand{Do: "read", Event: first}) // back is no step
	if g := all[0].Groups(); g[0].Unread != 1 {
		t.Fatalf("%+v", g)
	}
	all[0].do(t, id, GroupCommand{Do: "read", Event: poll})
	if g := all[0].Groups(); g[0].Unread != 0 || g[0].Mention {
		t.Fatalf("%+v", g)
	}
	all[2].do(t, id, GroupCommand{Do: "react", Event: first, Text: "+", On: true})
	all[1].do(t, id, GroupCommand{Do: "react", Event: first, Text: "+", On: true})
	all[1].do(t, id, GroupCommand{Do: "react", Event: first, Text: "-", On: true})
	all[2].do(t, id, GroupCommand{Do: "vote", Event: poll, Option: 1})
	if _, err := all[2].GroupDo(id, GroupCommand{Do: "vote", Event: poll, Option: 0}); !errors.Is(err, group.ErrDenied) {
		t.Fatalf("a vote was changed: %v", err)
	}
	all[0].do(t, id, GroupCommand{Do: "vote", Event: poll, Option: 1})
	all[0].do(t, id, GroupCommand{Do: "edit", Event: first, Text: "first"})
	all[0].do(t, id, GroupCommand{Do: "pin", Event: reply, On: true})
	all[1].do(t, id, GroupCommand{Do: "react", Event: first, Text: "-"})
	for _, n := range all {
		eventually(t, "all is seen", func() bool {
			m, r, p := n.post(t, id, first), n.post(t, id, reply), n.post(t, id, poll)
			return m.Edited && m.Text == "first" && len(m.Reactions) == 1 && len(m.Reactions[0].By) == 2 && r.Pinned && r.ReplyTo == first &&
				r.ReplyText == "first" && r.ReplyName == "N0" && len(p.Options) == 2 && p.Options[0].Text == "a" && p.Options[1].Text == "b" &&
				len(p.Options[0].By) == 0 && len(p.Options[1].By) == 2 && slices.Contains(p.Options[1].By, all[0].Fingerprint) &&
				slices.Contains(p.Options[1].By, all[2].Fingerprint) && p.Text == "which?"
		})
	}
	if m := all[0].post(t, id, first); !m.Mine || !m.CanEdit || !m.CanDelete || m.Reactions[0].Mine {
		t.Fatalf("%+v", m)
	}
	if m := all[1].post(t, id, first); m.Mine || m.CanEdit || m.CanDelete || !m.Reactions[0].Mine {
		t.Fatalf("%+v", m)
	}
	all[2].do(t, id, GroupCommand{Do: "read", Event: poll, On: true})
	eventually(t, "read", func() bool {
		m := all[0].post(t, id, first)
		return m.State == GroupRead && slices.Contains(m.ReadBy, all[2].Fingerprint) && m.Pending == 0
	})
	// The owner deletes what another wrote; the quote goes too.
	all[0].do(t, id, GroupCommand{Do: "delete", Event: first})
	for _, n := range all {
		eventually(t, "deleted", func() bool {
			m, r := n.post(t, id, first), n.post(t, id, reply)
			return m.Deleted && m.Text == "" && m.Reactions == nil && r.ReplyKind == "deleted" && r.ReplyText == ""
		})
	}
	found, err := all[2].GroupSearch(id, "TWO")
	if err != nil || len(found) != 1 || found[0].ID != reply {
		t.Fatal(found, err)
	}
	if found, _ := all[2].GroupSearch(id, "first"); len(found) != 0 {
		t.Fatal("a deleted message is found")
	}
	d, err := all[1].GroupInfo(id)
	if err != nil || len(d.People) != 3 || d.People[0].Role != string(group.Owner) || d.CanInfo || d.CanPin || !d.CanPost || !d.CanInvite || d.Pinned != reply {
		t.Fatalf("%+v %v", d, err)
	}
	for _, p := range d.People {
		if p.CanRemove || p.CanBan || p.CanRole || p.CanRestrict {
			t.Fatalf("%+v", p)
		}
	}
	if d, _ := all[0].GroupInfo(id); !d.People[1].CanRemove || d.People[0].CanRemove || !d.People[2].CanRole {
		t.Fatalf("%+v", d.People)
	}
	changes, err := all[2].GroupLog(id)
	if err != nil || len(changes) == 0 || changes[0].Kind != string(group.MemberAdded) || changes[0].By != "N0" {
		t.Fatal(changes, err)
	}
	// Pages.
	for i := range 250 {
		all[0].do(t, id, GroupCommand{Do: "text", Text: fmt.Sprint("page ", i)})
	}
	seen, before := 0, ""
	for {
		list, more, err := all[0].GroupMessages(id, before, 60)
		if err != nil {
			t.Fatal(err)
		}
		seen += len(list)
		for i := range list {
			if i > 0 && list[i].Time < list[i-1].Time {
				t.Fatal("order")
			}
		}
		if !more {
			break
		}
		before = list[0].ID
	}
	if seen != 253 {
		t.Fatal(seen)
	}
	list, more, err := all[0].GroupMessagesAround(id, reply, 20)
	if err != nil || more || !slices.ContainsFunc(list, func(m GroupPost) bool { return m.ID == reply }) || len(list) < 3 {
		t.Fatal(len(list), more, err)
	}
	if _, _, err := all[0].GroupMessages(id, "nothing", 5); err == nil {
		t.Fatal("a message that is not there")
	}
	if _, _, err := all[0].GroupMessages("nothing", "", 5); err == nil {
		t.Fatal("a group that is not there")
	}
}

// Nothing that the application gets holds a secret of the group or a frame.
func TestGroupViewsHoldNoSecrets(t *testing.T) {
	all := nodes(t, 2)
	friends(t, all, everyPair(2)...)
	id := makeGroup(t, all)
	data := []byte("a file")
	media := all[0].do(t, id, GroupCommand{Do: "media", Files: []GroupFile{{Data: data, Name: "a.txt"}}})
	all[0].do(t, id, GroupCommand{Do: "text", Text: "text"})
	converged(t, id, all...)
	var out []any
	for _, n := range all {
		d, _ := n.GroupInfo(id)
		l, _ := n.GroupLog(id)
		f, _ := n.GroupSearch(id, "t")
		out = append(out, n.Groups(), n.GroupInvites(), d, l, f, n.posts(t, id))
		n.bus.mu.Lock()
		out = append(out, slices.Clone(n.bus.events))
		n.bus.mu.Unlock()
	}
	raw, err := json.Marshal(out)
	if err != nil {
		t.Fatal(err)
	}
	var needles []string
	all[0].look(id, func(s *group.State) {
		for _, k := range s.Keys {
			needles = append(needles, base64.StdEncoding.EncodeToString(k.Secret))
		}
		for _, m := range s.Manifests(media) {
			needles = append(needles, base64.StdEncoding.EncodeToString(m.Key))
		}
		for _, e := range s.Entries {
			needles = append(needles, e.Event.Signature, e.Event.Ciphertext)
		}
	})
	for _, n := range append(needles, "content_key", "epoch_secret", base64.StdEncoding.EncodeToString(testRoot)) {
		if n != "" && strings.Contains(string(raw), n) {
			t.Errorf("%.20s is in it", n)
		}
	}
}

func TestGroupAttachments(t *testing.T) {
	all := nodes(t, 3)
	friends(t, all, everyPair(3)...)
	id := makeGroup(t, all)
	big := make([]byte, 5*group.BlockSize+12345)
	_, _ = rand.Read(big)
	path := filepath.Join(t.TempDir(), "in.bin")
	if err := os.WriteFile(path, big, 0o600); err != nil {
		t.Fatal(err)
	}
	event := all[0].do(t, id, GroupCommand{Do: "media", Text: "look", Files: []GroupFile{{Path: path, Name: "../dir/big.bin", Mime: "x/y"}, {Data: []byte("small"), Name: "b.txt"}, {Data: nil, Name: "empty"}}})
	converged(t, id, all...)
	m := all[1].post(t, id, event)
	if m.Text != "look" || len(m.Files) != 3 || m.Files[0].Name != "big.bin" || m.Files[0].Have != 0 || m.Files[0].Size != int64(len(big)) {
		t.Fatalf("%+v", m)
	}
	if _, err := all[1].ReadGroupFile(id, event, 0); err == nil {
		t.Fatal("read what is not here")
	}
	// Nothing is fetched without being asked for.
	all[1].do(t, id, GroupCommand{Do: "download", Event: event, On: true})
	eventually(t, "the file", func() bool { return all[1].post(t, id, event).Files[0].Have == int64(len(big)) })
	if all[2].post(t, id, event).Files[0].Have != 0 {
		t.Fatal("fetched without being asked for")
	}
	got, err := all[1].ReadGroupFile(id, event, 0)
	if err != nil || !bytes.Equal(got, big) {
		t.Fatal(err)
	}
	if got, err := all[1].ReadGroupFile(id, event, 1); err != nil || string(got) != "small" {
		t.Fatal(err)
	}
	if got, err := all[1].ReadGroupFile(id, event, 2); err != nil || len(got) != 0 {
		t.Fatal(err)
	}
	out := filepath.Join(t.TempDir(), "out.bin")
	if err := all[1].ExportGroupFile(id, event, 0, out); err != nil {
		t.Fatal(err)
	}
	if got, _ := os.ReadFile(out); !bytes.Equal(got, big) {
		t.Fatal("the exported file differs")
	}
	media, err := all[1].OpenGroupFile(id, event, 0)
	if err != nil {
		t.Fatal(err)
	}
	piece := make([]byte, 1000)
	if n, err := media.ReadAt(piece, group.BlockSize-500); n != 1000 || err != nil || !bytes.Equal(piece, big[group.BlockSize-500:][:1000]) {
		t.Fatal(n, err)
	}
	media.Close()
	// Without the author the others have it.
	all[0].Close()
	// Asked while its session lingers, the author would hold the request for
	// blockTimeout, longer than eventually waits.
	eventually(t, "the author is gone", func() bool { return !all[2].online(all[0].Fingerprint) })
	all[2].do(t, id, GroupCommand{Do: "download", Event: event, On: true})
	eventually(t, "from another", func() bool { return all[2].post(t, id, event).Files[0].Have == int64(len(big)) })
	// No clear text is on the disk, and a damaged block is not read.
	_ = filepath.Walk(all[2].dir, func(p string, info os.FileInfo, err error) error {
		if err != nil || info.IsDir() {
			return err
		}
		b, _ := os.ReadFile(p)
		if bytes.Contains(b, big[100:140]) {
			t.Errorf("clear text in %s", p)
		}
		return nil
	})
	r := all[2].hub().get(id)
	r.mu.Lock()
	cid := r.st.S.Manifests(event)[0].Blocks[2].CID
	file := r.files.path(cid)
	r.mu.Unlock()
	b, _ := os.ReadFile(file)
	b[1000] ^= 1
	_ = os.WriteFile(file, b, 0o600)
	if _, err := all[2].ReadGroupFile(id, event, 0); err == nil {
		t.Fatal("a damaged block was read")
	}
	all[2].do(t, id, GroupCommand{Do: "download", Event: event, On: true})
	eventually(t, "fetched again", func() bool {
		got, err := all[2].ReadGroupFile(id, event, 0)
		return err == nil && bytes.Equal(got, big)
	})
	all[2].do(t, id, GroupCommand{Do: "forget"})
	if _, err := os.Stat(r.files.dir); err == nil {
		t.Fatal("the blocks are still here")
	}
}

func TestGroupVoiceComesByItself(t *testing.T) {
	all := nodes(t, 2)
	friends(t, all, everyPair(2)...)
	id := makeGroup(t, all)
	voice := bytes.Repeat([]byte("v"), 100_000)
	event := all[0].do(t, id, GroupCommand{Do: "media", Files: []GroupFile{{Data: voice, Name: "voice.m4a", Mime: "audio/mp4"}}})
	loud := all[0].do(t, id, GroupCommand{Do: "media", Files: []GroupFile{{Data: make([]byte, autoVoice+1), Name: "song.m4a", Mime: "audio/mp4"}}})
	picture := all[0].do(t, id, GroupCommand{Do: "media", Files: []GroupFile{{Data: voice, Name: "a.png", Mime: "image/png"}}})
	eventually(t, "the voice message", func() bool {
		got, err := all[1].ReadGroupFile(id, event, 0)
		return err == nil && bytes.Equal(got, voice)
	})
	converged(t, id, all...)
	if all[1].post(t, id, loud).Fetching || all[1].post(t, id, picture).Fetching {
		t.Fatal("fetched without being asked for")
	}
}

func TestGroupFilesUnderTheLimitComeByThemselves(t *testing.T) {
	all := nodes(t, 2)
	friends(t, all, everyPair(2)...)
	id := makeGroup(t, all)
	if err := all[1].SetGroupAutoReceive(1 << 20); err != nil {
		t.Fatal(err)
	}
	small := bytes.Repeat([]byte("p"), 100_000)
	album := all[0].do(t, id, GroupCommand{Do: "media", Files: []GroupFile{
		{Data: small, Name: "a.png", Mime: "image/png"},
		{Data: small, Name: "b.mp4", Mime: "video/mp4"},
	}})
	big := all[0].do(t, id, GroupCommand{Do: "media", Files: []GroupFile{
		{Data: small, Name: "c.png", Mime: "image/png"},
		{Data: make([]byte, 1<<20), Name: "d.mp4", Mime: "video/mp4"},
	}})
	eventually(t, "the album", func() bool {
		got, err := all[1].ReadGroupFile(id, album, 1)
		return err == nil && bytes.Equal(got, small)
	})
	converged(t, id, all...)
	if _, err := all[1].ReadGroupFile(id, big, 0); err == nil || all[1].post(t, id, big).Fetching {
		t.Fatal("a file over the limit was fetched without being asked for")
	}
	if all[1].SetGroupAutoReceive(-1) == nil || all[1].SetGroupAutoReceive(maxGroupAuto+1) == nil {
		t.Fatal("a limit out of range was taken")
	}
}

func TestAutomaticGroupFiles(t *testing.T) {
	m := func(name, mime string, size int64) group.Manifest {
		return group.Manifest{Name: name, Mime: mime, Size: size}
	}
	for _, c := range []struct {
		list  []group.Manifest
		limit int64
		want  bool
	}{
		{nil, 1 << 20, false},
		{[]group.Manifest{m("a.png", "image/png", 10)}, 0, false},
		{[]group.Manifest{m("a.png", "image/png", 10)}, 1 << 20, true},
		{[]group.Manifest{m("a.png", "image/png", 1<<20)}, 1 << 20, false},
		{[]group.Manifest{m("a.png", "image/png", 0)}, 1 << 20, false},
		{[]group.Manifest{m("v.m4a", "audio/mp4", 2<<20)}, 1 << 20, true},
		{[]group.Manifest{m("v.m4a", "audio/mp4", 10), m("a.png", "image/png", 10)}, 0, false},
	} {
		if got := automatic(c.list, c.limit); got != c.want {
			t.Errorf("automatic(%v, %d) = %v", c.list, c.limit, got)
		}
	}
}

func TestGroupBlocksAreServedToMembersOnly(t *testing.T) {
	all := nodes(t, 3)
	friends(t, all, everyPair(3)...)
	id := makeGroup(t, all)
	event := all[0].do(t, id, GroupCommand{Do: "media", Files: []GroupFile{{Data: []byte("data"), Name: "a"}}})
	converged(t, id, all...)
	r := all[0].hub().get(id)
	r.mu.Lock()
	defer r.mu.Unlock()
	cid := r.st.S.Manifests(event)[0].Blocks[0].CID
	one, d1 := all[1].Fingerprint, group.DeviceID(all[1].Fingerprint)
	ask := func(q group.AttachmentRequest) int {
		r.sending[one] = true // nothing is sent meanwhile
		r.replies = map[string][]groupReply{}
		r.files.answer(one, q, r.files.cleanAt)
		return len(r.replies[one])
	}
	good := group.AttachmentRequest{ID: "q", GroupID: id, EventID: event, Device: d1, CIDs: []string{cid}}
	if ask(good) != 1 {
		t.Fatal("not answered")
	}
	for name, change := range map[string]func(*group.AttachmentRequest){
		"for another":   func(q *group.AttachmentRequest) { q.Device = group.DeviceID(all[2].Fingerprint) },
		"other event":   func(q *group.AttachmentRequest) { q.EventID = strings.Repeat("ab", 32) },
		"foreign block": func(q *group.AttachmentRequest) { q.CIDs = []string{strings.Repeat("ab", 32)} },
	} {
		q := good
		change(&q)
		if ask(q) != 0 {
			t.Error(name)
		}
	}
	r.files.served = map[string]*serving{d1: {since: r.files.cleanAt, bytes: serveBytes}}
	if ask(good) != 0 {
		t.Error("no limit")
	}
	r.files.served = map[string]*serving{}
	r.st.S.People[d1].Status = group.Left
	if ask(good) != 0 {
		t.Error("a former member is served")
	}
	r.st.S.People[d1].Status = group.Active
	if r.files.receive(one, group.AttachmentBlock{ID: "never asked", GroupID: id, Device: d1, CID: cid, Data: []byte("data")}) {
		t.Error("took a block that was not asked for")
	}
}

func TestMentionIsAWord(t *testing.T) {
	for text, want := range map[string]bool{
		"@Anna": true, "hi @anna, look": true, "(@ANNA)": true, "@annabel @anna": true, "@Анна": false,
		"@annabel": false, "x@anna": false, "anna": false, "@anna_2": false, "": false, "@": false,
	} {
		if namedIn(text, "Anna") != want {
			t.Error(text)
		}
	}
	if !namedIn("да, @анна б.", "Анна Б") || namedIn("@анна бо", "Анна Б") {
		t.Error("with a space")
	}
}

func TestForwardBetweenGroupsAndContacts(t *testing.T) {
	all := nodes(t, 3)
	friends(t, all, everyPair(3)...)
	id := makeGroup(t, all)
	other, err := all[1].GroupCreate("Other", "n1", group.Info{}, false, nil)
	if err != nil {
		t.Fatal(err)
	}
	data := make([]byte, 2*group.BlockSize+77)
	_, _ = rand.Read(data)
	event := all[0].do(t, id, GroupCommand{Do: "media", Text: "look", Files: []GroupFile{{Data: data, Name: "a.bin", Mime: "x/y"}, {Data: nil, Name: "empty"}}})
	converged(t, id, all...)
	from := GroupFile{Group: id, Event: event}
	if _, err := all[1].GroupDo(other, GroupCommand{Do: "media", Files: []GroupFile{from}}); err == nil {
		t.Fatal("forwarded what is not here")
	}
	const message = "0123456789abcdef0123456789abcdef"
	if _, err := all[1].ForwardGroupFile(id, event, 0, FileLabel{}, message); err == nil {
		t.Fatal("forwarded what is not here")
	}
	all[1].do(t, id, GroupCommand{Do: "download", Event: event, On: true})
	eventually(t, "the file", func() bool { return all[1].post(t, id, event).Files[0].Have == int64(len(data)) })
	// From a group to a group, under another key.
	copied := all[1].do(t, other, GroupCommand{Do: "media", Files: []GroupFile{from}})
	if got, err := all[1].ReadGroupFile(other, copied, 0); err != nil || !bytes.Equal(got, data) {
		t.Fatal(err)
	}
	if f := all[1].post(t, other, copied).Files[0]; f.Name != "a.bin" || f.Mime != "x/y" {
		t.Fatalf("%+v", f)
	}
	a, b := all[1].hub().get(id).st.S.Manifests(event)[0], all[1].hub().get(other).st.S.Manifests(copied)[0]
	if bytes.Equal(a.Key, b.Key) || a.Blocks[0].CID == b.Blocks[0].CID {
		t.Fatal("the key is used again")
	}
	// From a group to a contact, and from there to a group.
	raw, err := all[1].ForwardGroupFile(id, event, 0, FileLabel{Caption: "look"}, message)
	if err != nil {
		t.Fatal(err)
	}
	stored := StoredFile{all[2].Fingerprint, true, raw}
	if got, err := all[1].ReadFile(stored); err != nil || !bytes.Equal(got, data) {
		t.Fatal(err)
	}
	if strings.Contains(raw, id) || strings.Contains(raw, all[0].Fingerprint) {
		t.Fatal("says where it came from")
	}
	back := all[1].do(t, other, GroupCommand{Do: "media", Files: []GroupFile{{Meta: raw, Peer: all[2].Fingerprint, Outgoing: true}}})
	if got, err := all[1].ReadGroupFile(other, back, 0); err != nil || !bytes.Equal(got, data) {
		t.Fatal(err)
	}
	// Nothing, what is not there, and what is damaged.
	for _, f := range []GroupFile{{Group: id, Event: event, Index: 2}, {Group: id, Event: event, Index: -1}, {Group: id, Event: "x"}, {Group: "x", Event: event}} {
		if _, err := all[1].GroupDo(other, GroupCommand{Do: "media", Files: []GroupFile{f}}); err == nil {
			t.Fatalf("%+v", f)
		}
	}
	if _, err := all[1].ForwardGroupFile(id, event, 1, FileLabel{}, message); err == nil {
		t.Fatal("an empty file")
	}
	last := all[1].hub().get(id).files.path(a.Blocks[2].CID)
	if err := os.WriteFile(last, make([]byte, a.Blocks[2].Size+16), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := all[1].GroupDo(other, GroupCommand{Do: "media", Files: []GroupFile{from}}); err == nil {
		t.Fatal("a damaged file")
	}
	if _, err := all[1].ForwardGroupFile(id, event, 0, FileLabel{}, message[1:]+"f"); err == nil {
		t.Fatal("a damaged file")
	}
}

// The blocks may be genuine and the whole not: the sender lies about its hash.
func TestForwardChecksTheWhole(t *testing.T) {
	all := nodes(t, 2)
	friends(t, all, everyPair(2)...)
	id := makeGroup(t, all)
	r := all[0].hub().get(id)
	m, err := r.seal(GroupFile{Data: []byte("some text"), Name: "a.txt"})
	if err != nil {
		t.Fatal(err)
	}
	m.Hash = strings.Repeat("0", 64)
	event, err := r.act(func(s *group.State, now time.Time) (string, error) {
		return r.made(now)(s.Attach(r.g.signer, []group.Manifest{m}, "", now.UnixMilli()))
	})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := all[0].GroupDo(id, GroupCommand{Do: "media", Files: []GroupFile{{Group: id, Event: event}}}); err == nil {
		t.Fatal("to a group")
	}
	if _, err := all[0].ForwardGroupFile(id, event, 0, FileLabel{}, "0123456789abcdef0123456789abcdef"); err == nil {
		t.Fatal("to a contact")
	}
}

// The group sees the name one chose, not what the owner calls them.
func TestOwnNameInGroup(t *testing.T) {
	all := nodes(t, 3)
	friends(t, all, everyPair(3)...)
	id, err := all[0].GroupCreate("A group", "N0", group.Info{}, false, []GroupPerson{{all[1].Fingerprint, "private"}, {all[2].Fingerprint, "N2"}})
	if err != nil {
		t.Fatal(err)
	}
	all[1].accepts(t, "Anna")
	all[2].accepts(t, "N2")
	converged(t, id, all...)
	for _, n := range all {
		info, err := n.GroupInfo(id)
		if err != nil || !slices.ContainsFunc(info.People, func(m GroupMember) bool { return m.Name == "Anna" && m.Fingerprint == all[1].Fingerprint }) {
			t.Fatalf("%+v", info.People)
		}
	}
	all[2].do(t, id, GroupCommand{Do: "text", Text: "hi @anna"})
	converged(t, id, all...)
	if !all[1].Groups()[0].Mention || all[0].Groups()[0].Mention {
		t.Fatal("the wrong one is named")
	}
}
