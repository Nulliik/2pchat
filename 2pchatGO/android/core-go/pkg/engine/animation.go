package engine

import (
	"bytes"
	"encoding/binary"
	"image"
)

// Animated stickers: frames that the application decoded from a GIF, a WebP or
// a video become one animated WebP within the sticker limits.

const (
	maxAnimationFrames = 100
	maxAnimationSide   = 320 // larger ones would not fit at a reasonable quality
)

// Animation collects the frames of one sticker.
type Animation struct {
	width, height int
	frames        []animationFrame
	millis        int
}

type animationFrame struct {
	img    *image.NRGBA
	millis int
}

// Add appends a frame of straight RGBA pixels. It reports whether another one
// may follow.
func (a *Animation) Add(rgba []byte, width, height, millis int) (bool, error) {
	if width < 1 || height < 1 || width > maxAnimationSide || height > maxAnimationSide ||
		len(rgba) != 4*width*height || millis < 1 {
		return false, ErrFile
	}
	if len(a.frames) == 0 {
		a.width, a.height = width, height
	}
	if width != a.width || height != a.height || len(a.frames) >= maxAnimationFrames || a.millis >= maxStickerMillis {
		return false, ErrFile
	}
	millis = min(millis, maxStickerMillis-a.millis)
	a.millis += millis
	if n := len(a.frames); n > 0 && bytes.Equal(a.frames[n-1].img.Pix, rgba) {
		a.frames[n-1].millis += millis
	} else {
		a.frames = append(a.frames, animationFrame{
			&image.NRGBA{Pix: bytes.Clone(rgba), Stride: 4 * width, Rect: image.Rect(0, 0, width, height)}, millis,
		})
	}
	return len(a.frames) < maxAnimationFrames && a.millis < maxStickerMillis, nil
}

// Encode returns the best animation that fits into a sticker.
func (a *Animation) Encode() ([]byte, error) {
	if len(a.frames) == 0 {
		return nil, ErrFile
	}
	frames := a.frames
	for {
		for _, step := range []int{10, 24, 44, 70, 100} {
			if out := encodeAnimation(frames, a.width, a.height, step); out != nil && validSticker(out) {
				return out, nil
			}
		}
		if len(frames) < 4 {
			return nil, ErrFile
		}
		// Half the frames, each twice as long.
		var half []animationFrame
		for i := 0; i < len(frames); i += 2 {
			f := frames[i]
			if i+1 < len(frames) {
				f.millis += frames[i+1].millis
			}
			half = append(half, f)
		}
		frames = half
	}
}

// encodeAnimation returns nil if the result is too large.
func encodeAnimation(frames []animationFrame, width, height, step int) []byte {
	u24 := func(out []byte, v int) []byte { return append(out, byte(v), byte(v>>8), byte(v>>16)) }
	out := append([]byte("RIFF\x00\x00\x00\x00WEBPVP8X\x0a\x00\x00\x00"), 0x12, 0, 0, 0)
	out = u24(u24(out, width-1), height-1)
	out = append(out, "ANIM\x06\x00\x00\x00\x00\x00\x00\x00\x00\x00"...)
	for i, frame := range frames {
		// Only the part that changed.
		area := frame.img.Rect
		if i > 0 {
			area = changedArea(frames[i-1].img, frame.img)
		}
		part := frame.img.SubImage(area).(*image.NRGBA)
		data := encodeFramePart(part, step)
		out = append(out, "ANMF"...)
		out = binary.LittleEndian.AppendUint32(out, uint32(16+len(data)))
		out = u24(u24(out, area.Min.X/2), area.Min.Y/2)
		out = u24(u24(out, area.Dx()-1), area.Dy()-1)
		out = u24(out, frame.millis)
		out = append(out, 2) // replaces what was there and stays
		out = append(out, data...)
		if len(out) > maxStickerAnimated {
			return nil
		}
	}
	binary.LittleEndian.PutUint32(out[4:], uint32(len(out)-8))
	return out
}

func changedArea(before, now *image.NRGBA) image.Rectangle {
	area := image.Rectangle{}
	for y := range now.Rect.Dy() {
		a, b := before.Pix[y*before.Stride:][:before.Stride], now.Pix[y*now.Stride:][:now.Stride]
		if bytes.Equal(a, b) {
			continue
		}
		left, right := 0, len(a)-1
		for a[left] == b[left] {
			left++
		}
		for a[right] == b[right] {
			right--
		}
		area = area.Union(image.Rect(left/4, y, right/4+1, y+1))
	}
	if area.Empty() {
		return image.Rect(0, 0, 1, 1)
	}
	area.Min.X &^= 1 // positions are stored in pairs of pixels
	area.Min.Y &^= 1
	return area
}

// encodeFramePart returns the image chunks of a frame.
func encodeFramePart(img *image.NRGBA, step int) []byte {
	flat := image.NewNRGBA(image.Rect(0, 0, img.Rect.Dx(), img.Rect.Dy()))
	alpha := make([]uint32, flat.Rect.Dx()*flat.Rect.Dy())
	opaque := true
	colors := map[[4]byte]struct{}{}
	for y := range flat.Rect.Dy() {
		row := flat.Pix[y*flat.Stride:][:flat.Stride]
		copy(row, img.Pix[y*img.Stride:])
		for x := range flat.Rect.Dx() {
			p := row[x*4 : x*4+4]
			if p[3] == 0 {
				p[0], p[1], p[2] = 0, 0, 0
			}
			opaque = opaque && p[3] == 255
			alpha[y*flat.Rect.Dx()+x] = uint32(p[3]) << 8
			if len(colors) <= 256 {
				colors[[4]byte(p)] = struct{}{}
			}
		}
	}
	lossy := []byte(nil)
	if !opaque {
		// The alpha is a lossless picture without a header.
		w := &bitWriter{}
		w.put(0, 1)
		writePixels(w, alpha, flat.Rect.Dx(), true)
		lossy = webpChunk(lossy, "ALPH", append([]byte{1}, w.flush()...))
	}
	lossy = webpChunk(lossy, "VP8 ", encodeVP8(flat, step))
	// Drawings with few colors are often smaller, and sharper, without loss.
	if len(colors) <= 256 {
		if exact := encodeWebP(flat)[12:]; len(exact) <= len(lossy) {
			return exact
		}
	}
	return lossy
}

func webpChunk(out []byte, kind string, data []byte) []byte {
	out = append(out, kind...)
	out = binary.LittleEndian.AppendUint32(out, uint32(len(data)))
	out = append(out, data...)
	if len(data)&1 == 1 {
		out = append(out, 0)
	}
	return out
}
