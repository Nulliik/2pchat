package engine

import (
	"image"
	"image/color"
	"image/draw"
	"math/rand/v2"
	"testing"
)

// decodeVP8L is an independent reader of the subset that encodeWebP writes,
// after RFC 9649.
type vp8lReader struct {
	t    *testing.T
	data []byte
	pos  int
}

func (r *vp8lReader) bits(n int) (out int) {
	r.t.Helper()
	for i := range n {
		if r.pos>>3 >= len(r.data) {
			r.t.Fatal("picture ended early")
		}
		out |= int(r.data[r.pos>>3]>>(r.pos&7)&1) << i
		r.pos++
	}
	return out
}

// vp8lCode maps a code with its length to a symbol.
type vp8lCode map[[2]int]int

func (c vp8lCode) read(r *vp8lReader) int {
	if symbol, ok := c[[2]int{0, 0}]; ok {
		return symbol
	}
	code := 0
	for length := 1; length <= 15; length++ {
		code = code<<1 | r.bits(1)
		if symbol, ok := c[[2]int{length, code}]; ok {
			return symbol
		}
	}
	r.t.Fatal("unknown code")
	return 0
}

func vp8lCodeOf(lengths []int) vp8lCode {
	c := vp8lCode{}
	used, only := 0, 0
	for symbol, l := range lengths {
		if l > 0 {
			used, only = used+1, symbol
		}
	}
	if used == 1 {
		c[[2]int{0, 0}] = only
		return c
	}
	code := 0
	for length := 1; length <= 15; length++ {
		for symbol, l := range lengths {
			if l == length {
				c[[2]int{length, code}] = symbol
				code++
			}
		}
		code <<= 1
	}
	return c
}

func (r *vp8lReader) code(size int) vp8lCode {
	if r.bits(1) == 1 {
		two, wide := r.bits(1), r.bits(1)
		lengths := make([]int, 256)
		lengths[r.bits(1+7*wide)] = 1
		if two == 1 {
			lengths[r.bits(8)] = 1
		}
		return vp8lCodeOf(lengths)
	}
	inner := make([]int, 19)
	for _, symbol := range codeLengthOrder[:4+r.bits(4)] {
		inner[symbol] = r.bits(3)
	}
	if r.bits(1) != 0 {
		r.t.Fatal("unexpected limit of symbols")
	}
	c := vp8lCodeOf(inner)
	var lengths []int
	for len(lengths) < size {
		switch symbol := c.read(r); symbol {
		case 16:
			r.t.Fatal("unexpected repeat")
		case 17:
			lengths = append(lengths, make([]int, 3+r.bits(3))...)
		case 18:
			lengths = append(lengths, make([]int, 11+r.bits(7))...)
		default:
			lengths = append(lengths, symbol)
		}
	}
	if len(lengths) != size {
		r.t.Fatal("too many code lengths")
	}
	return vp8lCodeOf(lengths)
}

func (r *vp8lReader) value(symbol int) int {
	if symbol < 4 {
		return symbol + 1
	}
	n := (symbol - 2) >> 1
	return (2+symbol&1)<<n + r.bits(n) + 1
}

func (r *vp8lReader) pixels(width, height int, main bool) []uint32 {
	if r.bits(1) != 0 || main && r.bits(1) != 0 {
		r.t.Fatal("unexpected cache or groups")
	}
	var codes [5]vp8lCode
	for i, size := range []int{280, 256, 256, 256, 40} {
		codes[i] = r.code(size)
	}
	var out []uint32
	for len(out) < width*height {
		symbol := codes[0].read(r)
		if symbol < 256 {
			red, blue, alpha := codes[1].read(r), codes[2].read(r), codes[3].read(r)
			out = append(out, uint32(alpha<<24|red<<16|symbol<<8|blue))
			continue
		}
		length := r.value(symbol - 256)
		distance := r.value(codes[4].read(r))
		switch {
		case distance > 120:
			distance -= 120
		case distance == 1:
			distance = width
		case distance == 2:
			distance = 1
		default:
			r.t.Fatal("unexpected distance")
		}
		for range length {
			out = append(out, out[len(out)-distance])
		}
	}
	if len(out) != width*height {
		r.t.Fatal("too many pixels")
	}
	return out
}

func decodeVP8L(t *testing.T, data []byte) *image.NRGBA {
	t.Helper()
	r := &vp8lReader{t: t, data: data[20:]}
	if r.bits(8) != 0x2f {
		t.Fatal("signature")
	}
	width, height := r.bits(14)+1, r.bits(14)+1
	r.bits(1)
	if r.bits(3) != 0 || r.bits(1) != 1 || r.bits(2) != 2 || r.bits(1) != 1 || r.bits(2) != 0 {
		t.Fatal("transforms")
	}
	block := r.bits(3) + 2
	wide := (width + 1<<block - 1) >> block
	modes := r.pixels(wide, (height+1<<block-1)>>block, false)
	if r.bits(1) != 0 {
		t.Fatal("another transform")
	}
	argb := r.pixels(width, height, true)
	img := image.NewNRGBA(image.Rect(0, 0, width, height))
	for y := range height {
		for x := range width {
			i := y*width + x
			from := predicted(argb, width, x, y, int(modes[y>>block*wide+x>>block]>>8&0xff))
			var sum uint32
			for shift := 0; shift < 32; shift += 8 {
				sum |= (argb[i]>>shift + from>>shift) & 0xff << shift
			}
			argb[i] = sum
			green := byte(sum >> 8)
			img.SetNRGBA(x, y, color.NRGBA{byte(sum>>16) + green, green, byte(sum) + green, byte(sum >> 24)})
		}
	}
	return img
}

func testWebP(t *testing.T, img *image.NRGBA) []byte {
	t.Helper()
	data := encodeWebP(img)
	got := decodeVP8L(t, data)
	for y := range img.Rect.Dy() {
		for x := range img.Rect.Dx() {
			want := img.NRGBAAt(x, y)
			if want.A == 0 {
				want = color.NRGBA{}
			}
			if got.NRGBAAt(x, y) != want {
				t.Fatalf("pixel %d,%d: %v, want %v", x, y, got.NRGBAAt(x, y), want)
			}
		}
	}
	return data
}

func TestEncodeWebP(t *testing.T) {
	for _, size := range [][2]int{{1, 1}, {1, 40}, {40, 1}, {2, 2}, {17, 33}, {64, 64}} {
		for seed := range 4 {
			rng := rand.New(rand.NewPCG(uint64(seed), 1))
			img := image.NewNRGBA(image.Rect(0, 0, size[0], size[1]))
			for i := range img.Pix {
				switch seed {
				case 0: // noise
					img.Pix[i] = byte(rng.Uint32())
				case 1: // a gradient
					img.Pix[i] = byte(i)
				case 2: // few colors
					img.Pix[i] = byte(rng.Uint32()%2) * 255
				}
			}
			if data := testWebP(t, img); !isWebP(data) {
				t.Fatal("not WebP")
			}
		}
	}
	// A sticker-like picture is small.
	img := image.NewNRGBA(image.Rect(0, 0, 512, 512))
	draw.Draw(img, image.Rect(40, 40, 470, 470), image.NewUniform(color.NRGBA{255, 220, 180, 255}), image.Point{}, draw.Src)
	if data := testWebP(t, img); len(data) > 4096 {
		t.Fatalf("%d bytes", len(data))
	}
}
