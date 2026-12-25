package engine

import (
	"io"
	"sync"

	"twopchat/core/pkg/crypto"
)

const draftPiece = 1 << 20

// Draft is a file that is made here, in memory: an encoder writes it at any
// place, and it is sealed before anything reaches the disk.
type Draft struct {
	mu     sync.Mutex
	pieces [][]byte
	size   int64
	closed bool
}

// WriteAt implements io.WriterAt up to the largest file that may be sent.
func (d *Draft) WriteAt(p []byte, off int64) (int, error) {
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.closed {
		return 0, ErrClosed
	}
	if off < 0 || off > maxFileSize-int64(len(p)) {
		return 0, ErrFile
	}
	end := off + int64(len(p))
	for int64(len(d.pieces))*draftPiece < end {
		d.pieces = append(d.pieces, make([]byte, draftPiece))
	}
	for done := 0; done < len(p); {
		at := off + int64(done)
		done += copy(d.pieces[at/draftPiece][at%draftPiece:], p[done:])
	}
	d.size = max(d.size, end)
	return len(p), nil
}

// ReadAt implements io.ReaderAt.
func (d *Draft) ReadAt(p []byte, off int64) (int, error) {
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.closed {
		return 0, ErrClosed
	}
	if off < 0 {
		return 0, ErrFile
	}
	done := 0
	for done < len(p) && off < d.size {
		piece := d.pieces[off/draftPiece]
		n := copy(p[done:], piece[off%draftPiece:min(draftPiece, d.size-off/draftPiece*draftPiece)])
		done += n
		off += int64(n)
	}
	if done < len(p) {
		return done, io.EOF
	}
	return done, nil
}

// Size returns the length of the content.
func (d *Draft) Size() int64 {
	d.mu.Lock()
	defer d.mu.Unlock()
	return d.size
}

// Close erases the content.
func (d *Draft) Close() {
	d.mu.Lock()
	defer d.mu.Unlock()
	for _, piece := range d.pieces {
		crypto.Zeroize(piece)
	}
	d.pieces, d.size, d.closed = nil, 0, true
}

// PrepareDraft is PrepareLabeledFile for a draft, which stays.
func (e *Engine) PrepareDraft(d *Draft, label FileLabel, id string) (string, error) {
	size := d.Size()
	if e.cfg.StateDir == "" || !validID(id) || size < 1 {
		return "", ErrFile
	}
	return e.sealFile(io.NewSectionReader(d, 0, size), size, label, id)
}
