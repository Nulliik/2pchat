package engine

import (
	"context"
	"sync"
	"time"

	"twopchat/core/pkg/preview"
)

// Event kinds delivered to the application.
const (
	KindPresence = "presence" // State, LastSeen, Stalled
	KindTyping   = "typing"   // Typing
	KindMessage  = "message"  // ID (empty for legacy chat), Text
	KindReceipt  = "receipt"  // ID
	KindRead     = "read"     // ID: the peer read this device's message
	KindEdit     = "edit"     // ID, Text, Control
	KindDelete   = "delete"   // ID, Control
	KindReaction = "reaction" // ID, Text: emoji
	KindUnreact  = "unreact"  // ID, Text: the emoji the peer takes back
	KindPin      = "pin"      // State: pin or unpin, ID, Version, Own: written by the peer, Control
	KindAck      = "ack"      // Control: the peer applied this device's control
	// Endpoints changed; Endpoint is set when it completed an outbound handshake.
	KindEndpoint = "endpoint"
	KindRoute    = "route"  // Route, Port
	KindResync   = "resync" // events were dropped; read Snapshot again
)

// Presence states.
const (
	StateOffline    = "offline"
	StateConnecting = "connecting"
	StateOnline     = "online"
)

// Event is one change observed by the engine. Seq increases by one per event.
type Event struct {
	OneTime     bool                      `json:"oneTime,omitempty"`
	Seq         uint64                    `json:"seq"`
	Kind        string                    `json:"kind"`
	Peer        string                    `json:"peer,omitempty"`
	State       string                    `json:"state,omitempty"`
	Typing      bool                      `json:"typing,omitempty"`
	KeyMismatch bool                      `json:"keyMismatch,omitempty"`
	Stalled     bool                      `json:"stalled,omitempty"` // online, but an acknowledgement is overdue and the peer is silent
	ID          string                    `json:"id,omitempty"`
	Text        string                    `json:"text,omitempty"`
	ReplyTo     string                    `json:"replyTo,omitempty"`
	ReplyText   string                    `json:"replyText,omitempty"`
	Version     int64                     `json:"version,omitempty"`
	Own         bool                      `json:"own,omitempty"`
	Done        int64                     `json:"done,omitempty"`
	Total       int64                     `json:"total,omitempty"`
	Control     string                    `json:"control,omitempty"`
	Incoming    *preview.AttachmentStatus `json:"incoming,omitempty"`
	Outgoing    *preview.AttachmentStatus `json:"outgoing,omitempty"`
	Endpoint    string                    `json:"endpoint,omitempty"`
	// Endpoints is the peer's full address list, best first.
	Endpoints []string `json:"endpoints,omitempty"`
	Route     Route    `json:"route,omitempty"`
	Port      int      `json:"port,omitempty"`
	LastSeen  int64    `json:"lastSeen,omitempty"`
	Reason    string   `json:"reason,omitempty"`
}

// maxBacklog bounds retained events. A reader that falls further behind gets
// a resync event. Message events are safe to drop: the receiver sends its
// delivery receipt only after the application stored the message, so the
// sender repeats it.
const maxBacklog = 4096

type bus struct {
	mu     sync.Mutex
	events []Event
	next   uint64 // seq of the next event
	notify chan struct{}
}

func newBus() *bus { return &bus{next: 1, notify: make(chan struct{})} }

func (b *bus) publish(event Event) {
	b.mu.Lock()
	event.Seq = b.next
	b.next++
	b.events = append(b.events, event)
	if len(b.events) > maxBacklog {
		b.events = append(b.events[:0:0], b.events[len(b.events)-maxBacklog:]...)
	}
	close(b.notify)
	b.notify = make(chan struct{})
	b.mu.Unlock()
}

// since returns up to limit events after cursor and the channel that closes on
// the next publish.
func (b *bus) since(cursor uint64, limit int) ([]Event, <-chan struct{}) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if len(b.events) == 0 || cursor+1 >= b.next {
		return nil, b.notify
	}
	first := b.events[0].Seq
	if cursor+1 < first {
		// The reader missed events. Resume after the newest event.
		return []Event{{Seq: b.next - 1, Kind: KindResync}}, b.notify
	}
	start := int(cursor + 1 - first)
	end := min(len(b.events), start+limit)
	return append([]Event(nil), b.events[start:end]...), b.notify
}

// Wait returns events after cursor, blocking up to timeout for the first one.
// A cursor of zero reads from the oldest retained event.
func (e *Engine) Wait(ctx context.Context, cursor uint64, timeout time.Duration, limit int) []Event {
	if limit <= 0 || limit > 512 {
		limit = 512
	}
	timer := time.NewTimer(timeout)
	defer timer.Stop()
	for {
		events, notify := e.bus.since(cursor, limit)
		if len(events) > 0 {
			return events
		}
		select {
		case <-notify:
		case <-timer.C:
			return nil
		case <-ctx.Done():
			return nil
		case <-e.ctx.Done():
			return nil
		}
	}
}
