package engine

import (
	"testing"
	"time"

	"twopchat/core/pkg/transport"
)

func (n *node) traffic(kind string) Traffic {
	for _, t := range n.Traffic() {
		if t.Kind == kind && t.Route == Direct {
			return t
		}
	}
	return Traffic{}
}

func TestTrafficIsCountedByPurpose(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir())
	befriend(t, a, b)
	waitBothOnline(t, a, b)
	if a.traffic(TrafficService).Sent == 0 || a.traffic(TrafficService).Received == 0 {
		t.Fatalf("the handshake is not counted: %+v", a.Traffic())
	}
	text := "0123456789"
	if err := a.SendMessage(b.Fingerprint, Message{ID: fileMsg, Text: text}); err != nil {
		t.Fatal(err)
	}
	b.expect(t, "message", func(e Event) bool { return e.Kind == KindMessage })
	sent, got := a.traffic(TrafficMessages), b.traffic(TrafficMessages)
	if sent.SentItems != 1 || sent.Sent < int64(len(text)) || sent.Received != 0 ||
		got.ReceivedItems != 1 || got.Received < int64(len(text)) || got.Sent != 0 {
		t.Fatalf("sent %+v, got %+v", sent, got)
	}

	path, body := writeFile(t, 700001)
	raw, err := a.PrepareFile(path, "film.mp4", "bb"+fileMsg[2:])
	if err != nil {
		t.Fatal(err)
	}
	if err := a.SendFile(b.Fingerprint, raw); err != nil {
		t.Fatal(err)
	}
	offer := b.expect(t, "offer", func(e Event) bool { return e.Kind == KindFileOffer })
	if err := b.AcceptFile(a.Fingerprint, offer.Text); err != nil {
		t.Fatal(err)
	}
	b.expect(t, "done", func(e Event) bool { return e.Kind == KindFileDone })
	size := int64(len(body))
	for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(10 * time.Millisecond) {
		sent, got = a.traffic(TrafficVideos), b.traffic(TrafficVideos)
		if sent.SentItems == 1 && got.ReceivedItems == 1 {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("sent %+v, got %+v", sent, got)
		}
	}
	if sent.Sent < size || sent.Sent > size+1000 || got.Received != sent.Sent {
		t.Fatalf("sent %+v, got %+v", sent, got)
	}
	// Encryption and receipts cost little beside the content.
	if service := a.traffic(TrafficService).Sent; service <= 0 || service > size/5 {
		t.Fatalf("service %d", service)
	}
}

func TestTrafficKindFollowsTheName(t *testing.T) {
	for name, want := range map[string]string{
		"a.JPG": TrafficPhotos, "b.gif": TrafficGIFs, "c.mp4": TrafficVideos, "voice_17.m4a": TrafficVoice,
		"song.m4a": TrafficFiles, "2psticker_a--b.webp": TrafficStickers, "2pstickerpack_x.2psticker": TrafficStickers,
		"noext": TrafficFiles, "": TrafficFiles,
	} {
		if got := trafficKind(fileRef{FileMetadata: &transport.FileMetadata{FileName: name}}); got != want {
			t.Errorf("%q: %s", name, got)
		}
	}
}
