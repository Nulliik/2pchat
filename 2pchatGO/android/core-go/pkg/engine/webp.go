package engine

import (
	"container/heap"
	"encoding/binary"
	"image"
	"image/draw"
	"math/bits"
)

// A lossless WebP (VP8L) encoder: the Kotlin client accepts stickers only as
// WebP, and neither Go nor Flutter can write it.

const (
	webpBlockBits = 4 // predictor blocks of 16x16 pixels
	webpMaxMatch  = 4096
	webpMinMatch  = 4
	webpLengths   = 24
	webpDistances = 40
)

type bitWriter struct {
	out  []byte
	acc  uint64
	used uint
}

func (w *bitWriter) put(value uint32, n uint) {
	w.acc |= uint64(value) << w.used
	for w.used += n; w.used >= 8; w.used -= 8 {
		w.out = append(w.out, byte(w.acc))
		w.acc >>= 8
	}
}

func (w *bitWriter) flush() []byte {
	if w.used > 0 {
		w.out = append(w.out, byte(w.acc))
		w.acc, w.used = 0, 0
	}
	return w.out
}

// encodeWebP returns img as a lossless WebP picture.
func encodeWebP(img image.Image) []byte {
	b := img.Bounds()
	width, height := b.Dx(), b.Dy()
	rgba := image.NewNRGBA(image.Rect(0, 0, width, height))
	draw.Draw(rgba, rgba.Bounds(), img, b.Min, draw.Src)
	argb := make([]uint32, width*height)
	alpha := uint32(0)
	for i := range argb {
		p := rgba.Pix[i*4 : i*4+4]
		if p[3] != 255 {
			alpha = 1
		}
		if p[3] == 0 {
			continue // an invisible color is not worth a bit, and may be a leftover
		}
		// Subtract green.
		argb[i] = uint32(p[3])<<24 | uint32(p[0]-p[1])<<16 | uint32(p[1])<<8 | uint32(p[2]-p[1])
	}

	w := &bitWriter{}
	w.put(0x2f, 8)
	w.put(uint32(width-1), 14)
	w.put(uint32(height-1), 14)
	w.put(alpha, 1)
	w.put(0, 3)
	w.put(1|2<<1, 3) // transform: subtract green
	w.put(1|0<<1, 3) // transform: predictor
	w.put(webpBlockBits-2, 3)
	modes, residual := predict(argb, width, height)
	writePixels(w, modes, (width+1<<webpBlockBits-1)>>webpBlockBits, false)
	w.put(0, 1) // no more transforms
	writePixels(w, residual, width, true)

	data := w.flush()
	size := len(data)
	if size&1 == 1 {
		data = append(data, 0)
	}
	out := append(make([]byte, 0, 20+len(data)), "RIFF"...)
	out = binary.LittleEndian.AppendUint32(out, uint32(12+len(data)))
	out = append(out, "WEBPVP8L"...)
	out = binary.LittleEndian.AppendUint32(out, uint32(size))
	return append(out, data...)
}

// predict chooses a predictor for each block and returns the choice and what
// remains of the pixels.
func predict(argb []uint32, width, height int) (modes, residual []uint32) {
	blocksWide := (width + 1<<webpBlockBits - 1) >> webpBlockBits
	blocksHigh := (height + 1<<webpBlockBits - 1) >> webpBlockBits
	modes = make([]uint32, blocksWide*blocksHigh)
	residual = make([]uint32, len(argb))
	for by := range blocksHigh {
		for bx := range blocksWide {
			x1 := min((bx+1)<<webpBlockBits, width)
			y1 := min((by+1)<<webpBlockBits, height)
			best, bestCost := 0, -1
			for mode := range 14 {
				cost := 0
				for y := by << webpBlockBits; y < y1; y++ {
					for x := bx << webpBlockBits; x < x1; x++ {
						diff := subPixels(argb[y*width+x], predicted(argb, width, x, y, mode))
						for ; diff != 0; diff >>= 8 {
							value := int(int8(diff))
							cost += max(value, -value)
						}
					}
				}
				if bestCost < 0 || cost < bestCost {
					best, bestCost = mode, cost
				}
			}
			modes[by*blocksWide+bx] = 0xff000000 | uint32(best)<<8
			for y := by << webpBlockBits; y < y1; y++ {
				for x := bx << webpBlockBits; x < x1; x++ {
					residual[y*width+x] = subPixels(argb[y*width+x], predicted(argb, width, x, y, best))
				}
			}
		}
	}
	return modes, residual
}

