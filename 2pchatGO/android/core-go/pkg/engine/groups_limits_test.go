package engine

import (
	"bytes"
	"image/jpeg"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"twopchat/core/pkg/group"
)

// Pictures and videos leave for a group as they do for a contact.
func TestGroupFilesAreCleaned(t *testing.T) {
	all := nodes(t, 2)
	friends(t, all, everyPair(2)...)
	id := makeGroup(t, all)
	var out bytes.Buffer
	if err := jpeg.Encode(&out, testImage(), nil); err != nil {
		t.Fatal(err)
	}
	raw := out.Bytes()
	photo := append(append(append([]byte{}, raw[:2]...), segment(0xe1, exifWithGPS(1))...), raw[2:]...)
	path := filepath.Join(t.TempDir(), "photo.jpg")
	if err := os.WriteFile(path, photo, 0o600); err != nil {
		t.Fatal(err)
	}
	movie := append([]byte{0, 0, 0, 16}, "ftypisom\x00\x00\x00\x00"...)
	udta := append([]byte{0, 0, 0, 24}, "udta\x00\x00\x00\x10\xa9xyz+12.3+45"...)
	movie = append(append(movie, 0, 0, 0, 32), append([]byte("moov"), udta...)...)
	for name, file := range map[string]GroupFile{
		"path":  {Path: path, Name: "photo.jpg"},
		"data":  {Data: photo, Name: "note.txt"}, // the content decides
		"movie": {Data: movie, Name: "clip.mp4"},
	} {
		event := all[0].do(t, id, GroupCommand{Do: "media", Files: []GroupFile{file}})
		sent, err := all[0].ReadGroupFile(id, event, 0)
		if err != nil {
			t.Fatal(name, err)
		}
		if bytes.Contains(sent, []byte("Exif")) || bytes.Contains(sent, []byte("+12.3")) {
			t.Error(name, "is sent with where it was made")
		}
	}
	if _, err := all[0].GroupDo(id, GroupCommand{Do: "media", Files: []GroupFile{{Data: photo[:40], Name: "x.jpg"}}}); err == nil {
		t.Error("a damaged picture is sent as it is")
	}
	plain := []byte(strings.Repeat("text ", 1000))
	event := all[0].do(t, id, GroupCommand{Do: "media", Files: []GroupFile{{Data: plain, Name: "a.txt"}}})
	if sent, err := all[0].ReadGroupFile(id, event, 0); err != nil || !bytes.Equal(sent, plain) {
		t.Error("another file is changed", err)
	}
}

// One author cannot fill the disk of others, least of all one who left.
func TestAuthorsCannotFlood(t *testing.T) {
	all := nodes(t, 3)
	friends(t, all, everyPair(3)...)
	id := makeGroup(t, all)
	confirmed(t, id, all...)
	r, author := all[0].hub().get(id), all[1]
	r.mu.Lock()
	defer r.mu.Unlock()
	device := group.DeviceID(author.Fingerprint)
	now := time.Now()
	s := r.st.S
	n := int64(0)
	last := ""
	for _, e := range s.Entries {
		if e.Event.Device == device && e.Event.Sequence > n {
			n, last = e.Event.Sequence, e.Event.ID
		}
	}
	next := func(text string) group.Event {
		e, err := group.Event{GroupID: id, Epoch: s.Epoch, Kind: group.Message, Fingerprint: author.Fingerprint, Sequence: n + 1, Previous: last, Head: s.Head,
			Clock: group.Clock{Physical: now.UnixMilli()}}.Seal(group.Signer{Key: author.identity.Signing}, s.Keys[s.Epoch].Secret, []byte(`{"text":"`+text+`"}`))
		if err != nil {
			t.Fatal(err)
		}
		n, last = n+1, e.ID
		return e
	}
	if out, _, err := r.take(next("x"), device, now); err != nil || !out.New {
		t.Fatal(out, err)
	}
	r.flows[device].events = flowEvents
	e := next("y")
	if out, _, err := r.take(e, device, now); err == nil || out.Stored {
		t.Fatal("too many are taken")
	}
	r.flows[device].events, r.flows[device].bytes = 1, flowBytes
	if _, _, err := r.take(e, device, now); err == nil {
		t.Fatal("too much is taken")
	}
	if r.flooded(group.DeviceID(all[2].Fingerprint), now) || r.flooded(s.Local, now) {
		t.Fatal("others pay for it")
	}
	if out, _, err := r.take(e, device, now.Add(flowTime+time.Second)); err != nil || !out.New && !out.Held {
		t.Fatal("never again", err)
	}
	// Who is not a member any more may add less.
	r.flows[device] = &flow{since: now, events: formerEvents}
	if r.flooded(device, now) {
		t.Fatal("a member")
	}
	s.People[device].Status = group.Left
	if !r.flooded(device, now) {
		t.Fatal("a former member")
	}
	s.People[device].Status = group.Active
	// A forged event does not count against the one it names.
	bad := e
	bad.ID, bad.Sequence = strings.Repeat("cd", 32), bad.Sequence+1
	r.flows = map[string]*flow{}
	_, _, _ = r.take(bad, group.DeviceID(all[2].Fingerprint), now)
	if len(r.flows) != 0 {
		t.Fatal("counted")
	}
}

// A member who answers without end keeps nobody from being asked.
func TestSyncIsShared(t *testing.T) {
	all := nodes(t, 3)
	friends(t, all, everyPair(3)...)
	id := makeGroup(t, all)
	confirmed(t, id, all...)
	r := all[0].hub().get(id)
	r.mu.Lock()
	defer r.mu.Unlock()
	one, two := all[1].Fingerprint, all[2].Fingerprint
	now := time.Now()
	start := func() *groupSync {
		r.syncing = nil
		r.sync(now)
		return r.syncing
	}
	r.wantSync(one)
	r.wantSync(two)
	r.syncs[one].session, r.syncs[two].session = r.link(one).s, r.link(two).s
	first := start()
	if first == nil {
		t.Fatal("nobody is asked")
	}
	r.wantSync(first.fingerprint)
	if second := start(); second == nil || second.fingerprint == first.fingerprint {
		t.Fatal("the same one again")
	}
	// Batches of what cannot be taken: the author is left out, and then it ends.
	r.wantSync(one)
	r.syncs[two].wanted = false
	y := start()
	if y == nil || y.fingerprint != one {
		t.Fatal("not asked")
	}
	rounds := 0
	for n := int64(1000); r.syncing == y && rounds < 100; n++ {
		rounds++
		var events []group.Event
		for d := range r.st.S.People {
			if !y.skip[d] {
				events = append(events, group.Event{GroupID: id, ID: strings.Repeat("ab", 32), Device: d, Sequence: n, Epoch: 1, Kind: group.Message})
				break
			}
		}
		r.receiveBatch(one, group.SyncBatch{ID: y.id, GroupID: id, Events: events, More: true}, now)
	}
	if rounds > 3*syncIdle+1 {
		t.Fatal(rounds, "rounds")
	}
	// Long turns are cut.
	r.wantSync(one)
	y = start()
	if y == nil {
		t.Fatal("not asked again")
	}
	r.askSync(y, now.Add(syncTurn+time.Second))
	if r.syncing != nil || !y.wanted {
		t.Fatal("no end")
	}
}
