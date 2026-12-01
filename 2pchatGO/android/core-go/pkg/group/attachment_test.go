package group

import (
	"bytes"
	"encoding/json"
	"strings"
	"testing"
)

func sampleManifest(t testing.TB) (Manifest, [][]byte) {
	t.Helper()
	m := NewManifest("a.bin", "x/y")
	var sealed [][]byte
	for _, size := range []int{BlockSize, 1000} {
		b, err := m.SealBlock(bytes.Repeat([]byte{byte(size)}, size))
		if err != nil {
			t.Fatal(err)
		}
		sealed = append(sealed, b)
	}
	m.Hash = strings.Repeat("ab", 32)
	return m, sealed
}

func TestManifest(t *testing.T) {
	m, sealed := sampleManifest(t)
	raw, _ := json.Marshal(m.Fields())
	f, err := Decode(raw)
	if err != nil {
		t.Fatal(err)
	}
	again, err := ParseManifest(f)
	if err != nil || again.Size != BlockSize+1000 || len(again.Blocks) != 2 {
		t.Fatal(again, err)
	}
	for i, b := range sealed {
		if plain, err := again.OpenBlock(i, b); err != nil || len(plain) != int(m.Blocks[i].Size) || !BlockIs(m.Blocks[i].CID, b) {
			t.Fatal(i, err)
		}
		b[5] ^= 1
		if _, err := again.OpenBlock(i, b); err == nil {
			t.Fatal("a changed block was opened")
		}
		b[5] ^= 1
	}
	// A block of one place is not one of another, nor of another attachment.
	other, _ := sampleManifest(t)
	if _, err := other.OpenBlock(1, sealed[1]); err == nil {
		t.Fatal("a block of another attachment")
	}
	swapped := again
	swapped.Blocks = []Block{again.Blocks[1], again.Blocks[0]}
	if _, err := swapped.OpenBlock(0, sealed[1]); err == nil {
		t.Fatal("a block in another place")
	}
	for name, change := range map[string]func(Fields){
		"version":    func(f Fields) { f["version"] = 2.0 },
		"size":       func(f Fields) { f["plaintext_size"] = 5.0 },
		"huge":       func(f Fields) { f["plaintext_size"] = float64(MaxAttachment + 1) },
		"chunk":      func(f Fields) { f["chunk_size"] = 1.0 },
		"key":        func(f Fields) { f["content_key"] = "AAAA" },
		"no blocks":  func(f Fields) { f["blocks"] = []any{} },
		"name":       func(f Fields) { f["file_name"] = "../" },
		"hash":       func(f Fields) { f["plaintext_sha256"] = "x" },
		"block size": func(f Fields) { f["blocks"].([]any)[0].(Fields)["plaintext_bytes"] = 7.0 },
		"order":      func(f Fields) { f["blocks"].([]any)[0].(Fields)["index"] = 1.0 },
		"cid":        func(f Fields) { f["blocks"].([]any)[0].(Fields)["cid"] = "../../x" },
		"nonce":      func(f Fields) { f["blocks"].([]any)[0].(Fields)["nonce"] = "" },
	} {
		f, _ := Decode(raw)
		change(f)
		if _, err := ParseManifest(f); err == nil {
			t.Error(name, "was accepted")
		}
	}
	for name, want := range map[string]string{`a/b\c.txt`: "c.txt", "..": "", "": "", "x\u202egnp.exe": "x gnp.exe", "a:b": "a_b", "/": "", strings.Repeat("я", 400): strings.Repeat("я", 200)} {
		if got := FileName(name); got != want {
			t.Errorf("%q became %q", name, got)
		}
	}
}

func FuzzManifest(f *testing.F) {
	m, _ := sampleManifest(f)
	raw, _ := json.Marshal(m.Fields())
	f.Add(raw)
	f.Fuzz(func(t *testing.T, raw []byte) {
		fields, err := Decode(raw)
		if err != nil {
			return
		}
		m, err := ParseManifest(fields)
		if err != nil {
			return
		}
		var sum int64
		for _, b := range m.Blocks {
			if BlockName(b.CID) == "" || b.Size <= 0 || b.Size > m.BlockSize {
				t.Fatal(b)
			}
			sum += b.Size
		}
		if sum != m.Size || m.Size > MaxAttachment || m.Name == "" || strings.ContainsAny(m.Name, `/\:`) {
			t.Fatal(m.Size, m.Name)
		}
		if again, err := ParseManifest(m.Fields()); err != nil || again.Size != m.Size {
			t.Fatal(err)
		}
	})
}
