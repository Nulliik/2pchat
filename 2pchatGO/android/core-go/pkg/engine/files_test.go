package engine

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"twopchat/core/pkg/preview"
	"twopchat/core/pkg/transport"
)

const fileMsg = "0123456789abcdef0123456789abcdef"

func writeFile(t *testing.T, size int) (string, []byte) {
	t.Helper()
	body := make([]byte, size)
	if _, err := rand.Read(body); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(t.TempDir(), "src.bin")
	if err := os.WriteFile(path, body, 0o600); err != nil {
		t.Fatal(err)
	}
	return path, body
}

func fileEvent(kind, state string) func(Event) bool {
	return func(e Event) bool { return e.Kind == kind && (state == "" || e.State == state) }
}

func (n *node) export(t *testing.T, f StoredFile) []byte {
	t.Helper()
	dest := filepath.Join(t.TempDir(), "out.bin")
	if err := n.ExportFile(f, dest); err != nil {
		t.Fatal(err)
	}
	got, err := os.ReadFile(dest)
	if err != nil {
		t.Fatal(err)
	}
	return got
}

func (n *node) storeFiles(t *testing.T) []string {
	t.Helper()
	found, err := filepath.Glob(filepath.Join(n.dir, "files", "*"))
	if err != nil {
		t.Fatal(err)
	}
	return found
}

func TestFileWaitsForConsentAndArrivesSealed(t *testing.T) {
	a, b := pair(t)
	src, body := writeFile(t, 3*transport.DefaultChunkSize+17)
	raw, err := a.PrepareFile(src, "../photo.jpg", fileMsg)
	if err != nil {
		t.Fatal(err)
	}
	_ = os.Remove(src)
	// An answer to an old offer reaches the application, not the file.
	if err := b.AcceptFile(a.Fingerprint, raw); err != nil {
		t.Fatal(err)
	}
	if got := a.expect(t, "wanted", fileEvent(KindFileWanted, "")); got.ID != fileMsg {
		t.Fatalf("wanted %+v", got)
	}
	if err := a.RefuseFile(b.Fingerprint, fileMsg); err != nil {
		t.Fatal(err)
	}
	b.expect(t, "refused", fileEvent(KindFileEnded, "in"))
	if err := a.SendFile(b.Fingerprint, raw); err != nil {
		t.Fatal(err)
	}
	offer := b.expect(t, "offer", fileEvent(KindFileOffer, "consent"))
	if offer.ID != fileMsg || !strings.Contains(offer.Text, `"photo.jpg"`) {
		t.Fatalf("offer %+v", offer)
	}
	time.Sleep(200 * time.Millisecond)
	if found := b.storeFiles(t); len(found) != 0 {
		t.Fatalf("stored before consent: %v", found)
	}
	if err := b.AcceptFile(a.Fingerprint, offer.Text); err != nil {
		t.Fatal(err)
	}
	b.expect(t, "done", fileEvent(KindFileDone, "in"))
	in := StoredFile{a.Fingerprint, false, offer.Text}
	if !bytes.Equal(b.export(t, in), body) || !bytes.Equal(a.export(t, StoredFile{b.Fingerprint, true, raw}), body) {
		t.Fatal("content differs")
	}
	for _, path := range append(a.storeFiles(t), b.storeFiles(t)...) {
		data, _ := os.ReadFile(path)
		if bytes.Contains(data, body[:64]) {
			t.Fatalf("%s holds the content in the clear", path)
		}
	}
	if err := b.DeleteFile(in); err != nil || len(b.storeFiles(t)) != 0 {
		t.Fatalf("store remains: %v %v", err, b.storeFiles(t))
	}
}

