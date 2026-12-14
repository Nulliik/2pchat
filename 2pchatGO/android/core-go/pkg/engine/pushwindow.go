package engine

import (
	"context"
	"math"
	"sync"
	"time"
)

const (
	// minPushWindow keeps the link busy while one chunk's ACK travels back.
	minPushWindow = 2
	// maxPushWindow bounds the chunks of one file in flight (2 MiB of
	// 256 KiB chunks): a frame written behind them waits that long.
	maxPushWindow = 8
	// rateSamples is how many acknowledged chunks the delivery rate is
	// measured over.
	rateSamples = 6
)

// windowFor is how many chunks fill the path: the bytes delivered in one
// round trip, and one more so that the link does not idle while an ACK is on
// its way back.
func windowFor(rate float64, rtt time.Duration, chunk int) int {
	if rate <= 0 || rtt <= 0 || chunk <= 0 {
		return minPushWindow
	}
	w := int(math.Ceil(rate*rtt.Seconds()/float64(chunk))) + 1
	return min(max(w, minPushWindow), maxPushWindow)
}

// pushWindow limits the chunks of one file that wait for their ACK. It
// starts at two and follows the delivery rate times the session's round
// trip. A window that limits the rate measures less than the path delivers,
// so it grows by about one chunk per round until the link is full. Tor keeps
// one: a second chunk behind a slow circuit would miss its ACK deadline.
type pushWindow struct {
	rtt   func() time.Duration
	fixed bool

	mu       sync.Mutex
	limit    int
	inflight int
	freed    chan struct{}
	acked    []ackSample
}

type ackSample struct {
	at    time.Time
	bytes int
}

func newPushWindow(tor bool, rtt func() time.Duration) *pushWindow {
	w := &pushWindow{rtt: rtt, limit: minPushWindow, freed: make(chan struct{}, 1)}
	if tor {
		w.limit, w.fixed = 1, true
	}
	return w
}

// acquire waits for a free place; false once ctx ends.
func (w *pushWindow) acquire(ctx context.Context) bool {
	for {
		w.mu.Lock()
		if w.inflight < w.limit {
			w.inflight++
			w.mu.Unlock()
			return true
		}
		w.mu.Unlock()
		select {
		case <-w.freed:
		case <-ctx.Done():
			return false
		}
	}
}

// release frees a place; an acknowledged chunk of size bytes counts toward
// the delivery rate.
func (w *pushWindow) release(size int, acked bool) {
	w.mu.Lock()
	w.inflight--
	if acked && !w.fixed {
		w.acked = append(w.acked, ackSample{time.Now(), size})
		if len(w.acked) > rateSamples {
			w.acked = w.acked[len(w.acked)-rateSamples:]
		}
		if n := len(w.acked); n >= 3 {
			span := w.acked[n-1].at.Sub(w.acked[0].at)
			bytes := 0
			for _, a := range w.acked[1:] {
				bytes += a.bytes
			}
			if span > 0 {
				w.limit = windowFor(float64(bytes)/span.Seconds(), w.rtt(), size)
			}
		}
	}
	w.mu.Unlock()
	select {
	case w.freed <- struct{}{}:
	default:
	}
}

// size is the current limit.
func (w *pushWindow) size() int {
	w.mu.Lock()
	defer w.mu.Unlock()
	return w.limit
}
