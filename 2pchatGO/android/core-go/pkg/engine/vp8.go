package engine

import (
	"encoding/binary"
	"image"
	"math"
)

// A lossy WebP (VP8 key frame) encoder after RFC 6386, for animated stickers:
// lossless frames of a video do not fit into a sticker. It predicts whole
// macroblocks only, which keeps it small.

type boolEncoder struct {
	out    []byte
	rng    uint32
	bottom uint32
	count  int
}

func newBoolEncoder() *boolEncoder { return &boolEncoder{rng: 255, count: 24} }

func (e *boolEncoder) carry() {
	for i := len(e.out) - 1; i >= 0; i-- {
		e.out[i]++
		if e.out[i] != 0 {
			return
		}
	}
}

func (e *boolEncoder) put(bit bool, prob uint8) {
	split := 1 + (e.rng-1)*uint32(prob)>>8
	if bit {
		e.bottom += split
		e.rng -= split
	} else {
		e.rng = split
	}
	for e.rng < 128 {
		e.rng <<= 1
		if e.bottom&(1<<31) != 0 {
			e.carry()
		}
		e.bottom <<= 1
		if e.count--; e.count == 0 {
			e.out = append(e.out, byte(e.bottom>>24))
			e.bottom &= 1<<24 - 1
			e.count = 8
		}
	}
}

func (e *boolEncoder) literal(value uint32, n int) {
	for n--; n >= 0; n-- {
		e.put(value>>n&1 != 0, 128)
	}
}

func (e *boolEncoder) flush() []byte {
	c, v := e.count, e.bottom
	if v&(1<<(32-c)) != 0 {
		e.carry()
	}
	v <<= c & 7
	for c >>= 3; c > 0; c-- {
		v <<= 8
	}
	for range 4 {
		e.out = append(e.out, byte(v>>24))
		v <<= 8
	}
	return e.out
}

// Modes of macroblock prediction.
const (
	predDC = iota
	predV
	predH
	predTM
)

// plane is one padded component of the picture.
type plane struct {
	pix    []uint8
	stride int
}

func (p plane) at(x, y int) int { return int(p.pix[y*p.stride+x]) }

// vp8Coder encodes one frame.
type vp8Coder struct {
	mbw, mbh       int
	src, rec       [3]plane
	dc, ac         [3]int // steps of Y, Y2 and UV
	tokens         []vp8Token
	counts         [4 * 8 * 3 * 11][2]uint32
	top            [][9]bool // whether blocks above had coefficients: Y 4, U 2, V 2, Y2
	left           [9]bool
	modes, uvModes []uint8
	skips          []bool
	starts         []int // of each macroblock in tokens
}

// vp8Token is one coded decision; index is negative for a fixed probability.
type vp8Token struct {
	index int16
	prob  uint8
	bit   bool
}

// encodeVP8 returns a VP8 key frame of the opaque picture. A greater step, up
// to 127, makes it smaller.
func encodeVP8(img *image.NRGBA, step int) []byte {
	width, height := img.Rect.Dx(), img.Rect.Dy()
	c := &vp8Coder{mbw: (width + 15) / 16, mbh: (height + 15) / 16}
	c.dc = [3]int{vp8DCSteps[step], vp8DCSteps[step] * 2, vp8DCSteps[min(step, 117)]}
	c.ac = [3]int{vp8ACSteps[step], max(8, vp8ACSteps[step]*155/100), vp8ACSteps[step]}
	c.convert(img)
	c.top = make([][9]bool, c.mbw)
	for y := range c.mbh {
		c.left = [9]bool{}
		for x := range c.mbw {
			c.macroblock(x, y)
		}
	}
	return c.assemble(width, height, step)
}

