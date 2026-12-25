package preview

import (
	"bytes"
	"encoding/base64"
	"errors"
	"fmt"
	"testing"
	"time"
)

func TestAttachmentRequiresAcceptanceAndConfirmsAllBytes(t *testing.T) {
	sender, recipient := pairedPreview(t, Direct)
	if err := sender.Dial(fmt.Sprintf("127.0.0.1:%d", recipient.Port), ""); err != nil {
		t.Fatal(err)
	}
	file := bytes.Repeat([]byte("attachment test\n"), 3000)
	id, _, err := sender.Attachment(AttachmentCommand{Action: "offer", Name: "example.txt", Size: len(file)})
	if err != nil {
		t.Fatal(err)
	}
	offer := awaitAttachment(t, recipient, false, attachmentOffer)
	if offer.ID != id || offer.Name != "example.txt" || offer.Size != len(file) {
		t.Fatalf("unexpected offer: %#v", offer)
	}
	block := AttachmentCommand{Action: "chunk", ID: id, Data: file[:attachmentChunk]}
	if _, _, err := sender.Attachment(block); !errors.Is(err, ErrAttachment) {
		t.Fatalf("unexpected send before consent: %v", err)
	}
	if _, _, err := recipient.Attachment(AttachmentCommand{Action: "read", ID: id}); !errors.Is(err, ErrAttachment) {
		t.Fatalf("unexpected read before consent: %v", err)
	}
	mustAttachment(t, recipient, AttachmentCommand{Action: "accept", ID: id})
	awaitAttachment(t, sender, true, attachmentActive)
	mustAttachment(t, sender, block)
	block.Offset, block.Data = attachmentChunk, file[attachmentChunk:]
	mustAttachment(t, sender, block)
	awaitAttachment(t, recipient, false, attachmentReady)
	awaitAttachment(t, sender, true, attachmentDone)
	first := mustAttachment(t, recipient, AttachmentCommand{Action: "read", ID: id})
	last := mustAttachment(t, recipient, AttachmentCommand{Action: "read", ID: id, Offset: attachmentChunk})
	if !bytes.Equal(append(first, last...), file) {
		t.Fatal("recipient bytes differ from source")
	}
	mustAttachment(t, recipient, AttachmentCommand{Action: "discard", ID: id})
	if recipient.Poll().IncomingFile != nil {
		t.Fatal("discarded file is still in the inbox")
	}
}

func TestAttachmentRejectsUnsafeInputAndDropsPartialBytes(t *testing.T) {
	const id = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	const other = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
	var state attachmentState
	offer := attachmentFrame("offer", id)
	offer["attachment_name"], offer["attachment_size"] = "../example.txt", float64(1)
	state.apply(offer)
	offer["attachment_name"], offer["attachment_size"] = "example.txt", float64(maxAttachmentBytes+1)
	state.apply(offer)
	if state.in.ID != "" {
		t.Fatal("accepted an unsafe name or size")
	}
	offer["attachment_size"] = float64(attachmentChunk + 1)
	state.apply(offer)
	chunk := attachmentFrame("chunk", id)
	chunk["attachment_offset"] = float64(0)
	chunk["attachment_data"] = base64.StdEncoding.EncodeToString(bytes.Repeat([]byte{1}, attachmentChunk))
	state.apply(chunk)
	if state.in.data != nil {
		t.Fatal("allocated data before consent")
	}
	if _, _, err := state.prepare(AttachmentCommand{Action: "accept", ID: id}); err != nil {
		t.Fatal(err)
	}
	chunk["attachment_offset"] = float64(1)
	state.apply(chunk)
	chunk["attachment_offset"], chunk["attachment_id"] = float64(0), other
	state.apply(chunk)
	if state.in.Transferred != 0 {
		t.Fatal("accepted an unexpected offset or transfer")
	}
	chunk["attachment_id"] = id
	if receipt := state.apply(chunk); receipt != nil || state.in.Transferred != attachmentChunk {
		t.Fatal("sent a receipt for an incomplete file")
	}
	state.apply(attachmentFrame("cancel", id))
	if state.in.data != nil || state.in.State != attachmentEnded {
		t.Fatal("cancellation retained partial data")
	}
}

func TestAttachmentCannotConfirmBeforeSendingEveryBlock(t *testing.T) {
	var state attachmentState
	_, id, err := state.prepare(AttachmentCommand{Action: "offer", Name: "example.txt", Size: 4})
	if err != nil {
		t.Fatal(err)
	}
	state.apply(attachmentFrame("accept", id))
	state.apply(attachmentFrame("receipt", id))
	if state.out.State != attachmentActive {
		t.Fatal("receipt completed an unsent file")
	}
	state.expire(false)
	if state.out.State != attachmentEnded {
		t.Fatal("offline transfer remains active")
	}
}

func TestAttachmentFromPreviousSessionBecomesUnavailableOnReconnect(t *testing.T) {
	seed := bytes.Repeat([]byte{0x51}, 32)
	openPeer := func() *Node {
		peer, err := OpenWithSeed(Direct, seed)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(peer.Close)
		return peer
	}
	sender := openPeer()
	recipient, err := Open(Direct)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(recipient.Close)
	if err := recipient.Pin(sender.Fingerprint); err != nil {
		t.Fatal(err)
	}
	connect := func(peer *Node) {
		if err := peer.Pin(recipient.Fingerprint); err != nil {
			t.Fatal(err)
		}
		if err := recipient.Dial(fmt.Sprintf("127.0.0.1:%d", peer.Port), ""); err != nil {
			t.Fatal(err)
		}
		waitOnline(t, recipient)
		waitOnline(t, peer)
	}
	connect(sender)
	id, _, err := sender.Attachment(AttachmentCommand{Action: "offer", Name: "example.txt", Size: 1})
	if err != nil {
		t.Fatal(err)
	}
	awaitAttachment(t, recipient, false, attachmentOffer)
	mustAttachment(t, recipient, AttachmentCommand{Action: "accept", ID: id})
	awaitAttachment(t, sender, true, attachmentActive)
	mustAttachment(t, sender, AttachmentCommand{Action: "chunk", ID: id, Data: []byte{'x'}})
	awaitAttachment(t, recipient, false, attachmentReady)
	awaitAttachment(t, sender, true, attachmentDone)
	sender.Close()
	for deadline := time.Now().Add(3 * time.Second); recipient.Poll().Online; time.Sleep(10 * time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatal("previous session did not close")
		}
	}
	connect(openPeer())
	if _, _, err := recipient.Attachment(AttachmentCommand{Action: "read", ID: id}); !errors.Is(err, ErrAttachment) {
		t.Fatalf("attachment survived session replacement: %v", err)
	}
}

func mustAttachment(t *testing.T, node *Node, cmd AttachmentCommand) []byte {
	t.Helper()
	_, data, err := node.Attachment(cmd)
	if err != nil {
		t.Fatalf("%s: %v", cmd.Action, err)
	}
	return data
}

func awaitAttachment(t *testing.T, node *Node, sent bool, want string) *AttachmentStatus {
	t.Helper()
	var file *AttachmentStatus
	for deadline := time.Now().Add(3 * time.Second); time.Now().Before(deadline); time.Sleep(10 * time.Millisecond) {
		status := node.Poll()
		if len(status.Messages) != 0 || len(status.Delivery) != 0 {
			t.Fatal("attachment appeared as a text message")
		}
		file = status.IncomingFile
		if sent {
			file = status.OutgoingFile
		}
		if file != nil && file.State == want {
			return file
		}
	}
	t.Fatalf("state did not reach %s: %#v", want, file)
	return nil
}
