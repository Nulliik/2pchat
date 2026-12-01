package preview

import (
	"context"
	"sync"
	"time"
)

// Finder runs one tracker or DHT search at a time for one route and listening
// port. The legacy preview node and the engine each own finders.
type Finder struct {
	Route Route
	Port  int

	ctx    context.Context
	refuse func() bool // reports that searching is not allowed now
	wg     sync.WaitGroup

	mu               sync.Mutex
	lookup           *peerLookup
	lookupCancelled  uint64
	trackerCooldowns map[string]time.Time
	dhtNext          time.Time
}

// NewFinder returns a finder whose searches end with ctx. refuse may be nil.
func NewFinder(ctx context.Context, route Route, port int, refuse func() bool) *Finder {
	if refuse == nil {
		refuse = func() bool { return false }
	}
	return &Finder{Route: route, Port: port, ctx: ctx, refuse: refuse}
}

type peerLookup struct {
	id     uint64
	cancel context.CancelFunc
	done   chan struct{}
}

func (n *Finder) beginLookup(id uint64) (context.Context, *peerLookup, error) {
	if n.ctx.Err() != nil || n.refuse() {
		return nil, nil, ErrOffline
	}
	n.mu.Lock()
	defer n.mu.Unlock()
	if id != 0 && id <= n.lookupCancelled {
		return nil, nil, ErrOffline
	}
	if n.lookup != nil {
		return nil, nil, ErrBusy
	}
	ctx, cancel := context.WithCancel(n.ctx)
	search := &peerLookup{id: id, cancel: cancel, done: make(chan struct{})}
	n.lookup = search
	n.wg.Add(1)
	return ctx, search, nil
}

func (n *Finder) finishLookup(search *peerLookup) {
	search.cancel()
	n.mu.Lock()
	n.lookup = nil
	close(search.done)
	n.mu.Unlock()
	n.wg.Done()
}

// Stop cancels the running search with an ID up to through, and refuses later
// searches with such IDs. Zero cancels any search.
func (n *Finder) Stop(through uint64) {
	n.mu.Lock()
	n.lookupCancelled = max(n.lookupCancelled, through)
	search := n.lookup
	n.mu.Unlock()
	if search != nil && (through == 0 || search.id <= through) {
		search.cancel()
		<-search.done
	}
}

// Wait returns after the running search, if any, finished.
func (n *Finder) Wait() { n.wg.Wait() }

func (n *Node) StopTracker(through uint64) { n.finder.Stop(through) }
