package group

import (
	"bytes"
	"encoding/base64"
	"encoding/binary"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"testing"
	"time"
)

var storeKey = bytes.Repeat([]byte{7}, 32)

// stored puts the state of a peer in a store, one record for each change.
func stored(t testing.TB, p *peer, dir string) *Store {
	t.Helper()
	st, err := CreateStore(dir, storeKey, Tx{Changes: p.log[:1]})
	if err != nil {
		t.Fatal(err)
	}
	for _, c := range p.log[1:] {
		if err := st.Commit(Tx{Changes: []Change{c}}); err != nil {
			t.Fatal(err)
		}
	}
	return st
}

func openStore(t testing.TB, dir string) *Store {
	t.Helper()
	st, err := OpenStore(dir, storeKey)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(st.Close)
	return st
}

func journal(t testing.TB, dir string) []byte {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(dir, journalFile))
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func busyGroup(t testing.TB) []*peer {
	all := newGroup(t, 3)
	for i := range 4 {
		e := all[i%3].say(fmt.Sprintf("a secret text %d", i))
		for _, q := range all {
			if q != all[i%3] {
				_, _ = q.take(e, all[i%3])
			}
		}
	}
	del := all[0].do(all[0].s.Erase(all[0].Signer, all[0].s.Order[0], all[0].now+10))
	_, _ = all[1].take(del, all[0])
	return all
}

func TestStoreKeepsEverything(t *testing.T) {
	p := busyGroup(t)[0]
	dir := filepath.Join(t.TempDir(), "g")
	st := stored(t, p, dir)
	task := Task{To: "d", Type: TaskEvent, ID: "e", Created: 5}
	other := Task{To: "d2", Type: TaskEvent, ID: "e", Created: 5}
	if err := st.Commit(Tx{Add: []Task{task, other}, Intent: &Intent{ID: "i", Kind: Message, Content: Fields{"text": "later"}}, Local: &Local{Muted: true, Read: "r"}}); err != nil {
		t.Fatal(err)
	}
	if err := st.Commit(Tx{Intent: &Intent{ID: "j", Kind: Message}}); err != nil {
		t.Fatal(err)
	}
	if err := st.Commit(Tx{Done: []string{other.Key()}, Said: "j"}); err != nil {
		t.Fatal(err)
	}
	st.Close()
	if err := st.Commit(Tx{Local: &Local{}}); err == nil {
		t.Fatal("written after the end")
	}
	again := openStore(t, dir)
	sameState(t, p.s, again.S)
	if len(again.Tasks) != 1 || again.Tasks[task.Key()].Created != 5 || len(again.Intents) != 1 || again.Intents[0].Content["text"] != "later" ||
		!again.Local.Muted || again.Local.Read != "r" || again.Damaged {
		t.Fatalf("%+v %+v %+v", again.Tasks, again.Intents, again.Local)
	}
	again.Close()
	before := journal(t, dir)
	if _, err := CreateStore(dir, storeKey, Tx{Changes: p.log[:1]}); err == nil || !bytes.Equal(before, journal(t, dir)) {
		t.Fatal("a store was made over another")
	}
	if _, err := OpenStore(dir, bytes.Repeat([]byte{8}, 32)); err == nil {
		t.Fatal("opened with another key")
	}
}