// The receiver restarts in the middle: only missing chunks travel again.
func TestFileContinuesAfterRestart(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	bSeed, bDir := newSeed(t), t.TempDir()
	b := startNode(t, bSeed, bDir)
	befriend(t, a, b)
	waitBothOnline(t, a, b)
	src, body := writeFile(t, 40*transport.DefaultChunkSize)
	raw, err := a.PrepareFile(src, "big.bin", fileMsg)
	if err != nil {
		t.Fatal(err)
	}
	if err := a.SendFile(b.Fingerprint, raw); err != nil {
		t.Fatal(err)
	}
	offer := b.expect(t, "offer", fileEvent(KindFileOffer, ""))
	if err := b.AcceptFile(a.Fingerprint, offer.Text); err != nil {
		t.Fatal(err)
	}
	b.expect(t, "progress", fileEvent(KindFileProgress, "in"))
	b.Close()
	ref, err := refOf(StoredFile{a.Fingerprint, false, offer.Text})
	if err != nil {
		t.Fatal(err)
	}
	mask, err := transport.LoadBitmaskFromFile(filepath.Join(bDir, "files", ref.name+".mask"))
	if err != nil || mask.Count() == 0 || mask.IsComplete() {
		t.Fatalf("not interrupted in the middle: %v", err)
	}
	before := mask.Count()

	b2 := startNode(t, bSeed, bDir)
	if err := b2.SetContacts([]Contact{{Fingerprint: a.Fingerprint, Route: Direct, Endpoints: []string{a.endpoint()}}}); err != nil {
		t.Fatal(err)
	}
	waitBothOnline(t, a, b2)
	if err := a.SendFile(b2.Fingerprint, raw); err != nil {
		t.Fatal(err)
	}
	b2.expect(t, "offer again", fileEvent(KindFileOffer, ""))
	_, a.cursor = a.Snapshot()
	if err := b2.AcceptFile(a.Fingerprint, offer.Text); err != nil {
		t.Fatal(err)
	}
	if got := a.expect(t, "sender continues", fileEvent(KindFileProgress, "out")); got.Done <= int64(before)*transport.DefaultChunkSize {
		t.Fatalf("started over: %d after %d chunks", got.Done, before)
	}
	b2.expect(t, "done", fileEvent(KindFileDone, "in"))
	if !bytes.Equal(b2.export(t, StoredFile{a.Fingerprint, false, offer.Text}), body) {
		t.Fatal("content differs after resume")
	}
}

// A Kotlin client sends the metadata without consent and the chunks at once.
func TestKotlinFileIsStoredFromContactOnly(t *testing.T) {
	a, b := pair(t)
	src, body := writeFile(t, transport.DefaultChunkSize+5)
	raw, err := a.PrepareFile(src, "k.bin", "6f1c2d3e-4b5a-6789-8abc-def012345678")
	if err != nil {
		t.Fatal(err)
	}
	// What identity_info of a Kotlin client does; kotlin_interop_test.go checks it.
	a.mu.Lock()
	a.peers[b.Fingerprint].engine, a.peers[b.Fingerprint].kotlin = false, true
	a.mu.Unlock()
	if err := a.SendFile(b.Fingerprint, raw); err != nil {
		t.Fatal(err)
	}
	offer := b.expect(t, "auto offer", fileEvent(KindFileOffer, "auto"))
	b.expect(t, "done", fileEvent(KindFileDone, "in"))
	a.expect(t, "sent", fileEvent(KindFileDone, "out"))
	if !bytes.Equal(b.export(t, StoredFile{a.Fingerprint, false, offer.Text}), body) {
		t.Fatal("content differs")
	}

	c := startNode(t, newSeed(t), t.TempDir())
	if err := b.AllowPairing(c.Fingerprint); err != nil {
		t.Fatal(err)
	}
	if err := c.Connect(context.Background(), b.Fingerprint, Direct, b.endpoint()); err != nil {
		t.Fatal(err)
	}
	var fields map[string]any
	_ = json.Unmarshal([]byte(raw), &fields)
	fields["message_id"], fields["id"] = "other", "other"
	c.sessionOf(b.Fingerprint).raw(t, fields)
	time.Sleep(300 * time.Millisecond)
	if found := b.storeFiles(t); len(found) != 1 {
		t.Fatalf("a peer that is not a contact stored a file: %v", found)
	}
}

// The sender chooses a file's ID. It must not reach another stored file.
func TestFileIDCannotNameAnotherStore(t *testing.T) {
	a, b := pair(t)
	src, body := writeFile(t, 1000)
	mine, err := b.PrepareFile(src, "mine.bin", fileMsg)
	if err != nil {
		t.Fatal(err)
	}
	// a learned the metadata of b's file and offers "the same" file back.
	var fields map[string]any
	if err := json.Unmarshal([]byte(mine), &fields); err != nil {
		t.Fatal(err)
	}
	a.sessionOf(b.Fingerprint).raw(t, fields)
	b.expect(t, "offer", fileEvent(KindFileOffer, "auto"))
	meta, _ := parseFile(mine)
	a.mu.Lock()
	s := a.peers[b.Fingerprint].session
	a.mu.Unlock()
	if _, err := s.SendReliableFileChunk(meta.FileID, 0, bytes.Repeat([]byte{7}, 1000+recordOverhead)); err != nil {
		t.Fatal(err)
	}
	a.sessionOf(b.Fingerprint).raw(t, map[string]any{"type": typeFileCancel, "message_id": fileMsg})
	b.expect(t, "cancel", fileEvent(KindFileEnded, ""))
	if !bytes.Equal(b.export(t, StoredFile{a.Fingerprint, true, mine}), body) {
		t.Fatal("a peer changed a file sent from here")
	}
	if newRef(meta, a.Fingerprint, false).name == newRef(meta, b.Fingerprint, false).name {
		t.Fatal("stores of two peers coincide")
	}
}

