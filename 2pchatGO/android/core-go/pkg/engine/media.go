package engine

import (
	"encoding/binary"
	"errors"
	"io"
	"os"
	"sync"

	"twopchat/core/pkg/crypto"
)

// Media reads a complete stored file piece by piece, so that a player can play
// it without a clear copy on the disk. Every chunk is authenticated; the hash
// of the whole was checked when the file arrived.
type Media struct {
	e    *Engine
	meta fileRef
	file *os.File

	mu     sync.Mutex
	index  int // of the open chunk, or -1
	plain  []byte
	closed bool
}

// OpenMedia opens a complete stored file.
func (e *Engine) OpenMedia(f StoredFile) (*Media, error) {
	return e.openMedia(f, false)
}

// OpenOneTimeMedia opens sealed content for a viewer after the caller has
// atomically consumed the message in persistent history.
func (e *Engine) OpenOneTimeMedia(f StoredFile) (*Media, error) {
	return e.openMedia(f, true)
}

func (e *Engine) openMedia(f StoredFile, allowOneTime bool) (*Media, error) {
	ref, err := refOf(f)
	if err != nil || ref.OneTime && (!allowOneTime || f.Outgoing) {
		return nil, ErrFile
	}
	if _, err := os.Stat(e.filePath(ref, ".mask")); err == nil {
		return nil, ErrFile // still arriving
	}
	file, err := os.Open(e.filePath(ref, ".enc"))
	if err != nil {
		return nil, ErrFile
	}
	return &Media{e: e, meta: ref, file: file, index: -1}, nil
}

// Size returns the length of the content.
func (m *Media) Size() int64 { return m.meta.FileSize }

// ReadAt implements io.ReaderAt.
func (m *Media) ReadAt(p []byte, off int64) (int, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.closed || m.e.ctx.Err() != nil {
		return 0, ErrClosed
	}
	if off < 0 {
		return 0, ErrFile
	}
	done := 0
	for done < len(p) {
		if off >= m.meta.FileSize {
			return done, io.EOF
		}
		idx := int(off / int64(m.meta.ChunkSize))
		if idx != m.index {
			if err := m.open(idx); err != nil {
				return done, err
			}
		}
		n := copy(p[done:], m.plain[off-int64(idx)*int64(m.meta.ChunkSize):])
		done += n
		off += int64(n)
	}
	return done, nil
}

func (m *Media) open(idx int) error {
	offset, size := recordAt(m.meta, idx)
	record := make([]byte, size)
	if _, err := m.file.ReadAt(record, offset); err != nil && !errors.Is(err, io.EOF) {
		return ErrFile
	}
	plain, err := openRecord(m.meta, idx, record)
	if err != nil {
		return ErrFile
	}
	crypto.Zeroize(m.plain)
	m.index, m.plain = idx, plain
	return nil
}

// Close ends reading.
func (m *Media) Close() {
	m.mu.Lock()
	defer m.mu.Unlock()
	if !m.closed {
		m.closed = true
		crypto.Zeroize(m.plain)
		_ = m.file.Close()
	}
}

const (
	maxVoiceFrames = 40000 // about a quarter of an hour
	maxVoiceConfig = 64
)

// MuxM4A puts AAC frames of 1024 samples into an M4A file, the format of the
// Kotlin client's voice messages. Recorders would write it to the disk.
func MuxM4A(config []byte, rate int, frames []byte, sizes []int) ([]byte, error) {
	total := 0
	for _, size := range sizes {
		if size < 1 || size > 1<<16 {
			return nil, ErrFile
		}
		total += size
	}
	if len(config) < 2 || len(config) > maxVoiceConfig || rate < 8000 || rate > 96000 ||
		len(sizes) < 1 || len(sizes) > maxVoiceFrames || total != len(frames) {
		return nil, ErrFile
	}
	u32 := func(values ...uint32) (out []byte) {
		for _, v := range values {
			out = binary.BigEndian.AppendUint32(out, v)
		}
		return out
	}
	join := func(parts ...[]byte) (out []byte) {
		for _, p := range parts {
			out = append(out, p...)
		}
		return out
	}
	box := func(kind string, parts ...[]byte) []byte {
		body := join(parts...)
		return append(append(u32(uint32(len(body)+8)), kind...), body...)
	}
	matrix := u32(0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x40000000)
	duration := uint32(len(sizes)) * 1024
	// Sizes of descriptors below 128 fit into one byte.
	descriptor := func(tag byte, parts ...[]byte) []byte {
		body := join(parts...)
		return append([]byte{tag, byte(len(body))}, body...)
	}
	esds := box("esds", u32(0), descriptor(3, []byte{0, 1, 0},
		descriptor(4, []byte{0x40, 0x15, 0, 0, 0}, u32(0, 0), descriptor(5, config)), descriptor(6, []byte{2})))
	mp4a := box("mp4a", make([]byte, 6), []byte{0, 1}, u32(0, 0), []byte{0, 1, 0, 16, 0, 0, 0, 0}, u32(uint32(min(rate, 65535))<<16), esds)
	stsz := u32(0, 0, uint32(len(sizes)))
	for _, size := range sizes {
		stsz = binary.BigEndian.AppendUint32(stsz, uint32(size))
	}
	ftyp := box("ftyp", []byte("M4A \x00\x00\x00\x00M4A mp42isom"))
	moov := func(offset uint32) []byte {
		return box("moov",
			box("mvhd", u32(0, 0, 0, uint32(rate), duration, 0x10000, 0x01000000, 0, 0), matrix, make([]byte, 24), u32(2)),
			box("trak",
				box("tkhd", u32(7, 0, 0, 1, 0, duration, 0, 0, 0, 0x01000000), matrix, u32(0, 0)),
				box("mdia",
					box("mdhd", u32(0, 0, 0, uint32(rate), duration, 0x55c40000)),
					box("hdlr", u32(0, 0), []byte("soun"), make([]byte, 13)),
					box("minf", box("smhd", u32(0, 0)), box("dinf", box("dref", u32(0, 1), box("url ", u32(1)))),
						box("stbl", box("stsd", u32(0, 1), mp4a), box("stts", u32(0, 1, uint32(len(sizes)), 1024)),
							// One chunk with all frames.
							box("stsc", u32(0, 1, 1, uint32(len(sizes)), 1)), box("stsz", stsz), box("stco", u32(0, 1, offset)))))))
	}
	head := len(ftyp) + len(moov(0)) + 8
	return join(ftyp, moov(uint32(head)), box("mdat", frames)), nil
}
