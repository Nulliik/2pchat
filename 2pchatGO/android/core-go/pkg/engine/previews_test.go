package engine

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"image"
	"image/color"
	"image/png"
	"math/rand/v2"
	"os"
	"strings"
	"testing"
)

// noisePNG is a picture that compresses badly, so its preview is large.
func noisePNG(t *testing.T, width, height int) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, width, height))
	random := rand.New(rand.NewPCG(1, 2))
	for y := range height {
		for x := range width {
			img.Set(x, y, color.RGBA{uint8(random.IntN(256)), uint8(random.IntN(256)), uint8(random.IntN(256)), 255})
		}
	}
	var out bytes.Buffer
	if err := png.Encode(&out, img); err != nil {
		t.Fatal(err)
	}
	return out.Bytes()
}

func makePreview(t *testing.T, width, height int) []byte {
	t.Helper()
	data, err := EncodePicture(noisePNG(t, width, height), FormatPreview)
	if err != nil {
		t.Fatal(err)
	}
	return data
}

func TestPreviewTravelsBesideTheOffer(t *testing.T) {
	a, b := pair(t)
	src, _ := writeFile(t, 5000)
	raw, err := a.PrepareFile(src, "clip.mp4", fileMsg)
	if err != nil {
		t.Fatal(err)
	}
	preview := makePreview(t, maxPreviewSide, 200)
	// With the preview inside, the metadata would be longer than receivers take.
	if len(raw)+base64.StdEncoding.EncodedLen(len(preview)) <= maxFileMeta {
		t.Fatalf("preview of %d bytes is too small to tell", len(preview))
	}
	if _, err := EncodePicture(noisePNG(t, maxPreviewSide+1, 10), FormatPreview); err == nil {
		t.Fatal("a preview larger than the limit was made")
	}
	for name, bad := range map[string][]byte{
		"png":   noisePNG(t, 10, 10),
		"bytes": []byte("\xff\xd8\xffnot a picture"),
		"empty": nil,
	} {
		if err := a.SetFilePreview(raw, bad); err == nil {
			t.Fatalf("%s accepted as a preview", name)
		}
	}
	if err := a.SetFilePreview(raw, preview); err != nil {
		t.Fatal(err)
	}
	out := StoredFile{b.Fingerprint, true, raw}
	if got, err := a.FilePreview(out); err != nil || !bytes.Equal(got, preview) {
		t.Fatalf("own preview: %v", err)
	}

	if err := a.SendFile(b.Fingerprint, raw); err != nil {
		t.Fatal(err)
	}
	offer := b.expect(t, "offer", fileEvent(KindFileOffer, "consent"))
	if strings.Contains(offer.Text, previewField) || len(offer.Text) > maxFileMeta {
		t.Fatalf("the preview is in the metadata: %d bytes", len(offer.Text))
	}
	in := StoredFile{a.Fingerprint, false, offer.Text}
	if got, err := b.FilePreview(in); err != nil || !bytes.Equal(got, preview) {
		t.Fatalf("received preview: %v", err)
	}
	// Sealed on the disk.
	for _, path := range b.storeFiles(t) {
		data, _ := os.ReadFile(path)
		if bytes.Contains(data, preview[:64]) {
			t.Fatalf("%s holds the preview in the clear", path)
		}
	}
	// Another contact's store or another message has none.
	if _, err := b.FilePreview(StoredFile{b.Fingerprint, false, offer.Text}); err == nil {
		t.Fatal("the preview of another peer was found")
	}

	// A forwarded copy keeps it under its own key.
	const id = "fedcba9876543210fedcba9876543210"
	copied, err := a.ForwardFile(out, "clip.mp4", id)
	if err != nil {
		t.Fatal(err)
	}
	if got, err := a.FilePreview(StoredFile{b.Fingerprint, true, copied}); err != nil || !bytes.Equal(got, preview) {
		t.Fatalf("forwarded preview: %v", err)
	}

	if err := b.DeleteFile(in); err != nil || len(b.storeFiles(t)) != 0 {
		t.Fatalf("store remains: %v %v", err, b.storeFiles(t))
	}
	if err := a.DeleteFile(out); err != nil {
		t.Fatal(err)
	}
	if _, err := a.FilePreview(out); err == nil {
		t.Fatal("the preview outlived its file")
	}
}

