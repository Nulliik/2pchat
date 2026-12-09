package engine

import (
	"archive/zip"
	"bytes"
	"encoding/json"
	"image"
	"image/color"
	"image/png"
	"os"
	"testing"
)

func testSticker(t testing.TB, seed byte) []byte {
	t.Helper()
	img := image.NewNRGBA(image.Rect(0, 0, 64, 64))
	for i := range img.Pix {
		img.Pix[i] = byte(i)*seed | 0x80
	}
	return encodeWebP(img)
}

func pngOf(t testing.TB, width, height int) []byte {
	t.Helper()
	img := image.NewNRGBA(image.Rect(0, 0, width, height))
	for x := range width {
		img.Set(x, x%height, color.NRGBA{200, byte(x), 10, 255})
	}
	var out bytes.Buffer
	if err := png.Encode(&out, img); err != nil {
		t.Fatal(err)
	}
	return out.Bytes()
}

// noClear fails if a stored file contains the text.
func (n *node) noClear(t *testing.T, text string) {
	t.Helper()
	for _, path := range n.storeFiles(t) {
		data, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		if bytes.Contains(data, []byte(text)) {
			t.Fatalf("%q is in the clear", text)
		}
	}
}

func storedName(t *testing.T, raw string) string {
	t.Helper()
	meta, err := parseFile(raw)
	if err != nil {
		t.Fatal(err)
	}
	return meta.FileName
}

func TestEncodePicture(t *testing.T) {
	photo, err := EncodePicture(pngOf(t, 300, 200), FormatPhoto)
	if err != nil || !isJPEG(photo) {
		t.Fatal(err)
	}
	wall, err := EncodePicture(pngOf(t, 1080, 1920), FormatWallpaper)
	if err != nil || len(wall) > wallpaperTarget || !validWallpaper(wall) {
		t.Fatal(err)
	}
	sticker, err := EncodePicture(pngOf(t, 512, 300), FormatSticker)
	if err != nil || !validSticker(sticker) {
		t.Fatal(err)
	}
	for _, bad := range []struct {
		data   []byte
		format string
	}{{pngOf(t, 513, 10), FormatSticker}, {photo, FormatPhoto}, {pngOf(t, 4, 4), "other"}, {nil, FormatPhoto}} {
		if _, err := EncodePicture(bad.data, bad.format); err == nil {
			t.Fatalf("%s accepted", bad.format)
		}
	}
	// A small file that claims a huge picture is refused before decoding.
	huge := pngOf(t, 4, 4)
	copy(huge[16:24], []byte{0, 1, 0, 0, 0, 1, 0, 0})
	if _, err := EncodePicture(huge, FormatPhoto); err == nil {
		t.Fatal("a huge picture was accepted")
	}
}

func TestValidSticker(t *testing.T) {
	good := testSticker(t, 3)
	if !validSticker(good) {
		t.Fatal("a sticker was refused")
	}
	for name, bad := range map[string][]byte{
		"trailer": append(bytes.Clone(good), 0), "cut": good[:len(good)-2], "empty": nil, "png": pngOf(t, 8, 8),
		"wide": encodeWebP(image.NewNRGBA(image.Rect(0, 0, 513, 4))),
	} {
		if validSticker(bad) {
			t.Fatalf("%s accepted", name)
		}
	}
	// Animations: duration, number of frames and their place are limited.
	animation := func(frames int, millis, x byte) []byte {
		chunk := func(kind string, body []byte) []byte {
			return append(append([]byte(kind), byte(len(body)), 0, 0, 0), body...)
		}
		out := append([]byte("WEBP"), chunk("VP8X", []byte{2, 0, 0, 0, 63, 0, 0, 63, 0, 0})...)
		out = append(out, chunk("ANIM", make([]byte, 6))...)
		for range frames {
			out = append(out, chunk("ANMF", []byte{x, 0, 0, 0, 0, 0, 63, 0, 0, 63, 0, 0, millis, 0, 0, 0})...)
		}
		return append([]byte{'R', 'I', 'F', 'F', byte(len(out)), byte(len(out) >> 8), 0, 0}, out...)
	}
	if !validSticker(animation(20, 100, 0)) {
		t.Fatal("an animation was refused")
	}
	for name, bad := range map[string][]byte{
		"long": animation(60, 100, 0), "many": animation(181, 1, 0), "none": animation(0, 0, 0),
		"instant": animation(2, 0, 0), "outside": animation(2, 50, 1),
	} {
		if validSticker(bad) {
			t.Fatalf("%s accepted", name)
		}
	}
}

func FuzzValidSticker(f *testing.F) {
	f.Add(testSticker(f, 5))
	f.Fuzz(func(_ *testing.T, data []byte) { validSticker(data) })
}

type zipEntry struct {
	name string
	data []byte
}

