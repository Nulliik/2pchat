package session

import (
	"sync"
	"sync/atomic"
	"time"
)

const (
	// MaxInboxBacklog bounds authenticated messages that were read from the
	// socket but not yet taken by the consumer. Overflow closes the session
	// without acknowledging the message, so the sender retries it later.
	MaxInboxBacklog = 4096
	// InboxDrainGrace bounds how long already acknowledged messages wait for a
	// consumer after the session closed, before the backlog is released.
	InboxDrainGrace = 30 * time.Second
)

// inbox decouples the socket reader from the consumer. The reader never
// blocks on a slow consumer (it must keep reading ACKs for outgoing frames),
// and a message is acknowledged only after it is held here.
type inbox struct {
	mu       sync.Mutex
	items    []map[string]any
	limit    int
	finished bool
	wake     chan struct{}
}

func newInbox() *inbox { return &inbox{wake: make(chan struct{}, 1), limit: MaxInboxBacklog} }

func (b *inbox) signal() {
	select {
	case b.wake <- struct{}{}:
	default:
	}
}

// push stores msg unless the backlog is full or the reader finished.
func (b *inbox) push(msg map[string]any) bool {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.finished || len(b.items) >= b.limit {
		return false
	}
	b.items = append(b.items, msg)
	b.signal()
	return true
}

// finish appends the final status message regardless of the bound and marks
// the end of input.
func (b *inbox) finish(last map[string]any) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.finished {
		return
	}
	if last != nil {
		b.items = append(b.items, last)
	}
	b.finished = true
	b.signal()
}

func (b *inbox) take() ([]map[string]any, bool) {
	b.mu.Lock()
	defer b.mu.Unlock()
	items := b.items
	b.items = nil
	return items, b.finished
}

// forward moves inbox items to the public channel in order and closes it after
// the final item. After the session closes, a consumer that stopped reading
// gets InboxDrainGrace before the remaining items are dropped.
func (s *Session) forward() {
	defer close(s.messageQueue)
	var grace <-chan time.Time
	for {
		items, finished := s.inbox.take()
		for _, msg := range items {
			if grace == nil {
				select {
				case s.messageQueue <- msg:
					continue
				case <-s.closeChan:
					timer := time.NewTimer(InboxDrainGrace)
					defer timer.Stop()
					grace = timer.C
				}
			}
			select {
			case s.messageQueue <- msg:
			case <-grace:
				return
			}
		}
		if finished {
			if len(items) == 0 {
				return
			}
			continue
		}
		<-s.inbox.wake
	}
}

// deliver hands an authenticated message with ID msgID to the consumer and
// only then acknowledges it. It reports false when the session must close.
func (s *Session) deliver(msgID string, msg map[string]any) bool {
	if msgID != "" {
		s.receivedIDsMu.Lock()
		duplicate := s.receivedIDs[msgID]
		s.receivedIDsMu.Unlock()
		if duplicate {
			// The earlier copy is already held, so the lost ACK is resent.
			return s.queueAck(msgID)
		}
	}
	if !s.inbox.push(msg) {
		return false
	}
	if msgID == "" {
		return true
	}
	s.receivedIDsMu.Lock()
	s.receivedIDs[msgID] = true
	s.receivedOrder = append(s.receivedOrder, msgID)
	if len(s.receivedOrder) > MaxReceivedIDsHistory {
		oldest := s.receivedOrder[0]
		s.receivedOrder = s.receivedOrder[1:]
		delete(s.receivedIDs, oldest)
	}
	s.receivedIDsMu.Unlock()
	return s.queueAck(msgID)
}

// ackQueue holds acknowledgements until they are written. Were the reader to
// write them itself, two peers that send much at once would both wait for the
// other to read.
type ackQueue struct {
	mu   sync.Mutex
	ids  []string
	wake chan struct{}
}

func newAckQueue() *ackQueue { return &ackQueue{wake: make(chan struct{}, 1)} }

// queueAck reports false when the peer sends far faster than it reads.
func (s *Session) queueAck(id string) bool {
	if s.acks == nil { // made without NewSession
		_ = s.sendAck(id)
		return true
	}
	s.acks.mu.Lock()
	defer s.acks.mu.Unlock()
	if len(s.acks.ids) >= MaxInboxBacklog {
		return false
	}
	s.acks.ids = append(s.acks.ids, id)
	select {
	case s.acks.wake <- struct{}{}:
	default:
	}
	return true
}

func (s *Session) sendAcks() {
	for {
		select {
		case <-s.closeChan:
			return
		case <-s.acks.wake:
		}
		s.acks.mu.Lock()
		ids := s.acks.ids
		s.acks.ids = nil
		s.acks.mu.Unlock()
		for _, id := range ids {
			if s.sendAck(id) != nil {
				break
			}
		}
	}
}

// activityReader notes that bytes of the peer arrive.
type activityReader struct{ s *Session }

func (r activityReader) Read(p []byte) (int, error) {
	n, err := r.s.conn.Read(p)
	if n > 0 {
		atomic.StoreInt64(&r.s.lastReadAt, time.Now().UnixNano())
	}
	return n, err
}

// readSince reports whether anything arrived within the last d.
func (s *Session) readSince(d time.Duration) bool {
	return time.Since(time.Unix(0, atomic.LoadInt64(&s.lastReadAt))) < d
}

// WithKeepalive sends an acknowledged "ping" after interval without inbound
// frames and closes the session after idle without any inbound frame, including
// ACKs. The "ping" frame matches the format existing clients already answer.
// Zero values disable it.
func WithKeepalive(interval, idle time.Duration) SessionOption {
	return func(s *Session) {
		if interval > 0 && idle > interval {
			s.keepaliveInterval, s.keepaliveIdle = interval, idle
		}
	}
}

func (s *Session) touch() { atomic.StoreInt64(&s.lastFrameAt, time.Now().UnixNano()) }

// LastFrameAt reports when the last authenticated frame arrived.
func (s *Session) LastFrameAt() time.Time { return time.Unix(0, atomic.LoadInt64(&s.lastFrameAt)) }

func (s *Session) keepalive() {
	tick := s.keepaliveInterval / 4
	if tick < 50*time.Millisecond {
		tick = 50 * time.Millisecond
	}
	ticker := time.NewTicker(tick)
	defer ticker.Stop()
	var pinging atomic.Bool
	for {
		select {
		case <-s.closeChan:
			return
		case <-ticker.C:
		}
		silent := time.Since(s.LastFrameAt())
		if silent >= s.keepaliveIdle && !s.readSince(s.keepaliveIdle) {
			s.closeWithReason("keepalive timeout")
			return
		}
		if silent >= s.keepaliveInterval && pinging.CompareAndSwap(false, true) {
			go func() {
				defer pinging.Store(false)
				_, _ = s.SendReliable(map[string]any{
					"type":       "ping",
					"sent_at_ms": time.Now().UnixMilli(),
				})
			}()
		}
	}
}

const errInboxOverflow = "inbox overflow"

// deliverCounted is deliver for binary payloads, which count as user traffic
// only once per message ID.
func (s *Session) deliverCounted(msgID string, msg map[string]any) bool {
	s.receivedIDsMu.Lock()
	duplicate := s.receivedIDs[msgID]
	s.receivedIDsMu.Unlock()
	if !duplicate {
		defer atomic.AddUint64(&s.userMessagesExchanged, 1)
	}
	return s.deliver(msgID, msg)
}

// closeWithReason closes the session and records why, for the final status
// message delivered to the consumer.
func (s *Session) closeWithReason(reason string) {
	s.closeReason.CompareAndSwap(nil, reason)
	_ = s.Close()
}