func TestWrongPreviewIsDroppedAndTheFileStillOffered(t *testing.T) {
	a, b := pair(t)
	src, _ := writeFile(t, 2000)
	raw, err := a.PrepareFile(src, "x.jpg", fileMsg)
	if err != nil {
		t.Fatal(err)
	}
	var fields map[string]any
	if err := json.Unmarshal([]byte(raw), &fields); err != nil {
		t.Fatal(err)
	}
	fields["consent"] = true
	big := makePreview(t, maxPreviewSide, maxPreviewSide)
	toB := a.sessionOf(b.Fingerprint)
	for i, bad := range []any{
		"not base64!",
		base64.StdEncoding.EncodeToString(noisePNG(t, 8, 8)),
		strings.Repeat("A", base64.StdEncoding.EncodedLen(maxPreview)+4),
		base64.StdEncoding.EncodeToString(append(bytes.Clone(big), make([]byte, maxPreview)...)),
		42.0,
	} {
		frame := copyFields(fields)
		id := strings.Repeat("0", 31) + string(rune('1'+i))
		frame["id"], frame["message_id"], frame[previewField] = id, id, bad
		toB.raw(t, frame)
		offer := b.expect(t, "offer", fileEvent(KindFileOffer, "consent"))
		if offer.ID != id {
			t.Fatalf("offer %+v", offer)
		}
		if _, err := b.FilePreview(StoredFile{a.Fingerprint, false, offer.Text}); err == nil {
			t.Fatalf("wrong preview %d was kept", i)
		}
	}
	if found := b.storeFiles(t); len(found) != 0 {
		t.Fatalf("stored: %v", found)
	}
}

func TestStrangerOfferStoresNoPreview(t *testing.T) {
	a, b := pair(t)
	src, _ := writeFile(t, 2000)
	raw, err := a.PrepareFile(src, "x.jpg", fileMsg)
	if err != nil {
		t.Fatal(err)
	}
	if err := a.SetFilePreview(raw, makePreview(t, 40, 40)); err != nil {
		t.Fatal(err)
	}
	b.mu.Lock()
	b.peers[a.Fingerprint].contact = false
	b.mu.Unlock()
	if err := a.SendFile(b.Fingerprint, raw); err != nil {
		t.Fatal(err)
	}
	quiet(t, b, "offer", fileEvent(KindFileOffer, ""))
	if found := b.storeFiles(t); len(found) != 0 {
		t.Fatalf("stored: %v", found)
	}
}

func TestOneTimeFileHasNoPreview(t *testing.T) {
	a, b := pair(t)
	src, _ := writeFile(t, 2000)
	raw, err := a.PrepareLabeledFile(src, FileLabel{Name: "photo.jpg", OneTime: true}, fileMsg)
	if err != nil {
		t.Fatal(err)
	}
	preview := makePreview(t, 40, 40)
	if err := a.SetFilePreview(raw, preview); err == nil {
		t.Fatal("one-time preview was stored")
	}
	out := StoredFile{b.Fingerprint, true, raw}
	if _, err := a.FilePreview(out); err == nil {
		t.Fatal("one-time file exposed a local preview")
	}
	if err := a.SendFile(b.Fingerprint, raw); err != nil {
		t.Fatal(err)
	}
	offer := b.expect(t, "offer", fileEvent(KindFileOffer, "consent"))
	if strings.Contains(offer.Text, previewField) {
		t.Fatal("one-time offer included a preview")
	}
	in := StoredFile{a.Fingerprint, false, offer.Text}
	if _, err := b.FilePreview(in); err == nil {
		t.Fatal("one-time received file exposed a local preview")
	}
	if _, err := b.ReadFile(in); err == nil {
		t.Fatal("ordinary file read exposed a one-time attachment")
	}
	if _, err := b.OpenMedia(in); err == nil {
		t.Fatal("ordinary media open exposed a one-time attachment")
	}
	if err := b.AcceptFile(a.Fingerprint, offer.Text); err != nil {
		t.Fatal(err)
	}
	b.expect(t, "done", fileEvent(KindFileDone, "in"))
	if _, err := b.ReadOneTimeFile(in); err != nil {
		t.Fatalf("one-time content should remain readable before viewing: %v", err)
	}
	media, err := b.OpenOneTimeMedia(in)
	if err != nil {
		t.Fatalf("one-time viewer could not open the file: %v", err)
	}
	media.Close()
}
