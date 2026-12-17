package engine

import (
	"bytes"
	"strings"
	"testing"
	"time"

	"twopchat/core/pkg/preview"
)

func pair(t *testing.T) (*node, *node) {
	t.Helper()
	a := startNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir())
	befriend(t, a, b)
	waitBothOnline(t, a, b)
	return a, b
}

func kind(k string) func(Event) bool { return func(e Event) bool { return e.Kind == k } }

func (n *node) sessionOf(peer string) *peerSession {
	n.mu.Lock()
	defer n.mu.Unlock()
	return &peerSession{n.peers[peer], n}
}

type peerSession struct {
	p *peer
	n *node
}

// raw sends a frame a modified or older client could send.
func (s *peerSession) raw(t *testing.T, fields map[string]any) {
	t.Helper()
	if err := s.n.sendFrame(s.p.fingerprint, fields); err != nil {
		t.Fatal(err)
	}
}

func TestReplyAndControlsReachThePeer(t *testing.T) {
	a, b := pair(t)
	const id = "0123456789abcdef0123456789abcdef"
	if err := a.SendMessage(b.Fingerprint, Message{ID: id, Text: "answer", ReplyTo: "m-1", ReplyText: strings.Repeat("я", 600)}); err != nil {
		t.Fatal(err)
	}
	got := b.expect(t, "reply", kind(KindMessage))
	if got.ID != id || got.Text != "answer" || got.ReplyTo != "m-1" || len(got.ReplyText) != maxQuote {
		t.Fatalf("reply %+v (%d)", got, len(got.ReplyText))
	}
	for _, c := range []struct {
		control Control
		want    Event
	}{
		{Control{Kind: "read", ID: id, Control: "read:" + id}, Event{Kind: KindRead, ID: id, Control: "read:" + id}},
		{Control{Kind: "edit", ID: id, Text: "new", Control: "edit:" + id}, Event{Kind: KindEdit, ID: id, Text: "new", Control: "edit:" + id}},
		{Control{Kind: "delete", ID: id, Control: "delete:" + id}, Event{Kind: KindDelete, ID: id, Control: "delete:" + id}},
		{Control{Kind: "reaction", ID: id, Text: "👍"}, Event{Kind: KindReaction, ID: id, Text: "👍"}},
		{Control{Kind: "unreact", ID: id, Text: "👍"}, Event{Kind: KindUnreact, ID: id, Text: "👍"}},
		{Control{Kind: "pin", ID: id, Text: "quoted", Version: 3, Own: true, Control: "pin:3"}, Event{Kind: KindPin, ID: id, Control: "pin:3"}},
		{Control{Kind: "unpin", Version: 4, Control: "pin:4"}, Event{Kind: KindPin, Control: "pin:4"}},
		{Control{Kind: "pinAck", Control: "pin:4"}, Event{Kind: KindAck, Control: "pin:4"}},
		{Control{Kind: "ack", Control: "edit:" + id}, Event{Kind: KindAck, Control: "edit:" + id}},
	} {
		if err := a.SendControl(b.Fingerprint, c.control); err != nil {
			t.Fatalf("%s: %v", c.control.Kind, err)
		}
		got := b.expect(t, c.control.Kind, kind(c.want.Kind))
		if got.ID != c.want.ID || got.Text != c.want.Text || got.Control != c.want.Control || got.Peer != a.Fingerprint {
			t.Fatalf("%s event %+v", c.control.Kind, got)
		}
	}
	for _, bad := range []Control{{Kind: "edit", ID: id}, {Kind: "reaction", ID: id, Text: "a\nb"}, {Kind: "unreact", ID: id, Text: " x"}, {Kind: "delete", ID: "a/b"},
		{Kind: "x", ID: id}, {Kind: "ack"}, {Kind: "pin", ID: id}, {Kind: "unpin", Version: maxPinVersion + 1}, {Kind: "read", ID: strings.Repeat("a", 65)}} {
		if err := a.SendControl(b.Fingerprint, bad); err == nil {
			t.Fatalf("accepted %+v", bad)
		}
	}
}