func predicted(argb []uint32, width, x, y, mode int) uint32 {
	i := y*width + x
	switch {
	case i == 0:
		return 0xff000000
	case y == 0:
		return argb[i-1]
	case x == 0:
		return argb[i-width]
	}
	left, top, topLeft := argb[i-1], argb[i-width], argb[i-width-1]
	topRight := argb[i-width+1] // the first pixel of this row for the last column
	switch mode {
	case 1:
		return left
	case 2:
		return top
	case 3:
		return topRight
	case 4:
		return topLeft
	case 5:
		return average(average(left, topRight), top)
	case 6:
		return average(left, topLeft)
	case 7:
		return average(left, top)
	case 8:
		return average(topLeft, top)
	case 9:
		return average(top, topRight)
	case 10:
		return average(average(left, topLeft), average(top, topRight))
	case 11:
		dist := func(a, b uint32) (sum int) {
			for shift := 0; shift < 32; shift += 8 {
				d := int(a>>shift&0xff) - int(b>>shift&0xff)
				sum += max(d, -d)
			}
			return sum
		}
		if dist(top, topLeft) < dist(left, topLeft) {
			return left
		}
		return top
	case 12:
		return perChannel(func(shift int) int {
			return channel(left, shift) + channel(top, shift) - channel(topLeft, shift)
		})
	case 13:
		avg := average(left, top)
		return perChannel(func(shift int) int {
			a := channel(avg, shift)
			return a + (a-channel(topLeft, shift))/2
		})
	}
	return 0xff000000
}

func channel(p uint32, shift int) int { return int(p >> shift & 0xff) }

func perChannel(value func(shift int) int) (out uint32) {
	for shift := 0; shift < 32; shift += 8 {
		out |= uint32(max(0, min(255, value(shift)))) << shift
	}
	return out
}

func average(a, b uint32) uint32 { return (a^b)&0xfefefefe>>1 + a&b }

func subPixels(a, b uint32) uint32 {
	high := 0x00ff00ff + a&0xff00ff00 - b&0xff00ff00
	low := 0xff00ff00 + a&0x00ff00ff - b&0x00ff00ff
	return high&0xff00ff00 | low&0x00ff00ff
}

// A token is one pixel, or a copy of length pixels.
type webpToken struct {
	argb     uint32
	length   int // 0 for a pixel
	distance int // distance code
}

func tokens(argb []uint32, width int) []webpToken {
	out := make([]webpToken, 0, len(argb))
	last := make(map[uint64]int, len(argb))
	key := func(i int) uint64 {
		return (uint64(argb[i])<<32|uint64(argb[i+1]))*0x9e3779b97f4a7c15 ^
			(uint64(argb[i+2])<<32|uint64(argb[i+3]))*0xc2b2ae3d27d4eb4f
	}
	match := func(i, from int) int {
		n := 0
		for from >= 0 && i+n < len(argb) && n < webpMaxMatch && argb[i+n] == argb[from+n] {
			n++
		}
		return n
	}
	for i := 0; i < len(argb); {
		length, distance := match(i, i-1), 2
		if width > 1 {
			if n := match(i, i-width); n > length {
				length, distance = n, 1
			}
		}
		if i+webpMinMatch <= len(argb) {
			if from, ok := last[key(i)]; ok && i-from <= 1<<20-120 {
				if n := match(i, from); n > length {
					length, distance = n, i-from+120
				}
			}
		}
		if length < webpMinMatch {
			out = append(out, webpToken{argb: argb[i]})
			length = 1
		} else {
			out = append(out, webpToken{length: length, distance: distance})
		}
		for end := i + length; i < end; i++ {
			if i+webpMinMatch <= len(argb) {
				last[key(i)] = i
			}
		}
	}
	return out
}

// prefixOf splits a length or distance into its symbol and extra bits.
func prefixOf(value int) (symbol int, extra uint32, n uint) {
	value--
	if value < 2 {
		return value, 0, 0
	}
	high := uint(bits.Len(uint(value)) - 1)
	second := value >> (high - 1) & 1
	n = high - 1
	return 2*int(high) + second, uint32(value) & (1<<n - 1), n
}

// writePixels writes an entropy-coded image. main is the picture itself, which
// also says that it has no further prefix codes.
func writePixels(w *bitWriter, argb []uint32, width int, main bool) {
	list := tokens(argb, width)
	green := make([]int, 256+webpLengths)
	red, blue, alpha := make([]int, 256), make([]int, 256), make([]int, 256)
	distance := make([]int, webpDistances)
	for _, t := range list {
		if t.length == 0 {
			green[t.argb>>8&0xff]++
			red[t.argb>>16&0xff]++
			blue[t.argb&0xff]++
			alpha[t.argb>>24]++
			continue
		}
		symbol, _, _ := prefixOf(t.length)
		green[256+symbol]++
		symbol, _, _ = prefixOf(t.distance)
		distance[symbol]++
	}
	w.put(0, 1) // no color cache
	if main {
		w.put(0, 1) // one group of prefix codes
	}
	var codes [5]prefixCode
	for i, counts := range [][]int{green, red, blue, alpha, distance} {
		codes[i] = newPrefixCode(counts, 15)
		codes[i].write(w)
	}
	for _, t := range list {
		if t.length == 0 {
			codes[0].put(w, int(t.argb>>8&0xff))
			codes[1].put(w, int(t.argb>>16&0xff))
			codes[2].put(w, int(t.argb&0xff))
			codes[3].put(w, int(t.argb>>24))
			continue
		}
		symbol, extra, n := prefixOf(t.length)
		codes[0].put(w, 256+symbol)
		w.put(extra, n)
		symbol, extra, n = prefixOf(t.distance)
		codes[4].put(w, symbol)
		w.put(extra, n)
	}
}

