package engine

import (
	"bytes"
	"compress/gzip"
	"crypto/sha256"
	"fmt"
	"os"
	"path/filepath"
	"testing"
)

func TestSpeechInstall(t *testing.T) {
	var b bytes.Buffer
	w := gzip.NewWriter(&b)
	w.Write([]byte("model"))
	w.Close()
	dir := t.TempDir()
	p := speechPack{int64(b.Len()), 5, fmt.Sprintf("%x", sha256.Sum256([]byte("model")))}
	for _, bad := range []speechPack{{p.Bytes, 4, p.SHA256}, {p.Bytes, 5, "wrong"}, {p.Bytes - 1, 5, p.SHA256}} {
		if bad.install(bytes.NewReader(b.Bytes()), dir) == nil {
			t.Fatal("accepted invalid pack")
		}
		if files, _ := os.ReadDir(dir); len(files) != 0 {
			t.Fatal("partial file")
		}
	}
	if err := p.install(&b, dir); err != nil {
		t.Fatal(err)
	}
	if data, err := os.ReadFile(filepath.Join(dir, p.SHA256+".tzf")); err != nil || string(data) != "model" {
		t.Fatal(err)
	}
}