func (c *vp8Coder) convert(img *image.NRGBA) {
	width, height := img.Rect.Dx(), img.Rect.Dy()
	for i := range 3 {
		size := 16
		if i > 0 {
			size = 8
		}
		stride := c.mbw * size
		c.src[i] = plane{make([]uint8, stride*c.mbh*size), stride}
		c.rec[i] = plane{make([]uint8, stride*c.mbh*size), stride}
	}
	rgb := func(x, y int) (r, g, b int) {
		p := img.Pix[min(y, height-1)*img.Stride+min(x, width-1)*4:]
		return int(p[0]), int(p[1]), int(p[2])
	}
	const half = 1 << 15
	for y := range c.mbh * 16 {
		for x := range c.mbw * 16 {
			r, g, b := rgb(x, y)
			c.src[0].pix[y*c.src[0].stride+x] = uint8((16839*r + 33059*g + 6420*b + 16<<16 + half) >> 16)
		}
	}
	for y := range c.mbh * 8 {
		for x := range c.mbw * 8 {
			r, g, b := 0, 0, 0
			for i := range 4 {
				r1, g1, b1 := rgb(2*x+i&1, 2*y+i>>1)
				r, g, b = r+r1, g+g1, b+b1
			}
			const half4 = 1 << 17
			c.src[1].pix[y*c.src[1].stride+x] = clip255((-9719*r - 19081*g + 28800*b + 128<<18 + half4) >> 18)
			c.src[2].pix[y*c.src[2].stride+x] = clip255((28800*r - 24116*g - 4684*b + 128<<18 + half4) >> 18)
		}
	}
}

func clip255(v int) uint8 { return uint8(min(max(v, 0), 255)) }

// predict fills out with the prediction of a size x size block at macroblock
// mx, my of a reconstructed plane.
func (c *vp8Coder) predictBlock(p plane, mx, my, size, mode int, out []int) {
	x0, y0 := mx*size, my*size
	var above, left [16]int
	corner := 127
	for i := range size {
		above[i], left[i] = 127, 129
		if my > 0 {
			above[i] = p.at(x0+i, y0-1)
		}
		if mx > 0 {
			left[i] = p.at(x0-1, y0+i)
		}
	}
	if my > 0 {
		corner = 129
		if mx > 0 {
			corner = p.at(x0-1, y0-1)
		}
	}
	dc := 128
	if mode == predDC && (mx > 0 || my > 0) {
		sum, n := 0, 0
		for i := range size {
			if my > 0 {
				sum, n = sum+above[i], n+1
			}
			if mx > 0 {
				sum, n = sum+left[i], n+1
			}
		}
		dc = (sum + n/2) / n
	}
	for y := range size {
		for x := range size {
			v := dc
			switch mode {
			case predV:
				v = above[x]
			case predH:
				v = left[y]
			case predTM:
				v = int(clip255(left[y] + above[x] - corner))
			}
			out[y*size+x] = v
		}
	}
}

// best chooses the mode with the least difference and fills out with it.
func (c *vp8Coder) best(planes []int, mx, my, size int, out [][]int) int {
	best, bestCost := 0, -1
	try := make([]int, size*size)
	for mode := range 4 {
		cost := 0
		for _, i := range planes {
			c.predictBlock(c.rec[i], mx, my, size, mode, try)
			for y := range size {
				for x := range size {
					d := c.src[i].at(mx*size+x, my*size+y) - try[y*size+x]
					cost += max(d, -d)
				}
			}
		}
		if bestCost < 0 || cost < bestCost {
			best, bestCost = mode, cost
		}
	}
	for n, i := range planes {
		c.predictBlock(c.rec[i], mx, my, size, best, out[n])
	}
	return best
}