// prefixCode is a canonical Huffman code. A code with a single symbol takes no
// bits.
type prefixCode struct {
	lengths []int
	codes   []uint32
	used    []int
}

func newPrefixCode(counts []int, limit int) prefixCode {
	c := prefixCode{lengths: make([]int, len(counts)), codes: make([]uint32, len(counts))}
	for symbol, n := range counts {
		if n > 0 {
			c.used = append(c.used, symbol)
		}
	}
	if len(c.used) < 2 {
		return c
	}
	// Raising the rare counts flattens the tree until it fits.
	for floor := 1; ; floor *= 2 {
		if huffmanLengths(counts, floor, c.lengths) <= limit {
			break
		}
	}
	code := uint32(0)
	for length := 1; length <= limit; length++ {
		for symbol, l := range c.lengths {
			if l == length {
				c.codes[symbol] = bits.Reverse32(code) >> (32 - length)
				code++
			}
		}
		code <<= 1
	}
	return c
}

func (c *prefixCode) put(w *bitWriter, symbol int) { w.put(c.codes[symbol], uint(c.lengths[symbol])) }

// codeLengthOrder is the order in which lengths of the code lengths are stored.
var codeLengthOrder = [19]int{17, 18, 0, 1, 2, 3, 4, 5, 16, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15}

func (c *prefixCode) write(w *bitWriter) {
	if len(c.used) < 2 && (len(c.used) == 0 || c.used[0] < 256) {
		symbol := uint32(0)
		if len(c.used) == 1 {
			symbol = uint32(c.used[0])
		}
		w.put(1|0<<1|1<<2, 3) // simple, one symbol, of eight bits
		w.put(symbol, 8)
		return
	}
	// Runs of zeros are shortened, other lengths are written one by one.
	type item struct {
		symbol int
		extra  uint32
		n      uint
	}
	var items []item
	for i := 0; i < len(c.lengths); {
		run := 0
		for i+run < len(c.lengths) && c.lengths[i+run] == 0 && run < 138 {
			run++
		}
		switch {
		case run >= 11:
			items = append(items, item{18, uint32(run - 11), 7})
		case run >= 3:
			items = append(items, item{17, uint32(run - 3), 3})
		default:
			items = append(items, item{symbol: c.lengths[i]})
			run = 1
		}
		i += run
	}
	counts := make([]int, 19)
	for _, it := range items {
		counts[it.symbol]++
	}
	inner := newPrefixCode(counts, 7)
	lengths := append([]int(nil), inner.lengths...)
	if len(inner.used) == 1 {
		lengths[inner.used[0]] = 1
	}
	n := 19
	for n > 4 && lengths[codeLengthOrder[n-1]] == 0 {
		n--
	}
	w.put(0, 1)
	w.put(uint32(n-4), 4)
	for _, symbol := range codeLengthOrder[:n] {
		w.put(uint32(lengths[symbol]), 3)
	}
	w.put(0, 1) // all symbols follow
	for _, it := range items {
		inner.put(w, it.symbol)
		w.put(it.extra, it.n)
	}
}

type huffmanNode struct {
	count, order, symbol int
	left, right          *huffmanNode
}

type huffmanHeap []*huffmanNode

func (h huffmanHeap) Len() int      { return len(h) }
func (h huffmanHeap) Swap(i, j int) { h[i], h[j] = h[j], h[i] }
func (h *huffmanHeap) Push(x any)   { *h = append(*h, x.(*huffmanNode)) }
func (h huffmanHeap) Less(i, j int) bool {
	if h[i].count != h[j].count {
		return h[i].count < h[j].count
	}
	return h[i].order < h[j].order
}

func (h *huffmanHeap) Pop() any {
	last := (*h)[len(*h)-1]
	*h = (*h)[:len(*h)-1]
	return last
}

// huffmanLengths fills lengths and returns the longest one.
func huffmanLengths(counts []int, floor int, lengths []int) (longest int) {
	var nodes huffmanHeap
	for symbol, n := range counts {
		if n > 0 {
			nodes = append(nodes, &huffmanNode{count: max(n, floor), order: symbol, symbol: symbol})
		}
	}
	heap.Init(&nodes)
	for order := len(counts); len(nodes) > 1; order++ {
		a, b := heap.Pop(&nodes).(*huffmanNode), heap.Pop(&nodes).(*huffmanNode)
		heap.Push(&nodes, &huffmanNode{count: a.count + b.count, order: order, left: a, right: b})
	}
	var walk func(n *huffmanNode, depth int)
	walk = func(n *huffmanNode, depth int) {
		if n.left == nil {
			lengths[n.symbol] = depth
			longest = max(longest, depth)
			return
		}
		walk(n.left, depth+1)
		walk(n.right, depth+1)
	}
	walk(nodes[0], 0)
	return longest
}
