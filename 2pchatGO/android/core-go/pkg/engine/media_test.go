package engine

import (
	"bytes"
	"crypto/rand"
	"encoding/binary"
	"errors"
	"io"
	"os"
	"testing"
	"testing/iotest"
)

func TestMediaReadsAnyPart(t *testing.T) {
	e := startNode(t, newSeed(t), t.TempDir())
	path, body := writeFile(t, 700001)
	raw, err := e.PrepareFile(path, "a.mp4", fileMsg)
	if err != nil {
		t.Fatal(err)
	}
	f := StoredFile{e.Fingerprint, true, raw}
	m, err := e.OpenMedia(f)
	if err != nil || m.Size() != int64(len(body)) {
		t.Fatal(err)
	}
	for _, at := range []struct{ off, n int }{{0, 10}, {262143, 2}, {262144, 262144}, {100, 600000}, {700000, 1}, {3, 0}} {
		got := make([]byte, at.n)
		if n, err := m.ReadAt(got, int64(at.off)); err != nil || n != at.n || !bytes.Equal(got, body[at.off:at.off+at.n]) {
			t.Fatalf("%+v: %d %v", at, n, err)
		}
	}
	if n, err := m.ReadAt(make([]byte, 10), 699995); n != 6 || err != io.EOF {
		t.Fatalf("end: %d %v", n, err)
	}
	if n, err := m.ReadAt(make([]byte, 1), 1<<40); n != 0 || err != io.EOF {
		t.Fatalf("beyond: %d %v", n, err)
	}
	if _, err := m.ReadAt(make([]byte, 1), -1); err == nil {
		t.Fatal("a negative offset was read")
	}
	if err := iotest.TestReader(io.NewSectionReader(m, 0, m.Size()), body); err != nil {
		t.Fatal(err)
	}
	// A changed chunk is never given out.
	ref, _ := refOf(f)
	m.Close()
	if _, err := m.ReadAt(make([]byte, 1), 0); !errors.Is(err, ErrClosed) {
		t.Fatal("read after closing")
	}
	enc, err := os.ReadFile(e.filePath(ref, ".enc"))
	if err != nil {
		t.Fatal(err)
	}
	enc[300000] ^= 1
	if err := os.WriteFile(e.filePath(ref, ".enc"), enc, 0o600); err != nil {
		t.Fatal(err)
	}
	m, err = e.OpenMedia(f)
	if err != nil {
		t.Fatal(err)
	}
	defer m.Close()
	if _, err := m.ReadAt(make([]byte, 1), 0); err != nil {
		t.Fatal(err)
	}
	if _, err := m.ReadAt(make([]byte, 1), 300000); err == nil {
		t.Fatal("a changed chunk was read")
	}
	if err := os.WriteFile(e.filePath(ref, ".mask"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := e.OpenMedia(f); err == nil {
		t.Fatal("an unfinished file was opened")
	}
}

func TestOutgoingOneTimeMediaCanShowItsLocalPreview(t *testing.T) {
	e := startNode(t, newSeed(t), t.TempDir())
	path, body := writeFile(t, 4096)
	raw, err := e.PrepareLabeledFile(path, FileLabel{Name: "photo.jpg", OneTime: true}, fileMsg)
	if err != nil {
		t.Fatal(err)
	}
	f := StoredFile{Peer: e.Fingerprint, Outgoing: true, Meta: raw}
	if _, err := e.ReadFile(f); err == nil {
		t.Fatal("ordinary read exposed a one-time attachment")
	}
	got, err := e.ReadOneTimeFile(f)
	if err != nil || !bytes.Equal(got, body) {
		t.Fatalf("one-time read: %v", err)
	}
	m, err := e.OpenOneTimeMedia(f)
	if err != nil {
		t.Fatal(err)
	}
	defer m.Close()
	got = make([]byte, len(body))
	if n, err := m.ReadAt(got, 0); err != nil || n != len(body) || !bytes.Equal(got, body) {
		t.Fatalf("one-time media read: %d %v", n, err)
	}
}

func TestMuxM4A(t *testing.T) {
	config := []byte{0x12, 0x08} // AAC LC, 44.1 kHz, mono
	frames := bytes.Repeat([]byte{0x21, 0x10, 0x05}, 50)
	sizes := make([]int, 50)
	for i := range sizes {
		sizes[i] = 3
	}
	out, err := MuxM4A(config, 44100, frames, sizes)
	if err != nil || !isMP4(out) {
		t.Fatal(err)
	}
	if at := bytes.Index(out, []byte("mdat")); !bytes.Equal(out[at+4:], frames) ||
		binary.BigEndian.Uint32(out[bytes.Index(out, []byte("stco"))+12:]) != uint32(at+4) {
		t.Fatal("the frames are not where the index says")
	}
	// Nothing to clean, and cleaning changes nothing.
	clean, err := io.ReadAll(newMP4Cleaner(bytes.NewReader(out)))
	if err != nil || !bytes.Equal(clean, out) {
		t.Fatal(err)
	}
	for name, try := range map[string]func() ([]byte, error){
		"no config": func() ([]byte, error) { return MuxM4A(nil, 44100, frames, sizes) },
		"rate":      func() ([]byte, error) { return MuxM4A(config, 1, frames, sizes) },
		"no frames": func() ([]byte, error) { return MuxM4A(config, 44100, nil, nil) },
		"sizes":     func() ([]byte, error) { return MuxM4A(config, 44100, frames, sizes[1:]) },
		"negative":  func() ([]byte, error) { return MuxM4A(config, 44100, frames, []int{-1, 151}) },
	} {
		if _, err := try(); err == nil {
			t.Fatalf("%s accepted", name)
		}
	}
	if dir := os.Getenv("WEBP_DUMP"); dir != "" {
		_ = os.WriteFile(dir+"/voice.m4a", out, 0o600)
	}
}

func mp4Box(kind string, parts ...[]byte) []byte {
	body := bytes.Join(parts, nil)
	return append(append(binary.BigEndian.AppendUint32(nil, uint32(len(body)+8)), kind...), body...)
}

func testVideo() []byte {
	secret := []byte("SECRET+55.7558+037.6173/")
	times := append([]byte{0, 0, 0, 0}, bytes.Repeat([]byte{0xaa}, 8)...)
	header := append(times, make([]byte, 80)...)
	return bytes.Join([][]byte{
		mp4Box("ftyp", []byte("isom\x00\x00\x00\x00")),
		mp4Box("uuid", secret),
		mp4Box("moov", mp4Box("mvhd", header),
			mp4Box("trak", mp4Box("tkhd", header), mp4Box("udta", secret),
				mp4Box("mdia", mp4Box("mdhd", append([]byte{1, 0, 0, 0}, bytes.Repeat([]byte{0xaa}, 16)...), make([]byte, 20)),
					mp4Box("minf", mp4Box("stbl", mp4Box("stts", []byte("table")))))),
			mp4Box("udta", mp4Box("\xa9xyz", secret)), mp4Box("meta", secret)),
		mp4Box("mdat", []byte("frames that look like SECRE"), []byte("T stay")),
		mp4Box("meta", secret),
	}, nil)
}

func TestVideoIsCleaned(t *testing.T) {
	video := testVideo()
	for _, in := range []io.Reader{bytes.NewReader(video), iotest.OneByteReader(bytes.NewReader(video))} {
		clean, err := io.ReadAll(newMP4Cleaner(in))
		if err != nil || len(clean) != len(video) {
			t.Fatalf("%v, %d of %d bytes", err, len(clean), len(video))
		}
		if n := bytes.Count(clean, []byte("SECRET")); n != 1 || bytes.Contains(clean, []byte{0xaa}) {
			t.Fatalf("%d secrets or times remain", n-1)
		}
		if !bytes.Contains(clean, []byte("table")) || !bytes.Contains(clean, []byte("look like SECRET stay")) {
			t.Fatal("the video itself changed")
		}
	}
	// Cut anywhere it is refused, or what there is holds no secret.
	for cut := 1; cut < len(video); cut++ {
		clean, _ := io.ReadAll(newMP4Cleaner(bytes.NewReader(video[:cut])))
		if n := bytes.Count(clean, []byte("SECRET+")); n != 0 {
			t.Fatalf("cut at %d shows a secret", cut)
		}
	}
	for name, bad := range map[string][]byte{
		"large child": mp4Box("moov", []byte{0, 0, 1, 0, 't', 'r', 'a', 'k'}),
		"small child": mp4Box("moov", []byte{0, 0, 0, 4, 't', 'r', 'a', 'k'}),
		"short times": mp4Box("moov", mp4Box("mvhd", []byte{0, 0, 0, 0, 1})),
		"endless":     append([]byte{0, 0, 0, 0}, "moov"...),
	} {
		if _, err := io.ReadAll(newMP4Cleaner(bytes.NewReader(bad))); err == nil {
			t.Fatalf("%s accepted", name)
		}
	}
	deep := []byte{}
	for range maxBoxDepth + 3 {
		deep = mp4Box("trak", deep)
	}
	if _, err := io.ReadAll(newMP4Cleaner(bytes.NewReader(mp4Box("moov", deep)))); err == nil {
		t.Fatal("endless depth accepted")
	}
}

func TestSentVideoIsCleaned(t *testing.T) {
	e := startNode(t, newSeed(t), t.TempDir())
	raw, err := e.PrepareData(testVideo(), "a.bin", fileMsg) // the content decides
	if err != nil {
		t.Fatal(err)
	}
	got, err := e.ReadFile(StoredFile{e.Fingerprint, true, raw})
	if err != nil || bytes.Contains(got, []byte("SECRET+")) {
		t.Fatalf("sent with metadata: %v", err)
	}
	if _, err := e.PrepareData(testVideo()[:200], "a.mp4", fileMsg); err == nil {
		t.Fatal("a damaged video was sent")
	}
}

func FuzzMP4Cleaner(f *testing.F) {
	f.Add(testVideo())
	f.Fuzz(func(t *testing.T, data []byte) {
		clean, err := io.ReadAll(newMP4Cleaner(bytes.NewReader(data)))
		if err != nil {
			return
		}
		if len(clean) != len(data) {
			t.Fatalf("%d bytes became %d", len(data), len(clean))
		}
		again, err := io.ReadAll(newMP4Cleaner(bytes.NewReader(clean)))
		if err != nil || !bytes.Equal(again, clean) {
			t.Fatalf("not stable: %v", err)
		}
	})
}

func TestDraftIsSealed(t *testing.T) {
	e := startNode(t, newSeed(t), t.TempDir())
	body := make([]byte, 3<<20+77)
	if _, err := rand.Read(body); err != nil {
		t.Fatal(err)
	}
	d := &Draft{}
	// A muxer writes the beginning again at the end.
	for _, part := range []struct{ from, to int }{{0, 10}, {1 << 20, 3<<20 + 77}, {5, 1<<20 + 3}} {
		if _, err := d.WriteAt(body[part.from:part.to], int64(part.from)); err != nil {
			t.Fatal(err)
		}
	}
	if d.Size() != int64(len(body)) {
		t.Fatal(d.Size())
	}
	if err := iotest.TestReader(io.NewSectionReader(d, 0, d.Size()), body); err != nil {
		t.Fatal(err)
	}
	for _, off := range []int64{-1, maxFileSize, 1 << 62} {
		if _, err := d.WriteAt([]byte{1}, off); err == nil {
			t.Fatal(off)
		}
	}
	raw, err := e.PrepareDraft(d, FileLabel{Name: "a.mp4", Caption: "c"}, fileMsg)
	if err != nil {
		t.Fatal(err)
	}
	m, err := e.OpenMedia(StoredFile{e.Fingerprint, true, raw})
	if err != nil {
		t.Fatal(err)
	}
	got, err := io.ReadAll(io.NewSectionReader(m, 0, m.Size()))
	m.Close()
	if err != nil || !bytes.Equal(got, body) {
		t.Fatal("sealed something else")
	}
	d.Close()
	if _, err := d.WriteAt([]byte{1}, 0); !errors.Is(err, ErrClosed) {
		t.Fatal(err)
	}
	if _, err := e.PrepareDraft(d, FileLabel{Name: "a.mp4"}, fileMsg+"0"); err == nil {
		t.Fatal("sealed a closed draft")
	}
}
