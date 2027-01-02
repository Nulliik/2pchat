package engine

import (
	"encoding/binary"
	"io"
	"math/bits"
)

// Older QuickTime files need not start with ftyp.
func isQuickTime(head []byte, size int64) bool {
	if len(head) < 8 {
		return false
	}
	switch string(head[4:8]) {
	case "moov", "mdat", "wide", "free", "skip", "pnot", "moof":
		// Common words like "free" can also occur in ordinary text.
		n := int64(binary.BigEndian.Uint32(head))
		if n == 1 {
			if len(head) < 16 {
				return false
			}
			n = int64(binary.BigEndian.Uint64(head[8:]))
			return n >= 16 && n <= size
		}
		return n == 0 || (n >= 8 && n <= size)
	}
	return false
}

// Only descend into known structural elements. Media chunks are opaque and
// their lengths and offsets never change. The outer bound is the source size.
func (c *videoCleaner) parent() *int64 {
	for len(c.remaining) > 0 && c.remaining[len(c.remaining)-1] == 0 {
		c.remaining = c.remaining[:len(c.remaining)-1]
	}
	if len(c.remaining) == 0 {
		var end [1]byte
		if n, err := c.in.Read(end[:]); n != 0 || err != io.EOF {
			c.err = errImage
		} else {
			c.err = io.EOF
		}
		return nil
	}
	c.elements++
	if len(c.remaining) > maxBoxDepth || c.elements > maxMovieBoxes {
		c.err = errImage
		return nil
	}
	c.blank = false
	c.fill = 0
	return &c.remaining[len(c.remaining)-1]
}

// RIFF chunks have a little-endian length and one alignment byte if odd.
// Do not inspect movi: its OpenDML indexes refer to the original offsets.
func nextAVI(c *videoCleaner) {
	left := c.parent()
	if left == nil {
		return
	}
	header := make([]byte, 8, 12)
	if _, err := io.ReadFull(c.in, header); err != nil {
		c.err = errImage
		return
	}
	n := int64(binary.LittleEndian.Uint32(header[4:]))
	padded := n + (n & 1)
	if padded+8 > *left {
		c.err = errImage
		return
	}
	*left -= 8 + padded
	kind := string(header[:4])
	if len(c.remaining) == 1 && kind != "RIFF" {
		c.err = errImage
		return
	}
	switch kind {
	case "RIFF", "LIST":
		if n < 4 || n != padded {
			c.err = errImage
			return
		}
		header = header[:12]
		if _, err := io.ReadFull(c.in, header[8:]); err != nil {
			c.err = errImage
			return
		}
		typ := string(header[8:])
		if kind == "RIFF" && typ != "AVI " && typ != "AVIX" {
			c.err = errImage
			return
		}
		switch typ {
		case "AVI ", "AVIX", "hdrl", "strl", "odml":
			c.ready = header
			c.remaining = append(c.remaining, n-4)
			return
		case "movi":
			padded -= 4
		default:
			// INFO, exif and vendor-specific lists.
			clear(header[8:])
			padded -= 4
			c.blank = true
		}
	case "JUNK", "PAD ", "IDIT", "strn", "ISFT", "ICMT", "iXML", "XMP ", "_PMX", "EXIF", "exif", "DISP":
		c.blank = true
	}
	if c.blank {
		copy(header, "JUNK")
	}
	c.ready = header
	c.pass = padded
}

// EBML uses variable-length IDs (marker retained) and sizes (marker removed).
func readVint(in io.Reader, dst []byte, id bool) (int, int64, bool) {
	if _, err := io.ReadFull(in, dst[:1]); err != nil {
		return 0, 0, false
	}
	width := bits.LeadingZeros8(dst[0]) + 1
	if width > 8 || (id && width > 4) {
		return 0, 0, false
	}
	if _, err := io.ReadFull(in, dst[1:width]); err != nil {
		return 0, 0, false
	}
	v := int64(dst[0])
	if !id {
		v &^= 1 << (8 - width)
	}
	for _, b := range dst[1:width] {
		v = v<<8 | int64(b)
	}
	if !id && v == (1<<(7*width))-1 {
		v = -1
	}
	return width, v, true
}

// Replace an entire element with Void, including a valid size field. This
// also handles a short payload whose original element ID used multiple bytes.
func (c *videoCleaner) void(size int64) {
	total := size + int64(len(c.ready))
	for width := 1; width <= 8; width++ {
		n := total - 1 - int64(width)
		if n >= (1<<(7*width))-1 {
			continue
		}
		header := c.ready
		clear(header)
		header[0] = 0xec
		value := n | (1 << (7 * width))
		for i := width; i > 0; i-- {
			header[i] = byte(value)
			value >>= 8
		}
		c.pass, c.blank = size, true
		return
	}
	c.err = errImage
}

func nextEBML(c *videoCleaner) {
	left := c.parent()
	if left == nil {
		return
	}
	head := make([]byte, 12)
	a, id, ok := readVint(c.in, head, true)
	if !ok {
		c.err = errImage
		return
	}
	b, size, ok := readVint(c.in, head[a:], false)
	header := int64(a + b)
	if !ok || *left < header {
		c.err = errImage
		return
	}
	if size < 0 {
		// A live Segment can span the rest of the file. An unknown-size
		// Cluster could conceal later tags, so don't blindly pass it through.
		if id != 0x18538067 || len(c.remaining) != 1 {
			c.err = errImage
			return
		}
		size = *left - header
	}
	if size > *left-header {
		c.err = errImage
		return
	}
	*left -= size + header
	c.ready = head[:header]
	switch id {
	case 0x18538067, 0x1549a966, 0x1654ae6b, 0xae: // Segment, Info, Tracks, TrackEntry
		c.remaining = append(c.remaining, size)
	case 0x4d80, 0x5741: // required MuxingApp and WritingApp
		c.pass, c.blank, c.fill = size, true, ' '
	case 0xbf, 0xec, // checksums no longer valid, padding
		0x1254c367, 0x1941a469, 0x1043a770, // Tags, Attachments, Chapters
		0x7ba9, 0x4461, 0x7384, 0x3c83ab, 0x3e83bb, // Title, DateUTC and filenames
		0x73a4, 0x3cb923, 0x3eb923, 0x4444, // segment identifiers
		0x536e, 0x258688, 0x3a9697, 0x3b4040: // track and codec labels
		c.void(size)
	default:
		c.pass = size
	}
}
