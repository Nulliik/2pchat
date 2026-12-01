package main

import (
	"os"
	"regexp"
	"sync"
	"testing"
	"time"
)

func TestLanesKeepOrderAndDoNotWaitForEachOther(t *testing.T) {
	var l lanes
	var mu sync.Mutex
	var order []int
	gate, done := make(chan struct{}), make(chan struct{})
	l.run("a", func() { <-gate })
	for i := range 100 {
		l.run("a", func() {
			mu.Lock()
			order = append(order, i)
			mu.Unlock()
			if i == 99 {
				close(done)
			}
		})
	}
	for _, other := range []string{"b", laneFree, laneFree} {
		passed := make(chan struct{})
		l.run(other, func() { close(passed) })
		select {
		case <-passed:
		case <-time.After(5 * time.Second):
			t.Fatalf("%q waits for another lane", other)
		}
	}
	close(gate)
	<-done
	for i, got := range order {
		if got != i {
			t.Fatalf("%v", order)
		}
	}
	for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(time.Millisecond) {
		l.mu.Lock()
		left := len(l.work)
		l.mu.Unlock()
		if left == 0 {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("finished lanes stay")
		}
	}
}

func TestClientGetsRepliesUntilClosed(t *testing.T) {
	c := &client{wake: make(chan struct{}, 1)}
	if text, open := c.take(10 * time.Millisecond); text != "" || !open {
		t.Fatal(text, open)
	}
	go func() {
		time.Sleep(20 * time.Millisecond)
		c.reply("1")
		c.reply("2")
	}()
	for _, want := range []string{"1", "2"} {
		if text, open := c.take(5 * time.Second); text != want || !open {
			t.Fatal(text, open)
		}
	}
	go func() {
		time.Sleep(20 * time.Millisecond)
		c.close()
	}()
	if _, open := c.take(5 * time.Second); open {
		t.Fatal("open")
	}
	c.reply("3")
	if len(c.replies) != 0 {
		t.Fatal("a reply is kept for nobody")
	}
}

// A command that waits for a peer or the network must not share a lane with
// others by accident.
func TestEveryLaneNameIsACommand(t *testing.T) {
	source, err := os.ReadFile("engine_abi.go")
	if err != nil {
		t.Fatal(err)
	}
	known := map[string]bool{}
	for _, match := range regexp.MustCompile(`"(\w+)"`).FindAllSubmatch(source, -1) {
		known[string(match[1])] = true
	}
	queue, err := os.ReadFile("queue_abi.go")
	if err != nil {
		t.Fatal(err)
	}
	body := regexp.MustCompile(`(?s)func laneOf.*?\n}\n`).Find(queue)
	for _, match := range regexp.MustCompile(`"(\w+)"[,:]`).FindAllSubmatch(body, -1) {
		if !known[string(match[1])] {
			t.Errorf("%s is not a command", match[1])
		}
	}
	for _, name := range []string{"connect", "findTrackers", "findDht", "stopFind"} {
		if laneOf(&engineRequest{Command: name}) != laneFree {
			t.Errorf("%s waits for others", name)
		}
	}
	if laneOf(&engineRequest{Command: "send", Peer: "a"}) == laneOf(&engineRequest{Command: "send", Peer: "b"}) {
		t.Error("contacts wait for each other")
	}
}