func TestDamagedFileIsRefusedAndInvalidMetadataIgnored(t *testing.T) {
	a, b := pair(t)
	src, _ := writeFile(t, 2000)
	raw, err := a.PrepareFile(src, "x.bin", fileMsg)
	if err != nil {
		t.Fatal(err)
	}
	var fields map[string]any
	_ = json.Unmarshal([]byte(raw), &fields)
	toB := a.sessionOf(b.Fingerprint)
	for key, value := range map[string]any{
		"file_size": float64(maxFileSize + 1), "num_chunks": 2.0, "chunk_size": 16.0, "message_id": "../x",
		"file_key": "AAAA", "chunk_format": "binary-v1",
	} {
		bad := copyFields(fields)
		bad[key] = value
		bad["id"] = "bad-" + key
		toB.raw(t, bad)
	}
	// A wrong hash: every chunk is authentic, the whole is not what was offered.
	sum := sha256.Sum256([]byte("other"))
	bad := copyFields(fields)
	bad["file_hash"], bad["id"] = transport.EncodeMetadataB64(sum[:]), "bad-hash"
	toB.raw(t, bad)
	got := b.expect(t, "only the well-formed offer", func(e Event) bool { return strings.HasPrefix(e.Kind, "file") })
	if got.Kind != KindFileOffer || got.ID != fileMsg {
		t.Fatalf("event %+v", got)
	}
	meta, _ := parseFile(raw)
	store, _ := os.ReadFile(a.filePath(newRef(meta, "", true), ".enc"))
	a.mu.Lock()
	s := a.peers[b.Fingerprint].session
	a.mu.Unlock()
	if _, err := s.SendReliableFileChunk(meta.FileID, 0, store); err != nil {
		t.Fatal(err)
	}
	b.expect(t, "refused", fileEvent(KindFileEnded, "in"))
	if found := b.storeFiles(t); len(found) != 0 {
		t.Fatalf("damaged file kept: %v", found)
	}

	empty, _ := writeFile(t, 0)
	if _, err := a.PrepareFile(empty, "e", "id1"); err == nil {
		t.Fatal("empty file accepted")
	}
	if _, err := a.PrepareFile(t.TempDir(), "d", "id2"); err == nil {
		t.Fatal("directory accepted")
	}
}

// The copy has its own key, and nothing is left in the clear.
func TestCaptionTravelsAndIsCleaned(t *testing.T) {
	a, b := pair(t)
	long := strings.Repeat("<&ё", maxCaption)
	raw, err := a.PrepareLabeledData([]byte("content"), FileLabel{Name: "a.txt", Caption: "first\nsecond\u202e" + long, Emoji: "😀"}, fileMsg)
	if err != nil || len(raw) > maxFileMeta {
		t.Fatalf("%v, %d bytes", err, len(raw))
	}
	if err := a.SendFile(b.Fingerprint, raw); err != nil {
		t.Fatal(err)
	}
	offer := b.expect(t, "offer", kind(KindFileOffer))
	meta, err := parseFile(offer.Text)
	if err != nil || !strings.HasPrefix(meta.Caption, "first\nsecond<&ё") || len([]rune(meta.Caption)) != maxCaption || meta.Emoji != "😀" {
		t.Fatalf("%v %q", err, meta.Caption)
	}
	copied, err := a.ForwardFile(StoredFile{b.Fingerprint, true, raw}, "a.txt", "0123456789abcdef0123456789abcdef")
	if err != nil {
		t.Fatal(err)
	}
	if again, err := parseFile(copied); err != nil || again.Caption != meta.Caption {
		t.Fatal("the caption was lost")
	}
}