func (c *vp8Coder) macroblock(mx, my int) {
	var luma [256]int
	var chroma [2][64]int
	c.modes = append(c.modes, uint8(c.best([]int{0}, mx, my, 16, [][]int{luma[:]})))
	c.uvModes = append(c.uvModes, uint8(c.best([]int{1, 2}, mx, my, 8, [][]int{chroma[0][:], chroma[1][:]})))

	// Luma: sixteen blocks whose first coefficients form one more block.
	var blocks [16][16]int
	var dcs [16]int
	for n := range 16 {
		blocks[n] = c.difference(0, mx*16+n%4*4, my*16+n/4*4, luma[:], n%4*4, n/4*4, 16)
		dcs[n] = blocks[n][0]
	}
	y2 := walsh(dcs)
	any := quantize(&y2, c.dc[1], c.ac[1], 0)
	var levels [16][16]int
	for n := range 16 {
		levels[n] = blocks[n]
		any = quantize(&levels[n], c.dc[0], c.ac[0], 1) || any
	}
	var uv [8][16]int
	for n := range 8 {
		i, bx, by := n/4, n%2*4, n%4/2*4
		uv[n] = c.difference(1+i, mx*8+bx, my*8+by, chroma[i][:], bx, by, 8)
		any = quantize(&uv[n], c.dc[2], c.ac[2], 0) || any
	}

	c.starts = append(c.starts, len(c.tokens))
	c.skips = append(c.skips, !any)
	top, left := &c.top[mx], &c.left
	if !any {
		*top, *left = [9]bool{}, [9]bool{}
	} else {
		nz := c.code(1, &y2, 0, b2i(top[8])+b2i(left[8]))
		top[8], left[8] = nz, nz
		for n := range 16 {
			t, l := n%4, n/4
			nz := c.code(0, &levels[n], 1, b2i(top[t])+b2i(left[l]))
			top[t], left[l] = nz, nz
		}
		for n := range 8 {
			t, l := 4+n/4*2+n%2, 4+n/4*2+n%4/2
			nz := c.code(2, &uv[n], 0, b2i(top[t])+b2i(left[l]))
			top[t], left[l] = nz, nz
		}
	}

	// Rebuild what a decoder will see; later blocks are predicted from it.
	y2[0] *= c.dc[1]
	for i := 1; i < 16; i++ {
		y2[i] *= c.ac[1]
	}
	first := inverseWalsh(y2)
	for n := range 16 {
		dequantize(&levels[n], 0, c.ac[0])
		levels[n][0] = first[n]
		c.rebuild(0, mx*16+n%4*4, my*16+n/4*4, &levels[n], luma[:], n%4*4, n/4*4, 16)
	}
	for n := range 8 {
		i, bx, by := n/4, n%2*4, n%4/2*4
		dequantize(&uv[n], c.dc[2], c.ac[2])
		c.rebuild(1+i, mx*8+bx, my*8+by, &uv[n], chroma[i][:], bx, by, 8)
	}
}

func b2i(b bool) int {
	if b {
		return 1
	}
	return 0
}

// difference transforms a block of the source minus its prediction.
func (c *vp8Coder) difference(i, x, y int, pred []int, px, py, size int) (out [16]int) {
	var in, tmp [16]int
	for n := range 16 {
		in[n] = c.src[i].at(x+n%4, y+n/4) - pred[(py+n/4)*size+px+n%4]
	}
	for r := range 4 {
		p := in[r*4:]
		a, b, cc, d := (p[0]+p[3])*8, (p[1]+p[2])*8, (p[1]-p[2])*8, (p[0]-p[3])*8
		tmp[r*4], tmp[r*4+2] = a+b, a-b
		tmp[r*4+1] = (cc*2217 + d*5352 + 14500) >> 12
		tmp[r*4+3] = (d*2217 - cc*5352 + 7500) >> 12
	}
	for k := range 4 {
		a, b, cc, d := tmp[k]+tmp[12+k], tmp[4+k]+tmp[8+k], tmp[4+k]-tmp[8+k], tmp[k]-tmp[12+k]
		out[k], out[8+k] = (a+b+7)>>4, (a-b+7)>>4
		out[4+k] = (cc*2217+d*5352+12000)>>16 + b2i(d != 0)
		out[12+k] = (d*2217 - cc*5352 + 51000) >> 16
	}
	return out
}

func (c *vp8Coder) rebuild(i, x, y int, in *[16]int, pred []int, px, py, size int) {
	mul1 := func(a int) int { return a*20091>>16 + a }
	mul2 := func(a int) int { return a * 35468 >> 16 }
	var tmp [16]int
	for k := range 4 {
		a, b := in[k]+in[8+k], in[k]-in[8+k]
		cc, d := mul2(in[4+k])-mul1(in[12+k]), mul1(in[4+k])+mul2(in[12+k])
		tmp[k*4], tmp[k*4+1], tmp[k*4+2], tmp[k*4+3] = a+d, b+cc, b-cc, a-d
	}
	for r := range 4 {
		dc := tmp[r] + 4
		a, b := dc+tmp[8+r], dc-tmp[8+r]
		cc, d := mul2(tmp[4+r])-mul1(tmp[12+r]), mul1(tmp[4+r])+mul2(tmp[12+r])
		for k, v := range [4]int{a + d, b + cc, b - cc, a - d} {
			c.rec[i].pix[(y+r)*c.rec[i].stride+x+k] = clip255(pred[(py+r)*size+px+k] + v>>3)
		}
	}
}

