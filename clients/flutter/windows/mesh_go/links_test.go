package main

import (
	"bytes"
	"errors"
	"testing"
	"time"
)

type limited struct {
	bytes.Buffer
	left int
}

func (l *limited) Write(p []byte) (int, error) {
	if l.left--; l.left < 0 {
		return 0, errors.New("closed")
	}
	return l.Buffer.Write(p)
}

func TestLinksAreReportedWhenTheyChange(t *testing.T) {
	counts, at := []int{0, 0, 2, 2, 1, 1, 0}, -1
	out := &limited{left: 4}
	reportLinks(out, func() int {
		at++
		if at >= len(counts) {
			return at // ends it: the output is full
		}
		return counts[at]
	}, time.Millisecond)
	want := "{\"links\":0}\n{\"links\":2}\n{\"links\":1}\n{\"links\":0}\n"
	if out.String() != want {
		t.Fatalf("%q", out.String())
	}
}
