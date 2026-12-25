package engine

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"testing"
	"time"

	"twopchat/core/pkg/crypto"
	"twopchat/core/pkg/protocol"
	"twopchat/core/pkg/session"
)

// kotlinPeer is the network core that the Kotlin client ships: session.Manager
// with JSON payloads, as NativeBridge passes them.
type kotlinPeer struct {
	*session.Manager
	fingerprint string
	port        int
	dir         string
	received    chan map[string]any
	id          *crypto.IdentityKeyPair
}

// startKotlin starts one with a name, or with the given capabilities only.
func startKotlin(t *testing.T, profile ...protocol.Declaration) *kotlinPeer {
	t.Helper()
	id, err := crypto.GenerateIdentityKeyPair()
	if err != nil {
		t.Fatal(err)
	}
	priv, pub, err := crypto.GenerateX25519Keypair()
	if err != nil {
		t.Fatal(err)
	}
	k := &kotlinPeer{id: id, fingerprint: id.Fingerprint(), dir: t.TempDir(), received: make(chan map[string]any, 256)}
	k.Manager = session.NewManager(id, priv, pub, "127.0.0.1:9050", false, session.EventCallbacks{
		OnMessageReceived: func(_ string, payload []byte, _ string) {
			var fields map[string]any
			if json.Unmarshal(payload, &fields) == nil {
				k.received <- fields
			}
		},
	}, profile...)
	t.Cleanup(func() { _ = k.Close() })
	if len(profile) == 0 {
		k.SetNickname("Kotlin")
	}
	k.SetStorageDir(k.dir)
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	k.port = l.Addr().(*net.TCPAddr).Port
	_ = l.Close()
	if err := k.StartListener(k.port); err != nil {
		t.Fatal(err)
	}
	return k
}

func (k *kotlinPeer) expect(t *testing.T, what string, match func(map[string]any) bool) map[string]any {
	t.Helper()
	deadline := time.After(10 * time.Second)
	for {
		select {
		case fields := <-k.received:
			if match(fields) {
				return fields
			}
		case <-deadline:
			t.Fatalf("Kotlin core: no %s", what)
		}
	}
}

func typed(kind string) func(map[string]any) bool {
	return func(f map[string]any) bool { return f["type"] == kind }
}

func (k *kotlinPeer) send(t *testing.T, peer string, fields map[string]any) {
	t.Helper()
	raw, err := json.Marshal(fields)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := k.SendMessage(peer, string(raw)); err != nil {
		t.Fatal(err)
	}
}

func TestExchangeWithKotlinCore(t *testing.T) {
	for _, engineDials := range []bool{true, false} {
		k := startKotlin(t)
		e := startNode(t, newSeed(t), t.TempDir())
		if err := e.SetContacts([]Contact{{Fingerprint: k.fingerprint, Route: Direct}}); err != nil {
			t.Fatal(err)
		}
		if err := e.SetLocalEndpoints([]string{"10.1.2.3:4567"}); err != nil {
			t.Fatal(err)
		}
		if engineDials {
			endpoint := net.JoinHostPort("127.0.0.1", strconv.Itoa(k.port))
			if err := e.Connect(context.Background(), k.fingerprint, Direct, endpoint); err != nil {
				t.Fatal(err)
			}
		} else if _, err := k.ConnectPeer(e.endpoint(), e.Fingerprint); err != nil {
			t.Fatal(err)
		}
		e.expect(t, "online", presence(k.fingerprint, StateOnline))

		// Addresses, typing and text in both directions.
		update := k.expect(t, "endpoint_update", typed("endpoint_update"))
		if routes, _ := update["routes"].([]any); len(routes) != 1 || routes[0] != "10.1.2.3:4567" {
			t.Fatalf("addresses %v", update)
		}
		k.send(t, e.Fingerprint, map[string]any{"type": "endpoint_update", "routes": []string{"10.9.9.9:50001"}})
		e.expect(t, "address", func(ev Event) bool {
			return ev.Kind == KindEndpoint && len(ev.Endpoints) > 0 && ev.Endpoints[len(ev.Endpoints)-1] == "10.9.9.9:50001"
		})
		k.send(t, e.Fingerprint, map[string]any{"type": "typing_state", "is_typing": true})
		e.expect(t, "typing", func(ev Event) bool { return ev.Kind == KindTyping && ev.Typing })
		const uuid = "6f1c2d3e-4b5a-6789-8abc-def012345678"
		k.send(t, e.Fingerprint, map[string]any{"type": "reply", "message_id": uuid, "text": "from Kotlin", "reply_to_id": "q", "reply_to_text": "quoted"})
		if got := e.expect(t, "reply", kind(KindMessage)); got.ID != uuid || got.Text != "from Kotlin" || got.ReplyText != "quoted" {
			t.Fatalf("reply %+v", got)
		}
		if err := e.SendReceipt(k.fingerprint, uuid); err != nil {
			t.Fatal(err)
		}
		if got := k.expect(t, "receipt", typed("delivery_receipt")); got["message_id"] != uuid {
			t.Fatalf("receipt %v", got)
		}
		if err := e.SendMessage(k.fingerprint, Message{ID: fileMsg, Text: "from Flutter"}); err != nil {
			t.Fatal(err)
		}
		if got := k.expect(t, "text", typed("text")); got["message_id"] != fileMsg || got["text"] != "from Flutter" {
			t.Fatalf("text %v", got)
		}
		k.send(t, e.Fingerprint, map[string]any{"type": "delivery_receipt", "message_id": fileMsg, "control_id": "delivery:" + fileMsg})
		e.expect(t, "Kotlin receipt", func(ev Event) bool { return ev.Kind == KindReceipt && ev.ID == fileMsg })
		k.send(t, e.Fingerprint, map[string]any{"type": "edit_message", "message_id": uuid, "text": "edited", "control_id": "edit:" + uuid})
		e.expect(t, "edit", func(ev Event) bool { return ev.Kind == KindEdit && ev.Text == "edited" && ev.Control == "edit:"+uuid })
		if err := e.SendControl(k.fingerprint, Control{Kind: "ack", Control: "edit:" + uuid}); err != nil {
			t.Fatal(err)
		}
		k.expect(t, "edit_ack", func(f map[string]any) bool { return f["type"] == "edit_ack" && f["control_id"] == "edit:"+uuid })

		// Files in both directions.
		src, body := writeFile(t, 700_000)
		if _, err := k.SendFile(e.Fingerprint, src, "file-from-kotlin", "photo.jpg", "", "", "", -1, 0); err != nil {
			t.Fatal(err)
		}
		offer := e.expect(t, "Kotlin file", fileEvent(KindFileOffer, "auto"))
		e.expect(t, "Kotlin file complete", fileEvent(KindFileDone, "in"))
		if !bytes.Equal(e.export(t, StoredFile{k.fingerprint, false, offer.Text}), body) {
			t.Fatal("file from the Kotlin core differs")
		}
		deadline := time.Now().Add(5 * time.Second)
		for {
			if _, _, kotlin := e.onlineSession(k.fingerprint); kotlin {
				break
			}
			if time.Now().After(deadline) {
				t.Fatal("the Kotlin core was not recognized")
			}
			time.Sleep(10 * time.Millisecond)
		}
		out, sent := writeFile(t, 600_001)
		raw, err := e.PrepareFile(out, "doc.bin", "ffffffffffffffffffffffffffffffff")
		if err != nil {
			t.Fatal(err)
		}
		if err := e.SendFile(k.fingerprint, raw); err != nil {
			t.Fatal(err)
		}
		done := k.expect(t, "file", typed("file"))
		path, _ := done["file_path"].(string)
		got, err := os.ReadFile(path)
		if err != nil || !bytes.Equal(got, sent) || filepath.Base(path) != "doc.bin" {
			t.Fatalf("file at the Kotlin core: %v %v", done, err)
		}
		e.expect(t, "sent", fileEvent(KindFileDone, "out"))
	}
}