func walsh(in [16]int) (out [16]int) {
	var tmp [16]int
	for r := range 4 {
		p := in[r*4:]
		a, d, cc, b := (p[0]+p[2])*4, (p[1]+p[3])*4, (p[1]-p[3])*4, (p[0]-p[2])*4
		tmp[r*4], tmp[r*4+1], tmp[r*4+2], tmp[r*4+3] = a+d+b2i(a != 0), b+cc, b-cc, a-d
	}
	for k := range 4 {
		a, d, cc, b := tmp[k]+tmp[8+k], tmp[4+k]+tmp[12+k], tmp[4+k]-tmp[12+k], tmp[k]-tmp[8+k]
		for n, v := range [4]int{a + d, b + cc, b - cc, a - d} {
			out[n*4+k] = (v + b2i(v < 0) + 3) >> 3
		}
	}
	return out
}

func inverseWalsh(in [16]int) (out [16]int) {
	var tmp [16]int
	for k := range 4 {
		a0, a1, a2, a3 := in[k]+in[12+k], in[4+k]+in[8+k], in[4+k]-in[8+k], in[k]-in[12+k]
		tmp[k], tmp[8+k], tmp[4+k], tmp[12+k] = a0+a1, a0-a1, a3+a2, a3-a2
	}
	for r := range 4 {
		p := tmp[r*4:]
		dc := p[0] + 3
		a0, a1, a2, a3 := dc+p[3], p[1]+p[2], p[1]-p[2], dc-p[3]
		out[r*4], out[r*4+1], out[r*4+2], out[r*4+3] = (a0+a1)>>3, (a3+a2)>>3, (a0-a1)>>3, (a3-a2)>>3
	}
	return out
}

// quantize divides by the steps and reports whether anything remains. The
// coefficients before first are cleared.
func quantize(block *[16]int, dc, ac, first int) bool {
	any := false
	for i := range block {
		if i < first {
			block[i] = 0
			continue
		}
		step, round := ac, ac*21/64
		if i == 0 {
			step, round = dc, dc*26/64
		}
		v := min((max(block[i], -block[i])+round)/step, 2047)
		if block[i] < 0 {
			v = -v
		}
		block[i] = v
		any = any || v != 0
	}
	return any
}

func dequantize(block *[16]int, dc, ac int) {
	block[0] *= dc
	for i := 1; i < 16; i++ {
		block[i] *= ac
	}
}

var (
	vp8Zigzag = [16]int{0, 1, 4, 8, 5, 2, 3, 6, 9, 12, 13, 10, 7, 11, 14, 15}
	vp8Bands  = [17]int{0, 1, 2, 3, 6, 4, 5, 6, 6, 6, 6, 6, 6, 6, 6, 7, 7}
	// Extra bits of large coefficients, from their base value on.
	vp8Cats = []struct {
		base  int
		probs []uint8
	}{
		{5, []uint8{159}},
		{7, []uint8{165, 145}},
		{11, []uint8{173, 148, 140}},
		{19, []uint8{176, 155, 140, 135}},
		{35, []uint8{180, 157, 141, 134, 130}},
		{67, []uint8{254, 254, 243, 230, 196, 177, 153, 140, 133, 130, 129}},
	}
)

// code records the tokens of a block and reports whether it has any.
func (c *vp8Coder) code(kind int, block *[16]int, first, ctx int) bool {
	last := -1
	for i := first; i < 16; i++ {
		if block[vp8Zigzag[i]] != 0 {
			last = i
		}
	}
	base := 0
	bit := func(node int, value bool) {
		c.counts[base+node][b2i(value)]++
		c.tokens = append(c.tokens, vp8Token{index: int16(base + node), bit: value})
	}
	fixed := func(prob uint8, value bool) {
		c.tokens = append(c.tokens, vp8Token{index: -1, prob: prob, bit: value})
	}
	afterZero := false
	for i := first; i < 16; i++ {
		base = ((kind*8+vp8Bands[i])*3 + ctx) * 11
		if !afterZero {
			bit(0, i <= last)
			if i > last {
				return last >= 0
			}
		}
		value := block[vp8Zigzag[i]]
		size := max(value, -value)
		bit(1, size > 0)
		if afterZero = size == 0; afterZero {
			ctx = 0
			continue
		}
		bit(2, size > 1)
		if ctx = min(size, 2); size > 1 {
			c.large(size, bit, fixed)
		}
		fixed(128, value < 0)
	}
	return last >= 0
}

