package engine

import (
	"bytes"
	"encoding/binary"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
	"testing/iotest"
)

func filterVideo(data []byte) ([]byte, error) {
	r, _, err := sendable(iotest.OneByteReader(bytes.NewReader(data)), int64(len(data)))
	if err != nil {
		return nil, err
	}
	return io.ReadAll(r)
}

func aviChunk(id string, parts ...[]byte) []byte {
	data := bytes.Join(parts, nil)
	out := append(binary.LittleEndian.AppendUint32([]byte(id), uint32(len(data))), data...)
	if len(data)%2 != 0 {
		out = append(out, 0)
	}
	return out
}

func ebml(id string, parts ...[]byte) []byte {
	data := bytes.Join(parts, nil)
	if len(data) > 126 {
		panic("fixture too long")
	}
	return append(append([]byte(id), byte(128+len(data))), data...)
}

func TestVideoPrivacyContainers(t *testing.T) {
	secret := []byte("SECRET+GPS")
	frame := []byte("frame:udta")
	handler := make([]byte, 24)
	copy(handler[8:], "vide")
	entry := make([]byte, 78)
	copy(entry[42:], secret)
	avc := mp4Box("avc1", entry, mp4Box("avcC", []byte("codec")))
	stsd := mp4Box("stsd", []byte{0, 0, 0, 0, 0, 0, 0, 1}, avc)
	mov := bytes.Join([][]byte{mp4Box("wide", secret), mp4Box("mdat", frame),
		mp4Box("moov", mp4Box("trak", mp4Box("mdia", mp4Box("hdlr", handler, secret), mp4Box("minf", mp4Box("stbl", stsd, mp4Box("uuid", secret)))))),
		mp4Box("moof", mp4Box("traf", mp4Box("prft", secret))), mp4Box("free", secret)}, nil)
	avi := aviChunk("RIFF", []byte("AVI "), aviChunk("LIST", []byte("hdrl"), aviChunk("strn", secret)), aviChunk("LIST", []byte("INFO"), aviChunk("IART", secret)), aviChunk("JUNK", secret), aviChunk("LIST", []byte("movi"), frame))
	mkv := append(ebml("\x1a\x45\xdf\xa3"), ebml("\x18\x53\x80\x67",
		ebml("\x15\x49\xa9\x66", ebml("\x7b\xa9", secret), ebml("\x44\x61", secret), ebml("\x57\x41", secret)),
		ebml("\x16\x54\xae\x6b", ebml("\xae", ebml("\x53\x6e", secret))),
		ebml("\x1f\x43\xb6\x75", frame), ebml("\x12\x54\xc3\x67", secret), ebml("\x19\x41\xa4\x69", secret))...)
	for name, src := range map[string][]byte{"mov": mov, "avi": avi, "webm": mkv} {
		t.Run(name, func(t *testing.T) {
			original := bytes.Clone(src)
			got, err := filterVideo(src)
			if err != nil || len(got) != len(src) || bytes.Contains(got, secret) || !bytes.Contains(got, frame) || !bytes.Equal(src, original) {
				t.Fatalf("bad output: %v %x", err, got)
			}
			if name == "mov" && !bytes.Contains(got, []byte("codec")) {
				t.Fatal("codec lost")
			}
			if again, err := filterVideo(got); err != nil || !bytes.Equal(again, got) {
				t.Fatal("changed on forwarding", err)
			}
			if _, err := filterVideo(src[:len(src)-1]); err == nil {
				t.Fatal("truncation accepted")
			}
		})
	}
}

func TestVideoDetectionPreservesText(t *testing.T) {
	src := []byte("somefree text in a file")
	if got, err := filterVideo(src); err != nil || !bytes.Equal(src, got) {
		t.Fatal("text treated as video", err)
	}
}

func TestRefuseTimedLocationData(t *testing.T) {
	handler := make([]byte, 24)
	copy(handler[8:], "meta")
	src := mp4Box("moov", mp4Box("trak", mp4Box("mdia", mp4Box("hdlr", handler))))
	if _, err := filterVideo(src); err == nil {
		t.Fatal("timed metadata track accepted")
	}
}

// Enable with VIDEO_FFMPEG=1 on a host with FFmpeg and libvpx.
func TestVideoRoundTrip(t *testing.T) {
	if os.Getenv("VIDEO_FFMPEG") != "1" {
		t.Skip("optional FFmpeg check")
	}
	for _, ext := range []string{"mp4", "m4v", "mov", "3gp", "avi", "mkv", "webm"} {
		t.Run(ext, func(t *testing.T) {
			dir := t.TempDir()
			file := filepath.Join(dir, "source."+ext)
			codec, audio := "mpeg4", "aac"
			if ext == "webm" {
				codec, audio = "libvpx", "libopus"
			}
			run := func(args ...string) []byte {
				t.Helper()
				cmd := exec.Command("ffmpeg", append([]string{"-v", "error", "-nostdin"}, args...)...)
				out, err := cmd.CombinedOutput()
				if err != nil {
					t.Fatalf("%v: %s", err, out)
				}
				return out
			}
			run("-f", "lavfi", "-i", "testsrc2=size=128x96:rate=5", "-f", "lavfi", "-i", "sine=frequency=660:sample_rate=48000", "-t", "1", "-c:v", codec, "-c:a", audio, "-metadata", "title=SECRET", "-metadata", "location=+55.7558+037.6173/", "-metadata:s:v:0", "handler_name=SECRET", file)
			data, err := os.ReadFile(file)
			if err != nil {
				t.Fatal(err)
			}
			clean, err := filterVideo(data)
			if err != nil || bytes.Contains(clean, []byte("SECRET")) || bytes.Contains(clean, []byte("+55.7558")) {
				t.Fatal("metadata or invalid output", err)
			}
			dest := filepath.Join(dir, "out."+ext)
			if err := os.WriteFile(dest, clean, 0600); err != nil {
				t.Fatal(err)
			}
			digest := func(path string) []byte {
				return run("-i", path, "-map", "0:v:0", "-map", "0:a:0", "-f", "framemd5", "-")
			}
			if !bytes.Equal(digest(file), digest(dest)) {
				t.Fatal("decoded audio or video frames changed")
			}
		})
	}
}