func TestStoreTornAnywhere(t *testing.T) {
	p := busyGroup(t)[0]
	base := t.TempDir()
	dir := filepath.Join(base, "g")
	// The last record holds an event of this device.
	p.say("the last")
	st, err := CreateStore(dir, storeKey, Tx{Changes: p.log[:1]})
	if err != nil {
		t.Fatal(err)
	}
	for _, c := range p.log[1 : len(p.log)-1] {
		if err := st.Commit(Tx{Changes: []Change{c}}); err != nil {
			t.Fatal(err)
		}
	}
	before := st.size
	if err := st.Commit(Tx{Changes: p.log[len(p.log)-1:], Add: []Task{{To: "x", Type: TaskEvent, ID: "y"}}}); err != nil {
		t.Fatal(err)
	}
	want, next, own := len(st.S.Entries), st.next, st.S.NextOwn
	st.Close()
	whole := journal(t, dir)
	counter, err := os.ReadFile(filepath.Join(dir, counterFile))
	if err != nil {
		t.Fatal(err)
	}
	d := filepath.Join(base, "torn")
	_ = os.MkdirAll(d, 0o700)
	for size := before; size <= int64(len(whole)); size++ {
		for _, zeros := range []bool{false, true} {
			b := bytes.Clone(whole[:size])
			if zeros {
				b = append(b, make([]byte, int64(len(whole))-size)...)
			}
			_ = os.WriteFile(filepath.Join(d, journalFile), b, 0o600)
			_ = os.WriteFile(filepath.Join(d, counterFile), counter, 0o600)
			st, err := OpenStore(d, storeKey)
			if err != nil || st.Damaged {
				t.Fatalf("at %d: %v", size, err)
			}
			full := bytes.Equal(b, whole)
			if full != (st.next == next) || full != (len(st.Tasks) == 1) || full != (len(st.S.Entries) == want) {
				t.Fatalf("at %d: half a transaction", size)
			}
			// It can be written on, and the place that others may know is not used again.
			if st.S.NextOwn < own {
				t.Fatalf("at %d: place %d again", size, st.S.NextOwn)
			}
			if err := st.Commit(Tx{Local: &Local{Muted: true}}); err != nil {
				t.Fatal(err)
			}
			st.Close()
			st, err = OpenStore(d, storeKey)
			if err != nil || st.Damaged || !st.Local.Muted {
				t.Fatal(size, err)
			}
			st.Close()
		}
	}
}

func TestStoreDamage(t *testing.T) {
	p := busyGroup(t)[0]
	base := t.TempDir()
	dir := filepath.Join(base, "g")
	st := stored(t, p, dir)
	last := st.size
	st.Close()
	whole := journal(t, dir)
	var starts []int
	for at := headerSize; at < len(whole); {
		starts = append(starts, at)
		at += recordHead + int(binary.BigEndian.Uint32(whole[at:]))
	}
	if int64(len(whole)) != last {
		t.Fatal("size")
	}
	try := func(name string, b []byte) (*Store, error) {
		d := filepath.Join(base, name)
		_ = os.MkdirAll(d, 0o700)
		_ = os.WriteFile(filepath.Join(d, journalFile), b, 0o600)
		return OpenStore(d, storeKey)
	}
	// A changed byte of any record but the last is noticed, and nothing is lost by it.
	for at := 0; at < starts[len(starts)-1]; at += 7 {
		b := bytes.Clone(whole)
		b[at] ^= 1
		st, err := try("byte", b)
		if err != nil {
			continue
		}
		if !st.Damaged || st.Commit(Tx{Local: &Local{Muted: true}}) == nil {
			t.Fatalf("a change at %d was not seen", at)
		}
		st.Close()
		if !bytes.Equal(journal(t, filepath.Join(base, "byte")), b) {
			t.Fatal("the damaged file was changed")
		}
	}
	// Records left out, repeated or exchanged.
	second, third, fourth := starts[1], starts[2], starts[3]
	for name, b := range map[string][]byte{
		"out":      append(bytes.Clone(whole[:second]), whole[third:]...),
		"twice":    append(append(bytes.Clone(whole[:third]), whole[second:third]...), whole[third:]...),
		"exchange": append(append(append(bytes.Clone(whole[:second]), whole[third:fourth]...), whole[second:third]...), whole[fourth:]...),
	} {
		st, err := try(name, b)
		if err != nil {
			continue
		}
		if !st.Damaged {
			t.Errorf("%s was not seen", name)
		}
		st.Close()
	}
	// Whoever can write the file can number records anew, but not seal them.
	renumber := func(order ...int) []byte {
		out := bytes.Clone(whole[:headerSize])
		for n, at := range order {
			size := int(binary.BigEndian.Uint32(whole[starts[at]:]))
			lead := st.lead(size, uint64(n))
			out = append(append(out, lead[:]...), whole[starts[at]+recordHead:starts[at]+recordHead+size]...)
		}
		return out
	}
	if got := renumber(0, 1, 2, 3); !bytes.Equal(got, whole[:starts[4]]) {
		t.Fatal("the helper is wrong")
	}
	for name, order := range map[string][]int{"left out": {0, 2, 3, 4}, "exchanged": {0, 2, 1, 3}, "repeated": {0, 1, 1, 2}} {
		if st, err := try("renumbered "+name, renumber(order...)); err == nil {
			if !st.Damaged {
				t.Errorf("%s was not seen", name)
			}
			st.Close()
		}
	}
	// The end of another file of the same group.
	p.say("more")
	st = stored(t, p, filepath.Join(base, "g2"))
	st.Close()
	other := journal(t, filepath.Join(base, "g2"))
	if st, err := try("mix", append(bytes.Clone(whole), other[last:]...)); err != nil || len(st.S.Order) != len(p.s.Order)-1 {
		t.Error("a record of another file was taken", err)
	} else {
		st.Close()
	}
	for name, b := range map[string][]byte{"empty": nil, "head": whole[:headerSize], "half": whole[:headerSize+20], "noise": bytes.Repeat([]byte{9}, 500)} {
		if _, err := try(name, b); !errors.Is(err, ErrDamaged) {
			t.Errorf("%s: %v", name, err)
		}
	}
}

