package engine

import (
	"encoding/binary"
	"errors"
	"io"
)

// Videos and recordings in MP4 leave the device without place, time, device
// and titles. The boxes that hold them become empty space of the same size, so
// nothing moves and nothing is encoded again. Reject metadata tracks: their samples can be interleaved
// with video in mdat, where erasing a tag alone would not remove them.

const (
	maxMovieBox   = 24 << 20
	maxBoxDepth   = 8
	maxMovieBoxes = 1 << 16
)

func isMP4(head []byte) bool { return len(head) >= 8 && string(head[4:8]) == "ftyp" }

// Copy or blank one bounded run at a time. Never spool media samples to disk.
type videoCleaner struct {
	next func(*videoCleaner)
	fill byte
	// Remaining bytes at each nesting level in RIFF or EBML.
	remaining []int64
	elements  int
	in        io.Reader
	ready     []byte // to give out next
	pass      int64  // bytes to copy after that, or -1 until the end
	blank     bool   // they become zeros
	err       error
}

func newMP4Cleaner(in io.Reader) io.Reader { return &videoCleaner{in: in, next: nextMP4} }

func (c *videoCleaner) Read(p []byte) (int, error) {
	for {
		if len(c.ready) > 0 {
			n := copy(p, c.ready)
			c.ready = c.ready[n:]
			return n, nil
		}
		if c.err != nil {
			return 0, c.err
		}
		if c.pass != 0 {
			if c.pass > 0 && int64(len(p)) > c.pass {
				p = p[:c.pass]
			}
			n, err := c.in.Read(p)
			if c.blank {
				for i := range n {
					p[i] = c.fill
				}
			}
			if c.pass > 0 {
				c.pass -= int64(n)
				if err == io.EOF && c.pass > 0 {
					err = errImage
				}
			}
			if n > 0 {
				c.err = err
				return n, nil
			}
			c.err = err
			continue
		}
		c.next(c)
	}
}

// next reads the header of a top-level box.
func nextMP4(c *videoCleaner) {
	head := make([]byte, 8, 16)
	n, err := io.ReadFull(c.in, head)
	switch {
	case err == io.EOF:
		c.err = io.EOF
		return
	case errors.Is(err, io.ErrUnexpectedEOF) && allZero(head[:n]):
		c.ready, c.err = head[:n], io.EOF // padding
		return
	case err != nil:
		c.err = errImage
		return
	}
	size, kind := int64(binary.BigEndian.Uint32(head)), string(head[4:8])
	if size == 1 {
		head = head[:16]
		if _, err := io.ReadFull(c.in, head[8:]); err != nil {
			c.err = errImage
			return
		}
		size = int64(binary.BigEndian.Uint64(head[8:]))
		if size < 16 {
			c.err = errImage
			return
		}
	}
	toEnd := size == 0
	if size -= int64(len(head)); !toEnd && size < 0 {
		c.err = errImage
		return
	}
	c.ready, c.blank = head, false
	switch kind {
	case "moov", "moof":
		if toEnd || size > maxMovieBox {
			c.err, c.ready = errImage, nil
			return
		}
		body := make([]byte, size)
		if _, err := io.ReadFull(c.in, body); err != nil || !cleanMovie(body, 0, new(int)) {
			c.err, c.ready = errImage, nil
			return
		}
		c.ready = append(head, body...)
		return
	default:
		if privateMP4Box(kind) {
			copy(head[4:], "free")
			c.blank = true
		}
	}
	c.pass = size
	if toEnd {
		c.pass = -1
	}
}

func privateMP4Box(kind string) bool {
	switch kind {
	case "udta", "meta", "uuid", "free", "skip", "wide", "XMP_", "Exif", "loci", "ID32", "emsg", "prft", "gps ", "GPS ", "\xa9xyz", "pnot", "EXIF", "XMP ":
		return true
	}
	return false
}

func allZero(data []byte) bool {
	for _, b := range data {
		if b != 0 {
			return false
		}
	}
	return true
}

// cleanMovie cleans the boxes of a movie in place.
func cleanMovie(data []byte, depth int, count *int) bool {
	for len(data) > 0 {
		if *count++; depth > maxBoxDepth || *count > maxMovieBoxes {
			return false
		}
		if len(data) < 8 {
			return allZero(data)
		}
		size, start := int64(binary.BigEndian.Uint32(data)), 8
		switch size {
		case 0:
			size = int64(len(data))
		case 1:
			if len(data) < 16 {
				return false
			}
			size, start = int64(binary.BigEndian.Uint64(data[8:])), 16
		}
		if size < int64(start) || size > int64(len(data)) {
			return false
		}
		body := data[start:size]
		kind := string(data[4:8])
		switch kind {
		case "moov", "trak", "mdia", "minf", "stbl", "edts", "moof", "traf":
			if !cleanMovie(body, depth+1, count) {
				return false
			}
		case "hdlr":
			if len(body) < 24 {
				return false
			}
			switch string(body[8:12]) {
			case "meta", "mdta", "gpmd", "gps ", "GPMF":
				return false
			}
			clear(body[24:]) // Pascal or NUL-terminated handler name
		case "stsd":
			if !cleanDescriptions(body) {
				return false
			}
		case "mvhd", "tkhd", "mdhd":
			if len(body) == 0 || body[0] > 1 {
				return false
			}
			// Version and flags, then when it was made and changed.
			times := 8
			if len(body) > 0 && body[0] == 1 {
				times = 16
			}
			if len(body) < 4+times {
				return false
			}
			clear(body[4 : 4+times])
		default:
			if privateMP4Box(kind) {
				copy(data[4:], "free")
				clear(body)
			}
		}
		data = data[size:]
	}
	return true
}

// The compressor name in a VisualSampleEntry is a fixed 32-byte Pascal
// string. Preserve the codec-specific records that follow it.
func cleanDescriptions(body []byte) bool {
	if len(body) < 8 {
		return false
	}
	entries := binary.BigEndian.Uint32(body[4:])
	data := body[8:]
	for range entries {
		if len(data) < 8 {
			return false
		}
		n := binary.BigEndian.Uint32(data)
		if n < 8 || int64(n) > int64(len(data)) {
			return false
		}
		switch string(data[4:8]) {
		case "avc1", "avc3", "hvc1", "hev1", "av01", "vp08", "vp09", "mp4v", "jpeg", "mjpg", "dvh1", "dvhe":
			if n < 86 {
				return false
			}
			clear(data[50:82])
		case "gpmd", "mett", "metx", "camm", "mebx", "rtmd", "gps ", "GPMF":
			return false
		}
		data = data[n:]
	}
	return len(data) == 0
}
