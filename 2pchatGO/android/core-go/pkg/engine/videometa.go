package engine

import (
	"encoding/binary"
	"errors"
	"io"
)

// Videos and recordings in MP4 leave the device without place, time, device
// and titles. The boxes that hold them become empty space of the same size, so
// nothing moves and nothing is encoded again. Tracks stay, also those a camera
// adds for its own data.

const (
	maxMovieBox   = 24 << 20
	maxBoxDepth   = 8
	maxMovieBoxes = 1 << 16
)

func isMP4(head []byte) bool { return len(head) >= 8 && string(head[4:8]) == "ftyp" }

// mp4Cleaner passes an MP4 on without its metadata.
type mp4Cleaner struct {
	in    io.Reader
	ready []byte // to give out next
	pass  int64  // bytes to copy after that, or -1 until the end
	blank bool   // they become zeros
	err   error
}

func newMP4Cleaner(in io.Reader) io.Reader { return &mp4Cleaner{in: in} }

func (c *mp4Cleaner) Read(p []byte) (int, error) {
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
				clear(p[:n])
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
		c.next()
	}
}

// next reads the header of a top-level box.
func (c *mp4Cleaner) next() {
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
	}
	toEnd := size == 0
	if size -= int64(len(head)); !toEnd && size < 0 {
		c.err = errImage
		return
	}
	c.ready, c.blank = head, false
	switch kind {
	case "moov":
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
	case "udta", "meta", "uuid":
		copy(head[4:], "free")
		c.blank = true
	}
	c.pass = size
	if toEnd {
		c.pass = -1
	}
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
		switch string(data[4:8]) {
		case "moov", "trak", "mdia", "minf":
			if !cleanMovie(body, depth+1, count) {
				return false
			}
		case "udta", "meta", "uuid":
			copy(data[4:], "free")
			clear(body)
		case "mvhd", "tkhd", "mdhd":
			// Version and flags, then when it was made and changed.
			times := 8
			if len(body) > 0 && body[0] == 1 {
				times = 16
			}
			if len(body) < 4+times {
				return false
			}
			clear(body[4 : 4+times])
		}
		data = data[size:]
	}
	return true
}