func TestStoreRollback(t *testing.T) {
	p := busyGroup(t)[0]
	dir := filepath.Join(t.TempDir(), "g")
	st := stored(t, p, dir)
	old := journal(t, dir)
	e, changes, err := st.S.Text(p.Signer, "after the copy", "", p.now+100)
	if err != nil {
		t.Fatal(err)
	}
	if err := st.Commit(Tx{Changes: changes}); err != nil {
		t.Fatal(err)
	}
	st.Close()
	_ = os.WriteFile(filepath.Join(dir, journalFile), old, 0o600)
	st = openStore(t, dir)
	again, changes, err := st.S.Text(p.Signer, "another", "", p.now+200)
	if err != nil || again.Sequence <= e.Sequence {
		t.Fatal(again.Sequence, e.Sequence, err)
	}
	if err := st.Commit(Tx{Changes: changes}); err != nil {
		t.Fatal(err)
	}
}

func TestStoreHidesAndForgets(t *testing.T) {
	all := busyGroup(t)
	p := all[1]
	dir := filepath.Join(t.TempDir(), "g")
	st := stored(t, p, dir)
	if err := st.Commit(Tx{Intent: &Intent{ID: "i", Content: Fields{"text": "a secret intent"}}, Local: &Local{Muted: true}, Add: []Task{{To: "a", Type: TaskKey, ID: "1"}}}); err != nil {
		t.Fatal(err)
	}
	search := func(when string, needles ...[]byte) {
		t.Helper()
		_ = filepath.Walk(dir, func(path string, info os.FileInfo, err error) error {
			if err != nil || info.IsDir() {
				return err
			}
			b, _ := os.ReadFile(path)
			for _, n := range needles {
				for _, n := range [][]byte{n, []byte(base64.StdEncoding.EncodeToString(n))} {
					if bytes.Contains(b, n) {
						t.Errorf("%s: %q in %s", when, n[:3], info.Name())
					}
				}
			}
			return nil
		})
	}
	needles := [][]byte{[]byte("a secret"), []byte(p.fingerprint), []byte(p.s.Head), []byte("group_event_v1"), storeKey}
	for _, k := range p.s.Keys {
		needles = append(needles, bytes.Clone(k.Secret))
	}
	search("before", needles...)
	was := st.fileID
	head, epoch, cursors := st.S.Head, st.S.Epoch, st.S.Cursors()
	for range 2 {
		if err := st.Forget(); err != nil {
			t.Fatal(err)
		}
	}
	check := func(st *Store) {
		t.Helper()
		if st.S.Head != head || st.S.Epoch != epoch || !reflect.DeepEqual(st.S.Cursors(), cursors) || len(st.S.Order) != 0 || len(st.S.Keys) != 1 ||
			!st.Local.Muted || len(st.Tasks) != 1 || len(st.Intents) != 1 {
			t.Fatalf("%+v", st.S)
		}
		for id, e := range st.S.Entries {
			if !e.Event.Kind.Control() && (e.Event.Ciphertext != "" || st.S.Content(id) != nil) {
				t.Error("content is still here")
			}
		}
		for _, d := range st.S.Participants() {
			events, _ := st.S.Since(d, 0, st.S.Me(), 1000)
			for _, e := range events {
				if e.Tombstone {
					t.Error("what was cleared here is passed on as deleted")
				}
			}
		}
	}
	check(st)
	if st.fileID == was {
		t.Fatal("what was cleared is still in the file")
	}
	st.Close()
	st = openStore(t, dir)
	check(st)
	late := all[0].say("after it")
	_, changes, err := st.S.Receive(late, all[0].device(), p.now+50)
	if err != nil || len(changes) != 1 || changes[0].Place == nil || changes[0].Place.Verdict != Accepted {
		t.Fatal(err, changes)
	}
	if err := st.Commit(Tx{Changes: changes}); err != nil {
		t.Fatal(err)
	}
	if len(st.S.Order) != 1 || st.S.Content(late.ID)["text"] != "after it" {
		t.Fatal("the new message is not here")
	}
	search("after", needles...)
	next := st.S.NextOwn
	if err := st.Leave(); err != nil {
		t.Fatal(err)
	}
	st.Close()
	st = openStore(t, dir)
	if st.S.NextOwn != next || len(st.S.Keys) != 0 || len(st.S.Entries) != 0 || st.S.Me().Status != Left || len(st.Tasks) != 0 || len(st.Intents) != 0 {
		t.Fatalf("%+v", st.S)
	}
}

