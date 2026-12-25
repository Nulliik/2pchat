package preview

import (
	"bytes"
	"errors"
	"os"
	"path/filepath"
	"testing"
)

func TestStoredProfileSharesIdentityAcrossConcurrentOpens(t *testing.T) {
	dir := t.TempDir()
	results := make(chan string, 2)
	for range 2 {
		go func() {
			node, err := OpenStoredProfile(Direct, dir)
			if err != nil {
				t.Error(err)
				results <- ""
				return
			}
			defer node.Close()
			results <- node.Fingerprint
		}()
	}
	first, second := <-results, <-results
	if first == "" || first != second {
		t.Fatal("concurrent opens returned different identities")
	}
	reopened, err := OpenStoredProfile(Direct, dir)
	if err != nil {
		t.Fatal(err)
	}
	defer reopened.Close()
	if reopened.Fingerprint != first {
		t.Fatal("reopened profile has a different identity")
	}
}

func TestStoredProfileReportsCorruptKey(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, profileKeyFile)
	corrupt := []byte{dpapiVersion, 0x11, 0x22}
	if err := os.WriteFile(path, corrupt, 0600); err != nil {
		t.Fatal(err)
	}
	node, err := OpenStoredProfile(Direct, dir)
	if node != nil {
		node.Close()
		t.Fatal("opened a profile with a corrupt key")
	}
	if !errors.Is(err, ErrProfile) {
		t.Fatalf("open = %v, want profile error", err)
	}
	data, err := os.ReadFile(path)
	if err != nil || !bytes.Equal(data, corrupt) {
		t.Fatal("corrupt key was modified after failed restore")
	}
}