func zipOf(t testing.TB, entries ...zipEntry) []byte {
	t.Helper()
	var out bytes.Buffer
	w := zip.NewWriter(&out)
	for _, entry := range entries {
		f, err := w.Create(entry.name)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := f.Write(entry.data); err != nil {
			t.Fatal(err)
		}
	}
	if err := w.Close(); err != nil {
		t.Fatal(err)
	}
	return out.Bytes()
}

func TestStickerPackTravelsSealed(t *testing.T) {
	a, b := pair(t)
	pack := StickerPack{ID: "My Pack", Title: "Cats", Author: "me"}
	for i := range 3 {
		meta, err := a.StoreSticker(testSticker(t, byte(i+2)))
		if err != nil {
			t.Fatal(err)
		}
		pack.Stickers = append(pack.Stickers, Sticker{ID: string(rune('a' + i)), Emoji: "😀", Meta: meta})
	}
	raw, err := a.ExportStickerPack(pack, fileMsg)
	if err != nil {
		t.Fatal(err)
	}
	if name := storedName(t, raw); name != "2pstickerpack_my_pack.2psticker" {
		t.Fatal(name)
	}
	if err := a.SendFile(b.Fingerprint, raw); err != nil {
		t.Fatal(err)
	}
	offer := b.expect(t, "offer", kind(KindFileOffer))
	if err := b.AcceptFile(a.Fingerprint, offer.Text); err != nil {
		t.Fatal(err)
	}
	b.expect(t, "done", kind(KindFileDone))
	got, err := b.ImportStickerPack(StoredFile{a.Fingerprint, false, offer.Text})
	if err != nil || got.ID != "my_pack" || got.Title != "Cats" || len(got.Stickers) != 3 {
		t.Fatalf("%v %+v", err, got)
	}
	for i, s := range got.Stickers {
		data, err := b.ReadSticker(StoredFile{b.Fingerprint, true, s.Meta})
		if err != nil || !bytes.Equal(data, testSticker(t, byte(i+2))) || s.Emoji != "😀" {
			t.Fatal(err)
		}
	}
	a.noClear(t, "WEBP")
	b.noClear(t, "WEBP")
	// A sticker message carries the name both clients know.
	one, err := b.SendableSticker(StoredFile{b.Fingerprint, true, got.Stickers[0].Meta}, got.ID, got.Stickers[0].ID, got.Stickers[0].Emoji, fileMsg)
	if err != nil || storedName(t, one) != "2psticker_my_pack--a.webp" {
		t.Fatal(err)
	}
	b.DeleteStickers(got.Stickers)
	if _, err := b.ReadSticker(StoredFile{b.Fingerprint, true, got.Stickers[0].Meta}); err == nil {
		t.Fatal("a deleted sticker is readable")
	}
}

func TestBadStickerPacksAreRefused(t *testing.T) {
	e := startNode(t, newSeed(t), t.TempDir())
	good := testSticker(t, 3)
	manifest := func(edit func(m map[string]any)) zipEntry {
		m := map[string]any{"format": 1, "pack_id": "p", "title": "T", "author": "A",
			"stickers": []any{map[string]any{"sticker_id": "s", "emoji": "x", "file": "s.webp"}}}
		if edit != nil {
			edit(m)
		}
		raw, _ := json.Marshal(m)
		return zipEntry{"pack.json", raw}
	}
	if _, err := e.importPack(zipOf(t, manifest(nil), zipEntry{"s.webp", good})); err != nil {
		t.Fatal(err)
	}
	stored := len(e.storeFiles(t))
	two := func(m map[string]any) {
		s := m["stickers"].([]any)[0]
		m["stickers"] = []any{s, s}
	}
	for name, archive := range map[string][]byte{
		"no manifest": zipOf(t, zipEntry{"s.webp", good}),
		"path":        zipOf(t, manifest(nil), zipEntry{"s.webp", good}, zipEntry{"../x.webp", good}),
		"backslash":   zipOf(t, manifest(nil), zipEntry{"s.webp", good}, zipEntry{"..\\x.webp", good}),
		"other file":  zipOf(t, manifest(nil), zipEntry{"s.webp", good}, zipEntry{"x.exe", good}),
		"twice":       zipOf(t, manifest(nil), zipEntry{"s.webp", good}, zipEntry{"s.webp", good}),
		"missing":     zipOf(t, manifest(nil)),
		"not WebP":    zipOf(t, manifest(nil), zipEntry{"s.webp", pngOf(t, 9, 9)}),
		"bomb":        zipOf(t, manifest(nil), zipEntry{"s.webp", make([]byte, 8<<20)}),
		"same ID":     zipOf(t, manifest(two), zipEntry{"s.webp", good}),
		"bad hash": zipOf(t, manifest(func(m map[string]any) { m["stickers"].([]any)[0].(map[string]any)["sha256"] = "00" }),
			zipEntry{"s.webp", good}),
		"no title":   zipOf(t, manifest(func(m map[string]any) { m["title"] = " \u202e" }), zipEntry{"s.webp", good}),
		"new format": zipOf(t, manifest(func(m map[string]any) { m["format"] = 2 }), zipEntry{"s.webp", good}),
		"no archive": []byte("PK"),
	} {
		if _, err := e.importPack(archive); err == nil {
			t.Fatalf("%s accepted", name)
		}
	}
	if got := len(e.storeFiles(t)); got != stored {
		t.Fatalf("%d files remain of refused packs", got-stored)
	}
}

