package backup

import (
	"bytes"
	"errors"
	"io"
	"os"
	"path/filepath"
	"testing"
)

const password = "correct horse"

func make3(t *testing.T) (string, []byte, []byte) {
	t.Helper()
	dir := t.TempDir()
	seed := bytes.Repeat([]byte{7}, 32)
	big := bytes.Repeat([]byte("0123456789abcdef"), 20000) // several pieces
	tree := filepath.Join(dir, "tree")
	if err := os.MkdirAll(filepath.Join(tree, "files"), 0o700); err != nil {
		t.Fatal(err)
	}
	for name, data := range map[string][]byte{"files/big": big, "files/empty": nil, "other": {1}} {
		if err := os.WriteFile(filepath.Join(tree, name), data, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	at := filepath.Join(dir, "profile.2pbackup")
	w, err := Create(at, password, seed)
	if err != nil {
		t.Fatal(err)
	}
	if err := w.Begin("rows"); err != nil {
		t.Fatal(err)
	}
	for range 3 {
		if _, err := w.Write([]byte("row\n")); err != nil {
			t.Fatal(err)
		}
	}
	if err := w.AddTree("state/", tree, func(name string) bool { return name != "other" }); err != nil {
		t.Fatal(err)
	}
	if err := w.AddFile("gone", filepath.Join(dir, "gone")); err != nil {
		t.Fatal(err)
	}
	if err := w.Close(); err != nil {
		t.Fatal(err)
	}
	return at, seed, big
}

func readAll(at, password string) (map[string][]byte, error) {
	r, err := Open(at, password)
	if err != nil {
		return nil, err
	}
	defer r.Close()
	out := map[string][]byte{"seed": bytes.Clone(r.Seed)}
	for {
		name, err := r.Next()
		if err == io.EOF {
			return out, nil
		}
		if err != nil {
			return nil, err
		}
		if out[name], err = io.ReadAll(r); err != nil {
			return nil, err
		}
	}
}

func TestRoundtrip(t *testing.T) {
	at, seed, big := make3(t)
	got, err := readAll(at, password)
	if err != nil {
		t.Fatal(err)
	}
	if len(got) != 4 || !bytes.Equal(got["seed"], seed) || string(got["rows"]) != "row\nrow\nrow\n" ||
		!bytes.Equal(got["state/files/big"], big) || got["state/files/empty"] == nil {
		t.Fatalf("other content: %d entries", len(got))
	}
	if _, err := readAll(at, "wrong password"); !errors.Is(err, ErrPassword) {
		t.Fatal(err)
	}
	if _, err := Create(at, password, seed); err == nil {
		t.Fatal("replaced a file")
	}
	if _, err := Create(at+"2", "short", seed); !errors.Is(err, ErrPassword) {
		t.Fatal(err)
	}
	// Entries may be skipped.
	r, err := Open(at, password)
	if err != nil {
		t.Fatal(err)
	}
	defer r.Close()
	names := 0
	for {
		if _, err := r.Next(); err == io.EOF {
			break
		} else if err != nil {
			t.Fatal(err)
		}
		names++
	}
	if names != 3 {
		t.Fatal(names)
	}
}

func TestDamage(t *testing.T) {
	at, _, _ := make3(t)
	whole, err := os.ReadFile(at)
	if err != nil {
		t.Fatal(err)
	}
	const sealed = pieceSize + 16
	pieces := whole[headerSize:]
	swapped := bytes.Clone(whole)
	copy(swapped[headerSize+sealed:], pieces[2*sealed:3*sealed])
	copy(swapped[headerSize+2*sealed:], pieces[sealed:2*sealed])
	flipped := bytes.Clone(whole)
	flipped[len(flipped)-1] ^= 1
	greedy := bytes.Clone(whole)
	greedy[len(magic)+5] = 0xff // memory
	for name, data := range map[string][]byte{
		"cut at a piece":  whole[:headerSize+2*sealed],
		"cut in a piece":  whole[:len(whole)-5],
		"only a header":   whole[:headerSize],
		"empty":           nil,
		"more at the end": append(bytes.Clone(whole), 0),
		"swapped":         swapped,
		"flipped":         flipped,
		"greedy":          greedy,
	} {
		if err := os.WriteFile(at, data, 0o600); err != nil {
			t.Fatal(err)
		}
		if _, err := readAll(at, password); err == nil {
			t.Errorf("%s: accepted", name)
		}
	}
}

func TestExtractStaysInside(t *testing.T) {
	at, _, big := make3(t)
	r, err := Open(at, password)
	if err != nil {
		t.Fatal(err)
	}
	defer r.Close()
	root := t.TempDir()
	for _, name := range []string{"../a", "/a", "a/../../b", "", "a\\b", "c:x", "a//b"} {
		if r.Extract(root, name) == nil {
			t.Errorf("%q: extracted", name)
		}
	}
	for {
		name, err := r.Next()
		if err != nil {
			t.Fatal(err)
		}
		if name == "state/files/big" {
			break
		}
	}
	if err := r.Extract(root, "files/big"); err != nil {
		t.Fatal(err)
	}
	if got, _ := os.ReadFile(filepath.Join(root, "files", "big")); !bytes.Equal(got, big) {
		t.Fatal("other content")
	}
}
