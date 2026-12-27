package engine

import (
	"bytes"
	"encoding/binary"
	"errors"
	"hash/crc32"
)

// Pictures leave the device without the metadata cameras and editors add:
// place, time, device, thumbnails, comments and appended data. The pixels are
// not encoded again. Orientation and color profile stay, because without them
// a picture looks wrong.

var errImage = errors.New("damaged picture")

// withoutMetadata returns the cleaned picture, or ok=false if data is not a
// JPEG, PNG or WebP. A damaged picture is an error: it could hide metadata.
func withoutMetadata(data []byte) (clean []byte, ok bool, err error) {
	switch {
	case isJPEG(data):
		clean, err = cleanJPEG(data)
	case isPNG(data):
		clean, err = cleanPNG(data)
	case isWebP(data):
		clean, err = cleanWebP(data)
	default:
		return nil, false, nil
	}
	return clean, true, err
}

func isJPEG(data []byte) bool { return bytes.HasPrefix(data, []byte{0xff, 0xd8, 0xff}) }

func isPNG(data []byte) bool { return bytes.HasPrefix(data, []byte("\x89PNG\r\n\x1a\n")) }

func isWebP(data []byte) bool {
	return len(data) >= 12 && string(data[:4]) == "RIFF" && string(data[8:12]) == "WEBP"
}

// isPicture recognizes a picture from the first bytes of a file.
func isPicture(head []byte) bool { return isJPEG(head) || isPNG(head) || isWebP(head) }

// These formats need a platform decoder. Never send the original if the
// client did not convert it, including on forwarding. HEIF also uses ftyp,
// but removing its entire meta box as for MP4 would break the picture.
func needsPhotoDecoder(head []byte) bool {
	if len(head) >= 18 && string(head[:2]) == "BM" {
		switch binary.LittleEndian.Uint32(head[14:]) {
		case 12, 16, 40, 52, 56, 64, 108, 124:
			return true
		}
	}
	if len(head) >= 12 && isMP4(head) {
		switch string(head[8:12]) {
		case "heic", "heix", "hevc", "hevx", "heim", "heis", "hevm", "hevs", "mif1", "msf1", "avif", "avis":
			return true
		}
	}
	return false
}

func cleanJPEG(data []byte) ([]byte, error) {
	out := append(make([]byte, 0, len(data)), 0xff, 0xd8)
	orientation := jpegOrientation(data)
	if orientation > 1 {
		out = append(out, exifOrientation(orientation)...)
	}
	pos := 2
	for {
		// Markers may be preceded by fill bytes.
		if pos >= len(data) || data[pos] != 0xff {
			return nil, errImage
		}
		for pos < len(data) && data[pos] == 0xff {
			pos++
		}
		if pos >= len(data) {
			return nil, errImage
		}
		marker := data[pos]
		pos++
		switch {
		case marker == 0xd9: // end: whatever follows is not the picture
			return append(out, 0xff, 0xd9), nil
		case marker == 0x01 || marker >= 0xd0 && marker <= 0xd7:
			out = append(out, 0xff, marker)
			continue
		case marker == 0x00 || marker == 0xd8:
			return nil, errImage
		}
		if pos+2 > len(data) {
			return nil, errImage
		}
		size := int(binary.BigEndian.Uint16(data[pos:]))
		if size < 2 || pos+size > len(data) {
			return nil, errImage
		}
		segment := data[pos : pos+size]
		pos += size
		if jpegKeeps(marker, segment[2:]) {
			out = append(append(out, 0xff, marker), segment...)
		}
		if marker != 0xda {
			continue
		}
		// Entropy-coded data until the next real marker.
		start := pos
		for pos < len(data) {
			if data[pos] == 0xff && pos+1 < len(data) && data[pos+1] != 0 && (data[pos+1] < 0xd0 || data[pos+1] > 0xd7) &&
				data[pos+1] != 0xff {
				break
			}
			pos++
		}
		out = append(out, data[start:pos]...)
	}
}

// jpegKeeps reports whether a segment belongs to the picture itself.
func jpegKeeps(marker byte, body []byte) bool {
	switch {
	case marker == 0xe0: // JFIF density, without a thumbnail
		return bytes.HasPrefix(body, []byte("JFIF\x00")) && len(body) == 14 && body[12] == 0 && body[13] == 0
	case marker == 0xe2:
		return bytes.HasPrefix(body, []byte("ICC_PROFILE\x00"))
	case marker == 0xee: // color transform
		return bytes.HasPrefix(body, []byte("Adobe")) && len(body) == 12
	case marker >= 0xe1 && marker <= 0xef, marker == 0xfe:
		return false
	}
	return true
}

// jpegOrientation reads the Exif orientation, or 1.
func jpegOrientation(data []byte) uint16 {
	for pos := 2; pos+4 <= len(data) && data[pos] == 0xff; {
		marker := data[pos+1]
		if marker == 0xff {
			pos++
			continue
		}
		size := int(binary.BigEndian.Uint16(data[pos+2:]))
		if marker == 0xda || size < 2 || pos+2+size > len(data) {
			return 1
		}
		if body := data[pos+4 : pos+2+size]; marker == 0xe1 && bytes.HasPrefix(body, []byte("Exif\x00\x00")) {
			return tiffOrientation(body[6:])
		}
		pos += 2 + size
	}
	return 1
}

