package session

import (
	"testing"
	"time"
)

// The round trip keeps the shortest sample: a probe that waited behind file
// chunks measures the queue. After rttMemory any sample replaces it, so a
// route that became slower is noticed.
func TestRTTKeepsShortestRecentSample(t *testing.T) {
	s := &Session{}
	if s.RTT() != 0 {
		t.Fatal("rtt before any sample")
	}
	s.noteRTT(80 * time.Millisecond)
	s.noteRTT(900 * time.Millisecond)
	if got := s.RTT(); got != 80*time.Millisecond {
		t.Fatalf("rtt = %v, want 80ms", got)
	}
	s.noteRTT(60 * time.Millisecond)
	if got := s.RTT(); got != 60*time.Millisecond {
		t.Fatalf("rtt = %v, want 60ms", got)
	}
	s.rttAt = time.Now().Add(-rttMemory - time.Second)
	s.noteRTT(150 * time.Millisecond)
	if got := s.RTT(); got != 150*time.Millisecond {
		t.Fatalf("stale rtt kept: %v", got)
	}
}