func TestManyAcceptedFilesArriveInTurn(t *testing.T) {
	a, b := pair(t)
	const files = 9
	offers := map[string]string{}
	for i := range files {
		id := "album_" + strings.Repeat("x", i)
		raw, err := a.PrepareData(bytes.Repeat([]byte{byte(i)}, 600<<10), "part.bin", id)
		if err != nil {
			t.Fatal(err)
		}
		if err := a.SendFile(b.Fingerprint, raw); err != nil {
			t.Fatal(err)
		}
		offer := b.expect(t, "offer", kind(KindFileOffer))
		offers[offer.ID] = offer.Text
	}
	accept := func() {
		for _, raw := range offers {
			if err := b.AcceptFile(a.Fingerprint, raw); err != nil && !errors.Is(err, preview.ErrBusy) {
				t.Fatal(err)
			}
		}
	}
	opened := 0
	for _, raw := range offers {
		ref, err := refOf(StoredFile{a.Fingerprint, false, raw})
		if err != nil {
			t.Fatal(err)
		}
		if opened == maxInbound {
			if err := b.AcceptFile(a.Fingerprint, raw); !errors.Is(err, preview.ErrBusy) {
				t.Fatalf("too many at once: %v", err)
			}
			break
		}
		if _, err := b.openInbound(a.Fingerprint, ref); err != nil {
			t.Fatal(err)
		}
		opened++
	}
	accept()
	// Asking again as files arrive brings the rest.
	for len(offers) > 0 {
		done := b.expect(t, "done", fileEvent(KindFileDone, fileDirIn))
		if offers[done.ID] == "" {
			continue // reported again when it was asked for
		}
		data, err := b.ReadFile(StoredFile{a.Fingerprint, false, offers[done.ID]})
		if err != nil || len(data) != 600<<10 {
			t.Fatal(err)
		}
		last := offers[done.ID]
		delete(offers, done.ID)
		accept()
		if len(offers) == 0 {
			// A complete file is not asked for again.
			if err := b.AcceptFile(a.Fingerprint, last); err != nil || b.receiving(a.Fingerprint, mustRef(t, a.Fingerprint, last)) {
				t.Fatalf("a complete file is received again: %v", err)
			}
		}
	}
}

func mustRef(t *testing.T, peer, raw string) fileRef {
	t.Helper()
	ref, err := refOf(StoredFile{peer, false, raw})
	if err != nil {
		t.Fatal(err)
	}
	return ref
}

func TestForwardedFile(t *testing.T) {
	a, b := pair(t)
	path, body := writeFile(t, 300_000)
	raw, err := a.PrepareFile(path, "report.bin", fileMsg)
	if err != nil {
		t.Fatal(err)
	}
	source := StoredFile{b.Fingerprint, true, raw}
	const id = "fedcba9876543210fedcba9876543210"
	copied, err := a.ForwardFile(source, "report.bin", id)
	if err != nil {
		t.Fatal(err)
	}
	meta := func(raw string) *transport.FileMetadata {
		m, err := parseFile(raw)
		if err != nil {
			t.Fatal(err)
		}
		return m
	}
	before, after := meta(raw), meta(copied)
	if bytes.Equal(before.FileKey, after.FileKey) || bytes.Equal(before.FileID, after.FileID) {
		t.Fatal("the copy shares a key or an identifier")
	}
	if got := a.export(t, StoredFile{b.Fingerprint, true, copied}); !bytes.Equal(got, body) {
		t.Fatal("content changed")
	}
	// A damaged source, also in its last record, leaves nothing behind.
	ref, err := refOf(source)
	if err != nil {
		t.Fatal(err)
	}
	stored, err := os.ReadFile(a.filePath(ref, ".enc"))
	if err != nil {
		t.Fatal(err)
	}
	files := len(a.storeFiles(t))
	for _, at := range []int{10, len(stored) - 1} {
		bad := bytes.Clone(stored)
		bad[at] ^= 1
		if err := os.WriteFile(a.filePath(ref, ".enc"), bad, 0o600); err != nil {
			t.Fatal(err)
		}
		if _, err := a.ForwardFile(source, "x", "00000000000000000000000000000001"); err == nil {
			t.Fatalf("a file damaged at %d was forwarded", at)
		}
	}
	if err := os.WriteFile(a.filePath(ref, ".enc"), stored, 0o600); err != nil {
		t.Fatal(err)
	}
	// A wrong whole-file hash with intact records is refused as well.
	before.FileHash[0] ^= 1
	lying, err := encodeFile(before)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := a.ForwardFile(StoredFile{b.Fingerprint, true, lying}, "x", "00000000000000000000000000000002"); err == nil {
		t.Fatal("a wrong hash passed")
	}
	if got := len(a.storeFiles(t)); got != files {
		t.Fatalf("%d stored files, had %d", got, files)
	}
}

// Yggdrasil keeps a second chunk in flight like Direct: with one the link
// idles for a round trip after every chunk.
func TestPushWindowKeepsOverlayBusy(t *testing.T) {
	if got := pushWindow(false); got != 2 {
		t.Fatalf("direct/yggdrasil window = %d, want 2", got)
	}
	if got := pushWindow(true); got != 1 {
		t.Fatalf("tor window = %d, want 1", got)
	}
}
