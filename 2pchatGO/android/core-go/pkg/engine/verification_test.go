package engine

import (
	"bytes"
	"strings"
	"testing"
)

func verification(state string) func(Event) bool {
	return func(e Event) bool { return e.Kind == KindVerification && e.State == state }
}

func TestVerificationFrames(t *testing.T) {
	a, b := pair(t)
	for _, state := range []string{"request", "yes", "no"} {
		if err := a.SendVerification(b.Fingerprint, state); err != nil {
			t.Fatal(err)
		}
		b.expect(t, state, verification(state))
	}
	if a.SendVerification(b.Fingerprint, "maybe") == nil || a.SendVerification(a.Fingerprint, "yes") == nil {
		t.Fatal("a bad state or a stranger was accepted")
	}
	raw := a.sessionOf(b.Fingerprint)
	raw.raw(t, map[string]any{"type": typeVerifyResponse, "success": "true"})
	for range maxVerifyFrames + 5 {
		raw.raw(t, map[string]any{"type": typeVerifyRequest})
	}
	if err := a.SendMessage(b.Fingerprint, Message{ID: fileMsg, Text: "after"}); err != nil {
		t.Fatal(err)
	}
	seen := 0
	b.expect(t, "after", func(e Event) bool {
		if e.Kind == KindVerification {
			seen++
		}
		return e.Kind == KindMessage
	})
	if seen != maxVerifyFrames-3 {
		t.Fatalf("%d accepted", seen)
	}
}

func TestVerificationNeedsContact(t *testing.T) {
	a, b := pair(t)
	b.mu.Lock()
	b.peers[a.Fingerprint].contact = false
	b.mu.Unlock()
	a.sessionOf(b.Fingerprint).raw(t, map[string]any{"type": typeVerifyResponse, "success": true})
	if err := a.SendMessage(b.Fingerprint, Message{ID: fileMsg, Text: "after"}); err != nil {
		t.Fatal(err)
	}
	b.expect(t, "after", func(e Event) bool {
		if e.Kind == KindVerification {
			t.Fatal("accepted from a stranger")
		}
		return e.Kind == KindMessage
	})
}

func TestAlbumTravels(t *testing.T) {
	a, b := pair(t)
	raw, err := a.PrepareLabeledData([]byte("part"), FileLabel{Name: "a.jpg", Album: Album{"album-1", 1, 3}}, "album-1_1")
	if err != nil {
		t.Fatal(err)
	}
	if err := a.SendFile(b.Fingerprint, raw); err != nil {
		t.Fatal(err)
	}
	offer := b.expect(t, "offer", kind(KindFileOffer))
	meta, err := parseFile(offer.Text)
	if err != nil || meta.AlbumID != "album-1" || meta.AlbumIndex == nil || *meta.AlbumIndex != 1 || meta.AlbumCount != 3 {
		t.Fatalf("%v %+v", err, meta)
	}
	// A copy for someone else is a file of its own.
	copied, err := a.ForwardFile(StoredFile{b.Fingerprint, true, raw}, "a.jpg", fileMsg)
	if err != nil {
		t.Fatal(err)
	}
	if meta, err := parseFile(copied); err != nil || meta.AlbumID != "" {
		t.Fatal("the copy is still a part of the album")
	}
	for _, bad := range []Album{{"x", -1, 3}, {"x", 3, 3}, {"x", 0, 1}, {"x", 0, 101}, {"../x", 0, 2}, {strings.Repeat("x", 65), 0, 2}} {
		raw, err := a.PrepareLabeledData([]byte("part"), FileLabel{Name: "a.jpg", Album: bad}, fileMsg)
		if err != nil {
			t.Fatal(err)
		}
		if meta, err := parseFile(raw); err != nil || meta.AlbumID != "" || meta.AlbumIndex != nil || meta.AlbumCount != 0 {
			t.Fatalf("%+v kept", bad)
		}
	}
	// The same from a peer that does not check.
	forged := strings.Replace(raw, `"album_index":1`, `"album_index":7`, 1)
	if meta, err := parseFile(forged); err != nil || meta.AlbumID != "" {
		t.Fatal("a part outside its album was kept")
	}
}

func TestHashCode(t *testing.T) {
	salt := bytes.Repeat([]byte{7}, 16)
	one, err := HashCode("1234", salt)
	if err != nil || len(one) != 32 {
		t.Fatal(err)
	}
	again, _ := HashCode("1234", salt)
	other, _ := HashCode("1235", salt)
	salted, _ := HashCode("1234", bytes.Repeat([]byte{8}, 16))
	if !bytes.Equal(one, again) || bytes.Equal(one, other) || bytes.Equal(one, salted) {
		t.Fatal("wrong hash")
	}
	for _, bad := range []string{"", "123", strings.Repeat("1", 257)} {
		if _, err := HashCode(bad, salt); err == nil {
			t.Fatalf("%q accepted", bad)
		}
	}
	if _, err := HashCode("1234", salt[:8]); err == nil {
		t.Fatal("a short salt was accepted")
	}
}