func tiffOrientation(tiff []byte) uint16 {
	if len(tiff) < 8 {
		return 1
	}
	var order binary.ByteOrder = binary.BigEndian
	if string(tiff[:2]) == "II" {
		order = binary.LittleEndian
	}
	offset := int64(order.Uint32(tiff[4:]))
	if offset+2 > int64(len(tiff)) {
		return 1
	}
	count := int64(order.Uint16(tiff[offset:]))
	for i := range count {
		at := offset + 2 + i*12
		if at+12 > int64(len(tiff)) {
			return 1
		}
		if order.Uint16(tiff[at:]) == 0x0112 {
			if value := order.Uint16(tiff[at+8:]); value >= 1 && value <= 8 {
				return value
			}
			return 1
		}
	}
	return 1
}

// exifOrientation is an APP1 segment with the orientation only.
func exifOrientation(value uint16) []byte {
	body := append([]byte("Exif\x00\x00"), orientationTIFF(value)...)
	head := binary.BigEndian.AppendUint16([]byte{0xff, 0xe1}, uint16(len(body)+2))
	return append(head, body...)
}

func orientationTIFF(value uint16) []byte {
	body := []byte("MM\x00\x2a\x00\x00\x00\x08\x00\x01\x01\x12\x00\x03\x00\x00\x00\x01")
	body = binary.BigEndian.AppendUint16(body, value)
	body = append(body, 0, 0, 0, 0, 0, 0)
	return body
}

func cleanPNG(data []byte) ([]byte, error) {
	out := append(make([]byte, 0, len(data)), data[:8]...)
	seenExif := false
	for pos := 8; ; {
		if pos+12 > len(data) {
			return nil, errImage
		}
		size := int64(binary.BigEndian.Uint32(data[pos:]))
		end := int64(pos) + 12 + size
		if end > int64(len(data)) {
			return nil, errImage
		}
		kind := string(data[pos+4 : pos+8])
		// Keep only display data, including animation and color information.
		switch kind {
		case "IHDR", "PLTE", "IDAT", "tRNS", "gAMA", "cHRM", "iCCP", "sRGB", "sBIT", "bKGD", "pHYs", "cICP", "mDCv", "cLLi", "acTL", "fcTL", "fdAT":
			out = append(out, data[pos:end]...)
		case "eXIf":
			if seenExif {
				return nil, errImage
			}
			seenExif = true
			if value := tiffOrientation(data[pos+8 : end-4]); value > 1 {
				body := orientationTIFF(value)
				out = binary.BigEndian.AppendUint32(out, uint32(len(body)))
				start := len(out)
				out = append(out, "eXIf"...)
				out = append(out, body...)
				out = binary.BigEndian.AppendUint32(out, crc32.ChecksumIEEE(out[start:]))
			}
		case "IEND":
			if size != 0 {
				return nil, errImage
			}
			return append(out, data[pos:end]...), nil
		default:
			if kind[0]&0x20 == 0 {
				return nil, errImage
			}
		}
		pos = int(end)
	}
}

func cleanWebP(data []byte) ([]byte, error) {
	out := append(make([]byte, 0, len(data)), data[:12]...)
	total := int64(binary.LittleEndian.Uint32(data[4:])) + 8
	flags := -1
	var orientation uint16
	if total < 12 || total > int64(len(data)) {
		return nil, errImage
	}
	for pos := int64(12); pos < total; {
		if pos+8 > total {
			return nil, errImage
		}
		size := int64(binary.LittleEndian.Uint32(data[pos+4:]))
		end := pos + 8 + size + size&1
		if end > total {
			return nil, errImage
		}
		switch kind := string(data[pos : pos+4]); kind {
		case "EXIF":
			body := bytes.TrimPrefix(data[pos+8:pos+8+size], []byte("Exif\x00\x00"))
			orientation = tiffOrientation(body)
		case "VP8 ", "VP8L", "ALPH", "ANIM", "ANMF", "ICCP":
			out = append(out, data[pos:end]...)
		case "VP8X":
			flags = len(out) + 8
			if size != 10 {
				return nil, errImage
			}
			chunk := bytes.Clone(data[pos:end])
			chunk[8] &^= 0x08 | 0x04 // no Exif, no XMP
			out = append(out, chunk...)
		}
		pos = end
	}
	if flags >= 0 && orientation > 1 {
		out[flags] |= 0x08
		body := orientationTIFF(orientation)
		out = append(out, "EXIF"...)
		out = binary.LittleEndian.AppendUint32(out, uint32(len(body)))
		out = append(out, body...)
	}
	binary.LittleEndian.PutUint32(out[4:], uint32(len(out)-8))
	return out, nil
}