// An event of an epoch whose secret was cleared keeps its place, but waits for
// nothing.
func TestLateEventOfAClearedEpoch(t *testing.T) {
	all := newGroup(t, 3)
	late := all[2].say("late")
	e := all[0].do(all[0].s.Remove(all[0].Signer, all[1].device(), false, "", all[0].now+5))
	_, _ = all[2].take(e, all[0])
	if _, err := all[0].s.MakeKey(all[0].Signer, all[2].device(), all[0].s.Epoch, 5); err != nil {
		t.Fatal(err)
	}
	all[0].commit(Change{Forget: &ForgetText{}})
	out, err := all[0].take(late, all[2])
	if err != nil || !out.Stored || len(all[0].s.Order) != 0 || len(all[0].s.Held) != 0 {
		t.Fatal(out, err)
	}
	all[0].reopen()
}

func TestStoreCompactInterrupted(t *testing.T) {
	p := busyGroup(t)[0]
	dir := filepath.Join(t.TempDir(), "g")
	st := stored(t, p, dir)
	st.Close()
	_ = os.WriteFile(filepath.Join(dir, journalFile+".new"), []byte("half"), 0o600)
	st = openStore(t, dir)
	sameState(t, p.s, st.S)
	if _, err := os.Stat(filepath.Join(dir, journalFile+".new")); err == nil {
		t.Fatal("the half is still here")
	}
	_ = os.Mkdir(filepath.Join(dir, journalFile+".new"), 0o700)
	before := journal(t, dir)
	if err := st.compact(); err == nil || !bytes.Equal(before, journal(t, dir)) {
		t.Fatal("compacted onto a directory")
	}
	if err := st.Commit(Tx{Local: &Local{Muted: true}}); err != nil {
		t.Fatal(err)
	}
}

func TestSnapshotIsTheSame(t *testing.T) {
	for _, p := range busyGroup(t) {
		dir := filepath.Join(t.TempDir(), "g")
		st := stored(t, p, dir)
		if err := st.compact(); err != nil {
			t.Fatal(err)
		}
		st.Close()
		st = openStore(t, dir)
		sameState(t, p.s, st.S)
		a, b := reflect.ValueOf(*p.s), reflect.ValueOf(*st.S)
		for i := range a.NumField() {
			name := a.Type().Field(i).Name
			if x, y := fmt.Sprintf("%+v", a.Field(i)), fmt.Sprintf("%+v", b.Field(i)); x != y && name != "People" && name != "Entries" && name != "authors" {
				t.Errorf("%s: %.600s; %.600s", name, x, y)
			}
		}
		if !reflect.DeepEqual(st.S.People, p.s.People) || !reflect.DeepEqual(st.S.Entries, p.s.Entries) || !reflect.DeepEqual(st.S.authors, p.s.authors) {
			t.Error("another state")
		}
		e, changes, err := st.S.Text(p.Signer, "goes on", "", p.now+1000)
		if err != nil || e.Sequence != p.s.NextOwn {
			t.Fatal(err)
		}
		if err := st.Commit(Tx{Changes: changes}); err != nil {
			t.Fatal(err)
		}
	}
}

