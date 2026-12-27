package engine

import (
	"bytes"
	"encoding/binary"
	"hash/crc32"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"os"
	"path/filepath"
	"testing"
)

func testImage() image.Image {
	img := image.NewRGBA(image.Rect(0, 0, 64, 48))
	for x := range 64 {
		for y := range 48 {
			img.Set(x, y, color.RGBA{uint8(x * 4), uint8(y * 5), uint8(x ^ y), 255})
		}
	}
	return img
}

func segment(marker byte, body string) []byte {
	out := binary.BigEndian.AppendUint16([]byte{0xff, marker}, uint16(len(body)+2))
	return append(out, body...)
}

// exifWithGPS is a little-endian Exif block with an orientation and a secret.
func exifWithGPS(orientation uint16) string {
	tiff := []byte("II\x2a\x00\x08\x00\x00\x00\x02\x00")
	entry := func(tag, kind uint16, count, value uint32) {
		tiff = binary.LittleEndian.AppendUint16(tiff, tag)
		tiff = binary.LittleEndian.AppendUint16(tiff, kind)
		tiff = binary.LittleEndian.AppendUint32(tiff, count)
		tiff = binary.LittleEndian.AppendUint32(tiff, value)
	}
	entry(0x010f, 2, 6, 38)
	entry(0x0112, 3, 1, uint32(orientation))
	tiff = append(tiff, 0, 0, 0, 0)
	return "Exif\x00\x00" + string(tiff) + "SECRETGPS"
}

func TestJPEGKeepsPixelsAndOrientationOnly(t *testing.T) {
	var plain bytes.Buffer
	if err := jpeg.Encode(&plain, testImage(), nil); err != nil {
		t.Fatal(err)
	}
	data := []byte{0xff, 0xd8}
	data = append(data, segment(0xe0, "JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00")...)
	data = append(data, segment(0xe1, exifWithGPS(6))...)
	data = append(data, segment(0xe1, "http://ns.adobe.com/xap/1.0/\x00SECRETXMP")...)
	data = append(data, segment(0xe2, "ICC_PROFILE\x00\x01\x01profile")...)
	data = append(data, segment(0xe2, "MPF\x00SECRETMPF")...)
	data = append(data, segment(0xed, "Photoshop 3.0\x00SECRETIPTC")...)
	data = append(data, segment(0xfe, "SECRETCOMMENT")...)
	data = append(data, plain.Bytes()[2:]...)
	data = append(data, "SECRETTRAILER"...)

	clean, ok, err := withoutMetadata(data)
	if err != nil || !ok {
		t.Fatalf("%v %v", ok, err)
	}
	if bytes.Contains(clean, []byte("SECRET")) {
		t.Fatal("metadata remains")
	}
	if !bytes.Contains(clean, []byte("ICC_PROFILE")) || jpegOrientation(clean) != 6 {
		t.Fatalf("orientation %d or color profile lost", jpegOrientation(clean))
	}
	want, err := jpeg.Decode(&plain)
	if err != nil {
		t.Fatal(err)
	}
	got, err := jpeg.Decode(bytes.NewReader(clean))
	if err != nil {
		t.Fatal(err)
	}
	for x := range 64 {
		for y := range 48 {
			if got.At(x, y) != want.At(x, y) {
				t.Fatalf("pixel %d,%d changed", x, y)
			}
		}
	}
	// Cleaning is stable.
	again, _, err := withoutMetadata(clean)
	if err != nil || !bytes.Equal(again, clean) {
		t.Fatalf("not stable: %v", err)
	}
	for cut := 3; cut < len(data)-20; cut += 7 {
		if out, _, err := withoutMetadata(data[:cut]); err == nil && bytes.Contains(out, []byte("SECRET")) {
			t.Fatalf("a picture cut at %d keeps metadata", cut)
		}
	}
}

func pngChunk(kind, body string) []byte {
	out := binary.BigEndian.AppendUint32(nil, uint32(len(body)))
	out = append(append(out, kind...), body...)
	return binary.BigEndian.AppendUint32(out, crc32.ChecksumIEEE([]byte(kind+body)))
}

func TestPNGDropsDescriptions(t *testing.T) {
	var plain bytes.Buffer
	if err := png.Encode(&plain, testImage()); err != nil {
		t.Fatal(err)
	}
	head, rest := plain.Bytes()[:33], plain.Bytes()[33:]
	data := bytes.Clone(head)
	for _, kind := range []string{"tEXt", "zTXt", "iTXt", "eXIf", "tIME", "prVt"} {
		data = append(data, pngChunk(kind, "SECRET")...)
	}
	data = append(data, pngChunk("gAMA", "\x00\x00\xb1\x8f")...)
	data = append(append(data, rest...), "SECRETTRAILER"...)
	clean, ok, err := withoutMetadata(data)
	if err != nil || !ok || bytes.Contains(clean, []byte("SECRET")) || !bytes.Contains(clean, []byte("gAMA")) {
		t.Fatalf("%v %v", ok, err)
	}
	if _, err := png.Decode(bytes.NewReader(clean)); err != nil {
		t.Fatal(err)
	}
	if _, _, err := withoutMetadata(data[:len(head)+20]); err == nil {
		t.Fatal("a damaged picture passed")
	}
}