func (c *vp8Coder) large(size int, bit func(int, bool), fixed func(uint8, bool)) {
	bit(3, size > 4)
	if size <= 4 {
		if bit(4, size > 2); size > 2 {
			bit(5, size > 3)
		}
		return
	}
	cat := 0
	for cat < 5 && size >= vp8Cats[cat+1].base {
		cat++
	}
	if bit(6, cat > 1); cat <= 1 {
		bit(7, cat == 1)
	} else if bit(8, cat > 3); cat <= 3 {
		bit(9, cat == 3)
	} else {
		bit(10, cat == 5)
	}
	probs := vp8Cats[cat].probs
	for i, prob := range probs {
		fixed(prob, (size-vp8Cats[cat].base)>>(len(probs)-1-i)&1 != 0)
	}
}

// assemble writes the frame with probabilities that suit its tokens.
func (c *vp8Coder) assemble(width, height, step int) []byte {
	head := newBoolEncoder()
	head.literal(0, 2) // color space, clamping
	head.literal(0, 1) // no segments
	head.literal(0, 1) // normal loop filter
	head.literal(uint32(min(step/3, 40)), 6)
	head.literal(0, 3) // sharpness
	head.literal(0, 1) // no filter adjustments
	head.literal(0, 2) // one token partition
	head.literal(uint32(step), 7)
	head.literal(0, 5) // the same step everywhere
	head.literal(0, 1) // probabilities are for this frame
	probs := vp8CoefProbs
	for i, n := range c.counts {
		total := n[0] + n[1]
		now := probs[i]
		if total > 0 {
			now = uint8(min(max((n[0]*255+total/2)/total, 1), 255))
		}
		update := total > 0 && now != probs[i] &&
			vp8Cost(n, probs[i])+vp8Bit(vp8CoefUpdateProbs[i], false) >
				vp8Cost(n, now)+vp8Bit(vp8CoefUpdateProbs[i], true)+8*256
		head.put(update, vp8CoefUpdateProbs[i])
		if update {
			head.literal(uint32(now), 8)
			probs[i] = now
		}
	}
	skipped := 0
	for _, skip := range c.skips {
		skipped += b2i(skip)
	}
	skipProb := uint8(min(max((len(c.skips)-skipped)*255/len(c.skips), 1), 255))
	head.literal(1, 1)
	head.literal(uint32(skipProb), 8)
	body := newBoolEncoder()
	for i, skip := range c.skips {
		head.put(skip, skipProb)
		mode := c.modes[i]
		head.put(true, 145)
		head.put(mode >= predH, 156)
		if mode >= predH {
			head.put(mode == predTM, 128)
		} else {
			head.put(mode == predV, 163)
		}
		if uv := c.uvModes[i]; uv == predDC {
			head.put(false, 142)
		} else {
			head.put(true, 142)
			head.put(uv != predV, 114)
			if uv != predV {
				head.put(uv == predTM, 183)
			}
		}
	}
	for _, t := range c.tokens {
		prob := t.prob
		if t.index >= 0 {
			prob = probs[t.index]
		}
		body.put(t.bit, prob)
	}
	first := head.flush()
	tag := uint32(len(first))<<5 | 1<<4
	out := []byte{byte(tag), byte(tag >> 8), byte(tag >> 16), 0x9d, 0x01, 0x2a}
	out = binary.LittleEndian.AppendUint16(out, uint16(width))
	out = binary.LittleEndian.AppendUint16(out, uint16(height))
	return append(append(out, first...), body.flush()...)
}

// vp8Bit is the cost of a decision in 1/256 bit.
func vp8Bit(prob uint8, bit bool) uint64 {
	if bit {
		return vp8Costs[256-int(prob)]
	}
	return vp8Costs[prob]
}

func vp8Cost(n [2]uint32, prob uint8) uint64 {
	return uint64(n[0])*vp8Bit(prob, false) + uint64(n[1])*vp8Bit(prob, true)
}

// vp8Costs[p] is -log2(p/256) in 1/256 bit.
var vp8Costs = func() (out [257]uint64) {
	for p := 1; p <= 256; p++ {
		out[p] = uint64(-math.Log2(float64(p)/256) * 256)
	}
	return out
}()
