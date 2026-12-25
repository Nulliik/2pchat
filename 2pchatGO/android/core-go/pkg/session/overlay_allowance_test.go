package session

import (
	"testing"
	"time"
)

func TestLargeFramesGetMoreTimeOnOverlaysOnly(t *testing.T) {
	direct := &Session{}
	if got := direct.transferAllowance(256 << 10); got != 0 {
		t.Fatalf("direct allowance %v", got)
	}
	for _, s := range []*Session{{isTorTransport: true}, {isYggdrasilTransport: true}} {
		if got := s.transferAllowance(256 << 10); got != 32*time.Second {
			t.Fatalf("overlay allowance %v", got)
		}
		if got := s.transferAllowance(300); got > 50*time.Millisecond {
			t.Fatalf("a short message waits %v longer", got)
		}
	}
}
