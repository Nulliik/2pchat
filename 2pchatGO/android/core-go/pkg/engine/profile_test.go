package engine

import (
	"bytes"
	"context"
	"encoding/base64"
	"strings"
	"testing"
	"time"
)

var testAvatar = append([]byte{0xff, 0xd8, 0xff}, bytes.Repeat([]byte{7}, 100)...)

func TestProfileReachesContactsAndChanges(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir())
	if err := a.SetProfile(Profile{Name: " Ann\u202e\n ", About: "line\nnext", Avatar: testAvatar}); err != nil {
		t.Fatal(err)
	}
	befriend(t, a, b)
	b.expect(t, "profile", kind(KindProfile))
	got := b.PeerProfile(a.Fingerprint)
	if got.Name != "Ann" || got.About != "line\nnext" || !bytes.Equal(got.Avatar, testAvatar) {
		t.Fatalf("profile %q %q %d", got.Name, got.About, len(got.Avatar))
	}
	if err := a.SetProfile(Profile{}); err != nil {
		t.Fatal(err)
	}
	b.expect(t, "cleared", kind(KindProfile))
	if got := b.PeerProfile(a.Fingerprint); !got.empty() {
		t.Fatalf("profile remains %+v", got)
	}
	if err := a.SetProfile(Profile{Avatar: []byte("GIF89a")}); err == nil {
		t.Fatal("unsupported image accepted")
	}
}

func TestProfileStaysBetweenContacts(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir())
	if err := a.SetProfile(Profile{Name: "Secret"}); err != nil {
		t.Fatal(err)
	}
	// Pairing is not a contact yet, on either side.
	if err := a.AllowPairing(b.Fingerprint); err != nil {
		t.Fatal(err)
	}
	if err := b.Connect(context.Background(), a.Fingerprint, Direct, a.endpoint()); err != nil {
		t.Fatal(err)
	}
	a.expect(t, "online", presence(b.Fingerprint, StateOnline))
	b.sessionOf(a.Fingerprint).raw(t, map[string]any{"type": "profile_request"})
	b.sessionOf(a.Fingerprint).raw(t, map[string]any{"type": "profile_avatar_share", "nickname": "Intruder"})
	time.Sleep(300 * time.Millisecond)
	if !b.PeerProfile(a.Fingerprint).empty() || !a.PeerProfile(b.Fingerprint).empty() {
		t.Fatal("a profile left the contact list")
	}
	// Saving the contact during the session shares it, whoever saves first.
	if err := a.SetContacts([]Contact{{Fingerprint: b.Fingerprint, Route: Direct}}); err != nil {
		t.Fatal(err)
	}
	time.Sleep(200 * time.Millisecond)
	if err := b.SetContacts([]Contact{{Fingerprint: a.Fingerprint, Route: Direct}}); err != nil {
		t.Fatal(err)
	}
	b.expect(t, "profile after saving", kind(KindProfile))
}

func TestProfileFramesAreBounded(t *testing.T) {
	a, b := pair(t)
	toB := a.sessionOf(b.Fingerprint)
	toB.raw(t, map[string]any{
		"type": "profile_avatar_share", "nickname": strings.Repeat("я", 200), "about_me": strings.Repeat("a", 2000),
		"avatar_base64": base64.StdEncoding.EncodeToString(append([]byte{0xff, 0xd8, 0xff}, make([]byte, maxAvatar)...)),
	})
	b.expect(t, "profile", kind(KindProfile))
	got := b.PeerProfile(a.Fingerprint)
	if len([]rune(got.Name)) != maxProfileName || len(got.About) != maxProfileAbout || len(got.Avatar) != 0 {
		t.Fatalf("profile %d %d %d", len(got.Name), len(got.About), len(got.Avatar))
	}
	for i := range 2 * maxProfileFrames {
		toB.raw(t, map[string]any{"type": "profile_avatar_share", "nickname": strings.Repeat("x", i%40+1)})
	}
	toB.raw(t, map[string]any{"type": "read_receipt", "message_id": "end"})
	changes := 0
	for {
		event := b.expect(t, "end", func(e Event) bool { return e.Kind == KindProfile || e.Kind == KindRead })
		if event.Kind == KindRead {
			break
		}
		changes++
	}
	if changes != maxProfileFrames-1 {
		t.Fatalf("%d changes in one session", changes)
	}
}