func TestWebPDropsExifAndXMP(t *testing.T) {
	chunk := func(kind, body string) []byte {
		out := binary.LittleEndian.AppendUint32([]byte(kind), uint32(len(body)))
		out = append(out, body...)
		if len(body)%2 == 1 {
			out = append(out, 0)
		}
		return out
	}
	body := append([]byte("WEBP"), chunk("VP8X", "\x0c\x00\x00\x00\x3f\x00\x00\x2f\x00\x00")...)
	body = append(body, chunk("VP8 ", "pixels!")...)
	body = append(body, chunk("EXIF", "SECRET")...)
	body = append(body, chunk("XMP ", "SECRETX")...)
	data := append(binary.LittleEndian.AppendUint32([]byte("RIFF"), uint32(len(body))), body...)
	data = append(data, "SECRETTRAILER"...)
	clean, ok, err := withoutMetadata(data)
	if err != nil || !ok || bytes.Contains(clean, []byte("SECRET")) || !bytes.Contains(clean, []byte("pixels!")) {
		t.Fatalf("%v %v", ok, err)
	}
	if int(binary.LittleEndian.Uint32(clean[4:]))+8 != len(clean) || clean[20] != 0 {
		t.Fatal("wrong size or flags")
	}
}

func TestSentPictureIsCleanedAndOtherFilesAreNot(t *testing.T) {
	a, b := pair(t)
	var plain bytes.Buffer
	if err := jpeg.Encode(&plain, testImage(), nil); err != nil {
		t.Fatal(err)
	}
	photo := append([]byte{0xff, 0xd8}, segment(0xe1, exifWithGPS(3))...)
	photo = append(photo, plain.Bytes()[2:]...)
	dir := t.TempDir()
	send := func(name string, data []byte, id string) ([]byte, error) {
		path := filepath.Join(dir, name)
		if err := os.WriteFile(path, data, 0o600); err != nil {
			t.Fatal(err)
		}
		raw, err := a.PrepareFile(path, name, id)
		if err != nil {
			return nil, err
		}
		return a.export(t, StoredFile{b.Fingerprint, true, raw}), nil
	}
	// The content decides, not the name.
	got, err := send("renamed.bin", photo, "id1")
	if err != nil || bytes.Contains(got, []byte("SECRET")) || jpegOrientation(got) != 3 {
		t.Fatalf("photo sent with metadata: %v", err)
	}
	text := []byte("SECRET text stays")
	if got, err := send("note.jpg", text, "id2"); err != nil || !bytes.Equal(got, text) {
		t.Fatalf("other file changed: %v", err)
	}
	if _, err := send("broken.jpg", photo[:60], "id3"); err == nil {
		t.Fatal("a damaged picture was sent")
	}
}

func FuzzWithoutMetadata(f *testing.F) {
	var plain bytes.Buffer
	_ = jpeg.Encode(&plain, testImage(), nil)
	f.Add(append(append([]byte{0xff, 0xd8}, segment(0xe1, exifWithGPS(6))...), plain.Bytes()[2:]...))
	f.Add([]byte("RIFF\x10\x00\x00\x00WEBPVP8X\x04\x00\x00\x00abcd"))
	f.Add([]byte("\x89PNG\r\n\x1a\n\x00\x00\x00\x00IEND\xae\x42\x60\x82"))
	f.Fuzz(func(t *testing.T, data []byte) {
		clean, ok, err := withoutMetadata(data)
		if !ok || err != nil {
			return
		}
		if len(clean) > len(data)+64 {
			t.Fatalf("grew from %d to %d", len(data), len(clean))
		}
		if _, ok, err := withoutMetadata(clean); !ok || err != nil {
			t.Fatalf("cleaned picture is not a picture: %v", err)
		}
	})
}

func TestPhotoOrientationWithoutPersonalData(t *testing.T) {
	var plain bytes.Buffer
	if err := png.Encode(&plain, testImage()); err != nil {
		t.Fatal(err)
	}
	pngFile := bytes.Clone(plain.Bytes()[:33])
	pngFile = append(pngFile, pngChunk("eXIf", exifWithGPS(6)[6:])...)
	pngFile = append(pngFile, pngChunk("oFFs", "SECRET")...)
	pngFile = append(pngFile, pngChunk("aUTH", "SECRET author")...)
	pngFile = append(pngFile, plain.Bytes()[33:]...)
	webp := []byte("RIFF0000WEBPVP8X\x0a\x00\x00\x00\x08\x00\x00\x00\x3f\x00\x00\x2f\x00\x00")
	pixels := encodeWebP(testImage())[12:]
	webp = append(webp, pixels...)
	webp = append(webp, "EXIF"...)
	exif := exifWithGPS(6)
	webp = binary.LittleEndian.AppendUint32(webp, uint32(len(exif)))
	webp = append(webp, exif...)
	if len(webp)%2 != 0 {
		webp = append(webp, 0)
	}
	binary.LittleEndian.PutUint32(webp[4:], uint32(len(webp)-8))
	for _, src := range [][]byte{pngFile, webp} {
		original := bytes.Clone(src)
		clean, ok, err := withoutMetadata(src)
		if err != nil || !ok || bytes.Contains(clean, []byte("SECRET")) || !bytes.Contains(clean, orientationTIFF(6)) || !bytes.Equal(src, original) {
			t.Fatalf("metadata or orientation: %v", err)
		}
		if isPNG(clean) {
			if _, err := png.Decode(bytes.NewReader(clean)); err != nil {
				t.Fatal(err)
			}
		} else if !bytes.Contains(clean, pixels) || clean[20] != 8 {
			t.Fatal("WebP image or orientation flag lost")
		}
		if again, _, err := withoutMetadata(clean); err != nil || !bytes.Equal(again, clean) {
			t.Fatal("second pass changed photo")
		}
	}
}

func TestRawPlatformPhotoIsNotSent(t *testing.T) {
	for _, brand := range []string{"heic", "mif1", "avif", "avis"} {
		raw := "\x00\x00\x00\x18ftyp" + brand + "\x00\x00\x00\x00SECRETGPS"
		if _, _, err := sendable(bytes.NewReader([]byte(raw)), int64(len(raw))); err == nil {
			t.Fatalf("%s sent without decoding", brand)
		}
	}
}