func TestOneTimeTextReachesCapablePeer(t *testing.T) {
	a, b := pair(t)
	const id = "0123456789abcdef0123456789abcdef"
	until(t, 5*time.Second, "view-once negotiation", func() bool {
		return a.supportsViewOnceText(a.sessionOf(b.Fingerprint).p) && b.supportsViewOnceText(b.sessionOf(a.Fingerprint).p)
	})
	if err := a.SendMessage(b.Fingerprint, Message{ID: id, Text: "private", OneTime: true}); err != nil {
		t.Fatal(err)
	}
	got := b.expect(t, "one-time text", kind(KindMessage))
	if got.ID != id || got.Text != "private" || !got.OneTime {
		t.Fatalf("one-time event: %+v", got)
	}
}

// The Kotlin client sends text frames with UUIDs and expects delivery_receipt.
func TestKotlinTextIsReadAndReceipted(t *testing.T) {
	a, b := pair(t)
	const id = "6f1c2d3e-4b5a-6789-8abc-def012345678"
	toB := a.sessionOf(b.Fingerprint)
	toB.raw(t, map[string]any{"type": "text", "message_id": id, "text": "hello", "sender": "Kotlin", "nickname": "Kotlin"})
	if got := b.expect(t, "text", kind(KindMessage)); got.ID != id || got.Text != "hello" {
		t.Fatalf("text %+v", got)
	}
	if err := b.SendReceipt(a.Fingerprint, id); err != nil {
		t.Fatal(err)
	}
	if got := a.expect(t, "receipt", kind(KindReceipt)); got.ID != id {
		t.Fatalf("receipt %+v", got)
	}

	for _, bad := range []map[string]any{
		{"type": "text", "message_id": "../x", "text": "a"},
		{"type": "text", "message_id": id, "text": strings.Repeat("a", maxFrameText+1)},
		{"type": "text", "message_id": id, "text": "  "},
		{"type": "edit_message", "message_id": id},
		{"type": "reaction", "message_id": id, "emoji": strings.Repeat("x", 33)},
		{"type": "delete_message", "message_id": 5},
		{"type": "edit_ack", "control_id": strings.Repeat("a", 200)},
		{"type": "pin_message", "msg_id": "../x", "pin_version": 1},
		{"type": "pin_message", "msg_id": id, "pin_version": 1e300},
		{"type": "unpin_message", "pin_version": 1.5},
	} {
		toB.raw(t, bad)
	}
	toB.raw(t, map[string]any{"type": "read_receipt", "message_id": "last"})
	for {
		got := b.expect(t, "only the valid frame", func(e Event) bool {
			return e.Kind != KindPresence && e.Kind != KindTyping && e.Kind != KindEndpoint
		})
		if got.Kind == KindRead && got.ID == "last" {
			break
		}
		t.Fatalf("invalid frame became %+v", got)
	}
}

// A peer that runs the earlier preview node keeps getting delivery v1.
func TestDeliveryV1PeerIsAnsweredInKind(t *testing.T) {
	a, b := pair(t)
	const id = "0123456789abcdef0123456789abcdef"
	fields, err := preview.DeliveryFields(preview.DeliveryEvent{ID: id, Text: "old"})
	if err != nil {
		t.Fatal(err)
	}
	a.sessionOf(b.Fingerprint).raw(t, fields)
	b.expect(t, "v1", kind(KindMessage))
	if !b.usesDeliveryV1(a.Fingerprint) || a.usesDeliveryV1(b.Fingerprint) {
		t.Fatal("format is not tracked per peer")
	}
}

func TestRemovedContactIsDisconnected(t *testing.T) {
	a, b := pair(t)
	if err := a.SetContacts(nil); err != nil {
		t.Fatal(err)
	}
	deadline := time.Now().Add(5 * time.Second)
	for a.state(b.Fingerprint) == StateOnline {
		if time.Now().After(deadline) {
			t.Fatal("removed contact is still connected")
		}
		time.Sleep(20 * time.Millisecond)
	}
	time.Sleep(300 * time.Millisecond)
	if a.state(b.Fingerprint) == StateOnline {
		t.Fatal("removed contact reconnected")
	}
}