func TestWallpaperAndStickersWithKotlinCore(t *testing.T) {
	k := startKotlin(t)
	e := startNode(t, newSeed(t), t.TempDir())
	if err := e.SetContacts([]Contact{{Fingerprint: k.fingerprint, Route: Direct}}); err != nil {
		t.Fatal(err)
	}
	endpoint := net.JoinHostPort("127.0.0.1", strconv.Itoa(k.port))
	if err := e.Connect(context.Background(), k.fingerprint, Direct, endpoint); err != nil {
		t.Fatal(err)
	}
	e.expect(t, "online", presence(k.fingerprint, StateOnline))

	picture, err := EncodePicture(pngOf(t, 1080, 1920), FormatWallpaper)
	if err != nil {
		t.Fatal(err)
	}
	raw, err := e.PrepareData(picture, "wallpaper", fileMsg)
	if err != nil {
		t.Fatal(err)
	}
	if err := e.SendWallpaper(k.fingerprint, raw, 40, true); err != nil {
		t.Fatal(err)
	}
	got := k.expect(t, "wallpaper", typed("direct_wallpaper_update"))
	encoded := base64.StdEncoding.EncodeToString(picture)
	if got["wallpaper_data"] != encoded || got["dimming"] != 40.0 || got["is_blur"] != true {
		t.Fatal("wallpaper changed on the way")
	}
	// A frame as large as the Kotlin client makes them.
	big := append(bytes.Clone(picture), make([]byte, 900<<10)...)
	k.send(t, e.Fingerprint, map[string]any{"type": "direct_wallpaper_update",
		"wallpaper_data": base64.StdEncoding.EncodeToString(big), "dimming": 25, "is_blur": false})
	event := e.expect(t, "wallpaper", kind(KindWallpaper))
	if data, err := e.ReadFile(StoredFile{e.Fingerprint, true, event.Text}); err != nil || !bytes.Equal(data, picture) || event.Done != 25 {
		t.Fatalf("%v %d", err, event.Done)
	}

	k.send(t, e.Fingerprint, map[string]any{"type": "sticker_pack_request", "pack_id": "cats"})
	if event := e.expect(t, "request", kind(KindStickerPack)); event.ID != "cats" {
		t.Fatal(event.ID)
	}
	if err := e.AskStickerPack(k.fingerprint, "dogs"); err != nil {
		t.Fatal(err)
	}
	if got := k.expect(t, "request", typed("sticker_pack_request")); got["pack_id"] != "dogs" {
		t.Fatal(got)
	}
}
