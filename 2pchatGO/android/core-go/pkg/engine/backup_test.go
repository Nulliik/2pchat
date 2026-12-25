package engine

import (
	"bytes"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"twopchat/core/pkg/backup"
	"twopchat/core/pkg/group"
)

const backupPassword = "correct horse"

func (n *node) backUp(t *testing.T) string {
	t.Helper()
	at := filepath.Join(t.TempDir(), "backup")
	w, err := n.StartBackup(at, backupPassword)
	if err != nil {
		t.Fatal(err)
	}
	if err := n.BackupState(w); err != nil {
		t.Fatal(err)
	}
	if err := w.Close(); err != nil {
		t.Fatal(err)
	}
	return at
}

func restore(t *testing.T, at string) (seed []byte, dir string) {
	t.Helper()
	r, err := backup.Open(at, backupPassword)
	if err != nil {
		t.Fatal(err)
	}
	defer r.Close()
	dir = t.TempDir()
	for {
		name, err := r.Next()
		if err == io.EOF {
			break
		}
		if err != nil {
			t.Fatal(err)
		}
		if err := RestoreState(r, dir, name); err != nil {
			t.Fatal(name, err)
		}
	}
	if err := MarkRestored(dir); err != nil {
		t.Fatal(err)
	}
	return bytes.Clone(r.Seed), dir
}

func TestBackupKeepsIdentityAndFiles(t *testing.T) {
	a := groupNode(t, newSeed(t), t.TempDir())
	content := bytes.Repeat([]byte("content"), 100000)
	const id = "0123456789abcdef0123456789abcdef"
	meta, err := a.PrepareLabeledData(content, FileLabel{Name: "a.bin"}, id)
	if err != nil {
		t.Fatal(err)
	}
	at := a.backUp(t)
	if raw, _ := os.ReadFile(at); bytes.Contains(raw, a.seed) {
		t.Fatal("the seed is in the clear")
	}
	fingerprint := a.Fingerprint
	a.Close()

	seed, dir := restore(t, at)
	if !bytes.Equal(seed, a.seed) {
		t.Fatal("another seed")
	}
	if _, err := os.Stat(filepath.Join(dir, portsFile)); err == nil {
		t.Fatal("the ports were taken along")
	}
	b := groupNode(t, seed, dir)
	if b.Fingerprint != fingerprint {
		t.Fatal("another identity")
	}
	out := filepath.Join(t.TempDir(), "out")
	if err := b.ExportFile(StoredFile{Peer: fingerprint, Outgoing: true, Meta: meta}, out); err != nil {
		t.Fatal(err)
	}
	if got, _ := os.ReadFile(out); !bytes.Equal(got, content) {
		t.Fatal("other content")
	}
}

// The profile wrote to the group after the backup. What it writes once it is
// restored must not look like a second event in the same place.
func TestRestoredProfileWritesToItsGroup(t *testing.T) {
	all := nodes(t, 3)
	friends(t, all, [2]int{0, 1}, [2]int{0, 2}, [2]int{1, 2})
	id := makeGroup(t, all)
	all[1].do(t, id, GroupCommand{Do: "text", Text: "before"})
	converged(t, id, all...)
	at := all[1].backUp(t)
	all[1].do(t, id, GroupCommand{Do: "text", Text: "after the backup"})
	converged(t, id, all...)
	all[1].Close()

	seed, dir := restore(t, at)
	back := groupNode(t, seed, dir)
	if _, err := os.Stat(filepath.Join(dir, restoredFile)); err == nil {
		t.Fatal("the mark stays")
	}
	// Before it hears from anybody.
	back.do(t, id, GroupCommand{Do: "text", Text: "restored"})
	all[1] = back
	back.contacts(t, all[0], all[2])
	all[0].contacts(t, back, all[2])
	all[2].contacts(t, all[0], back)
	converged(t, id, all...)
	if got := strings.Join(all[0].texts(id), "|"); !strings.Contains(got, "after the backup") || !strings.Contains(got, "restored") {
		t.Fatal(got)
	}
	for _, n := range all {
		n.look(id, func(s *group.State) {
			for _, p := range s.People {
				if p.Suspect {
					t.Error("a member is suspected")
				}
			}
		})
	}
	all[0].do(t, id, GroupCommand{Do: "text", Text: "last"})
	converged(t, id, all...)
}
