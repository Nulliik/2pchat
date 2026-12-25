package session

import (
	"testing"
	"time"
)

// The round trip is the shortest sample: a probe that waited behind file
// chunks measures the queue.
func TestRTTKeepsShortestSample(t *testing.T) {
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
}

// A sample counts for one to two periods, newer samples replace it after
// that, and without any sample the round trip becomes unknown instead of
// standing for ever.
func TestRTTAgesOut(t *testing.T) {
	s := &Session{}
	s.noteRTT(60 * time.Millisecond)
	s.rttStarted = s.rttStarted.Add(-rttMemory - time.Second)
	s.noteRTT(150 * time.Millisecond)
	if got := s.RTT(); got != 60*time.Millisecond {
		t.Fatalf("previous period dropped early: %v", got)
	}
	s.rttStarted = s.rttStarted.Add(-rttMemory - time.Second)
	s.noteRTT(200 * time.Millisecond)
	if got := s.RTT(); got != 150*time.Millisecond {
		t.Fatalf("rtt = %v, want 150ms from the previous period", got)
	}
	s.rttStarted = s.rttStarted.Add(-2*rttMemory - time.Second)
	if got := s.RTT(); got != 0 {
		t.Fatalf("stale rtt kept: %v", got)
	}
}