func TestStoreBatch(t *testing.T) {
	p := busyGroup(t)[0]
	dir := filepath.Join(t.TempDir(), "g")
	st, err := CreateStore(dir, storeKey, Tx{Changes: p.log[:1]})
	if err != nil {
		t.Fatal(err)
	}
	size := st.size
	for _, c := range p.log[1:] {
		if err := st.Stage(Tx{Changes: []Change{c}}); err != nil {
			t.Fatal(err)
		}
	}
	sameState(t, p.s, st.S)
	if st.size != size {
		t.Fatal("written too early")
	}
	// What was staged comes before what is committed.
	if err := st.Commit(Tx{Add: []Task{{To: "a", Type: TaskEvent, ID: "1"}}}); err != nil {
		t.Fatal(err)
	}
	if err := st.Stage(Tx{Done: []string{Task{To: "a", Type: TaskEvent, ID: "1"}.Key()}}); err != nil {
		t.Fatal(err)
	}
	if err := st.Flush(); err != nil || st.next != 4 {
		t.Fatal(err, st.next)
	}
	st.Close()
	st = openStore(t, dir)
	sameState(t, p.s, st.S)
	if len(st.Tasks) != 0 || st.next != 4 {
		t.Fatal(st.Tasks, st.next)
	}
	// After a failure nothing more is taken.
	_ = st.file.Close()
	if st.Stage(Tx{Local: &Local{Muted: true}}) != nil || st.Flush() == nil || st.Stage(Tx{Local: &Local{}}) == nil || st.Commit(Tx{Local: &Local{}}) == nil {
		t.Fatal("the failure was not noticed")
	}
}

func TestStoreNames(t *testing.T) {
	root := t.TempDir()
	for _, id := range []string{"../../x", "a/b", "CON", "g"} {
		dir := GroupDir(root, id)
		if filepath.Dir(dir) != root {
			t.Errorf("%q is kept in %s", id, dir)
		}
		_ = os.Mkdir(dir, 0o700)
	}
	_ = os.Mkdir(filepath.Join(root, "other"), 0o700)
	if len(GroupDirs(root)) != 4 {
		t.Error(GroupDirs(root))
	}
	a, _ := GroupKey(storeKey, "a")
	b, _ := GroupKey(storeKey, "b")
	if bytes.Equal(a, b) || len(a) != 32 || bytes.Equal(a, storeKey) {
		t.Error("the keys of two groups")
	}
}

// FuzzStore reads files with changed bytes: nothing but what was written comes out.
func FuzzStore(f *testing.F) {
	p := busyGroup(f)[0]
	dir := filepath.Join(f.TempDir(), "g")
	st := stored(f, p, dir)
	st.Close()
	whole := journal(f, dir)
	f.Add(uint32(50), byte(1), uint32(len(whole)))
	f.Add(uint32(len(whole)-3), byte(255), uint32(200))
	f.Fuzz(func(t *testing.T, at uint32, x byte, size uint32) {
		d := t.TempDir()
		b := bytes.Clone(whole[:min(int(size), len(whole))])
		if int(at) < len(b) {
			b[at] ^= x
		}
		_ = os.WriteFile(filepath.Join(d, journalFile), b, 0o600)
		st, err := OpenStore(d, storeKey)
		if err != nil {
			return
		}
		defer st.Close()
		for _, id := range st.S.Order {
			if p.s.Entries[id] == nil {
				t.Fatal("an event that never was")
			}
		}
	})
}

// Run with TWOPCHAT_BIG=1.
func TestStoreOfManyEvents(t *testing.T) {
	if os.Getenv("TWOPCHAT_BIG") == "" {
		t.Skip("slow")
	}
	p := newGroup(t, 2)[0]
	dir := filepath.Join(t.TempDir(), "g")
	st := stored(t, p, dir)
	for i := range 100_000 {
		_, changes, err := st.S.Text(p.Signer, fmt.Sprintf("message number %d of them all", i), "", p.now+int64(i))
		if err != nil {
			t.Fatal(err)
		}
		if err := st.write(Tx{Changes: changes}, false); err != nil {
			t.Fatal(err)
		}
	}
	st.Close()
	for range 2 {
		began := time.Now()
		again := openStore(t, dir)
		t.Log(time.Since(began), len(again.S.Order))
		again.Close()
	}
	again := openStore(t, dir)
	if err := again.compact(); err != nil {
		t.Fatal(err)
	}
	again.Close()
	began := time.Now()
	again = openStore(t, dir)
	t.Log("compacted", time.Since(began), len(again.S.Order))
}