func FuzzOpenPack(f *testing.F) {
	f.Add(zipOf(f, zipEntry{"pack.json", []byte(`{"format":1,"title":"t","author":"a","stickers":[{"file":"s.webp"}]}`)},
		zipEntry{"s.webp", testSticker(f, 3)}))
	f.Fuzz(func(t *testing.T, data []byte) {
		pack, files, err := openPack(data)
		if err == nil && (len(pack.Stickers) != len(files) || len(files) > maxPackStickers) {
			t.Fatal("inconsistent pack")
		}
	})
}

func TestStickerPackRequest(t *testing.T) {
	a, b := pair(t)
	for range 3 { // the next ones come too soon
		if err := a.AskStickerPack(b.Fingerprint, "My/Pack"); err != nil {
			t.Fatal(err)
		}
	}
	if err := a.SendMessage(b.Fingerprint, Message{ID: fileMsg, Text: "after"}); err != nil {
		t.Fatal(err)
	}
	seen := 0
	b.expect(t, "after", func(e Event) bool {
		if e.Kind == KindStickerPack {
			seen++
			if e.ID != "my_pack" || e.Peer != a.Fingerprint {
				t.Fatalf("%+v", e)
			}
		}
		return e.Kind == KindMessage
	})
	if seen != 1 {
		t.Fatalf("%d requests", seen)
	}
	if err := a.AskStickerPack(a.Fingerprint, "x"); err == nil {
		t.Fatal("asked a stranger")
	}
}

func TestWallpaperReachesContact(t *testing.T) {
	a, b := pair(t)
	picture, err := EncodePicture(pngOf(t, 1080, 1920), FormatWallpaper)
	if err != nil {
		t.Fatal(err)
	}
	raw, err := a.PrepareData(picture, "wallpaper", fileMsg)
	if err != nil {
		t.Fatal(err)
	}
	if err := a.SendWallpaper(b.Fingerprint, raw, 200, true); err != nil {
		t.Fatal(err)
	}
	event := b.expect(t, "wallpaper", kind(KindWallpaper))
	got, err := b.ReadFile(StoredFile{a.Fingerprint, true, event.Text})
	if err != nil || !bytes.Equal(got, picture) || event.Done != maxWallpaperDim || !event.Own {
		t.Fatalf("%v %d %v", err, event.Done, event.Own)
	}
	b.noClear(t, string(picture[:24])) // three bytes come up by chance
	if err := a.SendWallpaper(b.Fingerprint, "", 0, false); err != nil {
		t.Fatal(err)
	}
	if event := b.expect(t, "removal", kind(KindWallpaper)); event.Text != "" {
		t.Fatal("not removed")
	}
	// Other files, strange frames and floods are refused.
	text, err := a.PrepareData([]byte("not a picture"), "x", fileMsg)
	if err != nil || a.SendWallpaper(b.Fingerprint, text, 0, false) == nil {
		t.Fatal("a text was sent as a wallpaper")
	}
	raws := a.sessionOf(b.Fingerprint)
	for _, data := range []any{"!!", "dGV4dA==", 5, nil} {
		raws.raw(t, map[string]any{"type": typeWallpaper, "wallpaper_data": data, "dimming": "x"})
	}
	for range maxWallpaperFrames + 4 {
		raws.raw(t, map[string]any{"type": typeWallpaper, "wallpaper_data": ""})
	}
	if err := a.SendMessage(b.Fingerprint, Message{ID: fileMsg, Text: "after"}); err != nil {
		t.Fatal(err)
	}
	seen := 0
	b.expect(t, "after", func(e Event) bool {
		if e.Kind == KindWallpaper {
			seen++
		}
		return e.Kind == KindMessage
	})
	if seen != maxWallpaperFrames-6 {
		t.Fatalf("%d accepted", seen)
	}
}

func TestWallpaperNeedsContact(t *testing.T) {
	a, b := pair(t)
	b.mu.Lock()
	b.peers[a.Fingerprint].contact = false
	b.mu.Unlock()
	raw := a.sessionOf(b.Fingerprint)
	raw.raw(t, map[string]any{"type": typeWallpaper, "wallpaper_data": ""})
	raw.raw(t, map[string]any{"type": typeStickerPackRequest, "pack_id": "x"})
	if err := a.SendMessage(b.Fingerprint, Message{ID: fileMsg, Text: "after"}); err != nil {
		t.Fatal(err)
	}
	b.expect(t, "after", func(e Event) bool {
		if e.Kind == KindWallpaper || e.Kind == KindStickerPack {
			t.Fatal("accepted from a stranger")
		}
		return e.Kind == KindMessage
	})
}
