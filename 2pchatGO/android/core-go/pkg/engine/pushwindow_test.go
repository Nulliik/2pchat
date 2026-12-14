package engine

import (
	"context"
	"testing"
	"time"
)

func TestWindowForFillsThePath(t *testing.T) {
	const chunk = 256 << 10
	for _, c := range []struct {
		rate float64
		rtt  time.Duration
		want int
	}{
		{0, 0, minPushWindow},                             // nothing measured yet
		{10 << 20, time.Millisecond, minPushWindow},       // LAN
		{1 << 20, 200 * time.Millisecond, 2},              // 205 KiB per round trip
		{4 << 20, 200 * time.Millisecond, 5},              // 819 KiB per round trip
		{50 << 20, 300 * time.Millisecond, maxPushWindow}, // capped
		{8 << 10, 2 * time.Second, minPushWindow},         // slow overlay
	} {
		if got := windowFor(c.rate, c.rtt, chunk); got != c.want {
			t.Errorf("windowFor(%v, %v) = %d, want %d", c.rate, c.rtt, got, c.want)
		}
	}
}

func TestTorPushWindowStaysAtOne(t *testing.T) {
	w := newPushWindow(true, func() time.Duration { return time.Second })
	ctx, cancel := context.WithTimeout(context.Background(), 50*time.Millisecond)
	defer cancel()
	if !w.acquire(ctx) || w.acquire(ctx) {
		t.Fatal("tor window must hold exactly one chunk")
	}
	for range 10 {
		w.release(256<<10, true)
		w.acquire(context.Background())
	}
	if w.size() != 1 {
		t.Fatalf("tor window grew to %d", w.size())
	}
}

// A path whose round trip is long next to a chunk's transmission time lets
// the window grow to its cap.
func TestPushWindowGrowsOnLongRoundTrip(t *testing.T) {
	w := newPushWindow(false, func() time.Duration { return 400 * time.Millisecond })
	if w.size() != minPushWindow {
		t.Fatalf("start = %d", w.size())
	}
	// Acknowledgements every 20 ms: 12.5 MiB/s, 5 MiB per round trip.
	for range rateSamples {
		if !w.acquire(context.Background()) {
			t.Fatal("acquire failed")
		}
		time.Sleep(20 * time.Millisecond)
		w.release(256<<10, true)
	}
	if w.size() != maxPushWindow {
		t.Fatalf("window = %d, want %d", w.size(), maxPushWindow)
	}
}

// A released place wakes a sender that waits for one; a cancelled wait ends.
func TestPushWindowWakesWaitingSender(t *testing.T) {
	w := newPushWindow(false, func() time.Duration { return 0 })
	for range minPushWindow {
		w.acquire(context.Background())
	}
	got := make(chan bool, 1)
	go func() { got <- w.acquire(context.Background()) }()
	select {
	case <-got:
		t.Fatal("acquired beyond the window")
	case <-time.After(20 * time.Millisecond):
	}
	w.release(256<<10, true)
	select {
	case ok := <-got:
		if !ok {
			t.Fatal("waiting sender failed")
		}
	case <-time.After(time.Second):
		t.Fatal("waiting sender was not woken")
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if w.acquire(ctx) {
		t.Fatal("acquired on a full window after cancel")
	}
}