func TestFileNeedsConsentAndSurvivesOnlyWhenComplete(t *testing.T) {
	a, b := pair(t)
	body := bytes.Repeat([]byte("engine file\n"), 4000) // two blocks
	id, _, err := a.Attachment(b.Fingerprint, preview.AttachmentCommand{Action: "offer", Name: "a.txt", Size: len(body)})
	if err != nil {
		t.Fatal(err)
	}
	offer := b.expect(t, "offer", kind(KindFile))
	if offer.Incoming == nil || offer.Incoming.ID != id || offer.Incoming.State != "offered" {
		t.Fatalf("offer %+v", offer.Incoming)
	}
	const block = 32 * 1024
	send := func(offset int) error {
		_, _, err := a.Attachment(b.Fingerprint, preview.AttachmentCommand{Action: "chunk", ID: id, Offset: offset, Data: body[offset:min(len(body), offset+block)]})
		return err
	}
	if send(0) == nil {
		t.Fatal("sent before consent")
	}
	if _, _, err := b.Attachment(a.Fingerprint, preview.AttachmentCommand{Action: "accept", ID: id}); err != nil {
		t.Fatal(err)
	}
	a.expect(t, "accepted", func(e Event) bool { return e.Kind == KindFile && e.Outgoing != nil && e.Outgoing.State == "active" })
	for offset := 0; offset < len(body); offset += block {
		if err := send(offset); err != nil {
			t.Fatal(err)
		}
	}
	b.expect(t, "ready", func(e Event) bool { return e.Kind == KindFile && e.Incoming != nil && e.Incoming.State == "ready" })
	a.expect(t, "done", func(e Event) bool { return e.Kind == KindFile && e.Outgoing != nil && e.Outgoing.State == "done" })

	// A complete file outlives its session; a pending one ends with it.
	pending, _, err := b.Attachment(a.Fingerprint, preview.AttachmentCommand{Action: "offer", Name: "b.txt", Size: 5})
	if err != nil {
		t.Fatal(err)
	}
	dropSession(b, a.Fingerprint)
	b.expect(t, "ended", func(e Event) bool {
		return e.Kind == KindFile && e.Outgoing != nil && e.Outgoing.ID == pending && e.Outgoing.State == "ended"
	})
	var got []byte
	for len(got) < len(body) {
		_, data, err := b.Attachment(a.Fingerprint, preview.AttachmentCommand{Action: "read", ID: id, Offset: len(got)})
		if err != nil {
			t.Fatal(err)
		}
		got = append(got, data...)
	}
	if !bytes.Equal(got, body) {
		t.Fatal("received bytes differ")
	}
	if _, _, err := b.Attachment(a.Fingerprint, preview.AttachmentCommand{Action: "discard", ID: id}); err != nil {
		t.Fatal(err)
	}
	b.expect(t, "discarded", func(e Event) bool { return e.Kind == KindFile && e.Incoming == nil })
}

// The Kotlin client would show any reaction frame as an added reaction: it
// is never told that one is taken back.
func TestKotlinIsNotToldOfRemovedReactions(t *testing.T) {
	a, b := pair(t)
	const id = "0123456789abcdef0123456789abcdef"
	a.mu.Lock()
	a.peers[b.Fingerprint].engine, a.peers[b.Fingerprint].kotlin = false, true
	a.mu.Unlock()
	if err := a.SendControl(b.Fingerprint, Control{Kind: "unreact", ID: id, Text: "👍"}); err == nil {
		t.Fatal("a removed reaction went to the Kotlin client")
	}
	if err := a.SendControl(b.Fingerprint, Control{Kind: "reaction", ID: id, Text: "👍"}); err != nil {
		t.Fatal(err)
	}
	quiet(t, b, "removal", kind(KindUnreact))
}
