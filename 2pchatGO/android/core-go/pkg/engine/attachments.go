package engine

import (
	"twopchat/core/pkg/preview"
	"twopchat/core/pkg/session"
)

// KindFile reports a changed file transfer: Incoming and Outgoing hold the
// current state, or nil when there is none.
const KindFile = "file"

// Attachment runs one file command for a peer: offer, accept, chunk, cancel,
// read or discard. Nothing is buffered before the user accepts an offer, and a
// transfer that is not complete ends with its session.
func (e *Engine) Attachment(fingerprint string, cmd preview.AttachmentCommand) (string, []byte, error) {
	e.mu.Lock()
	p := e.peers[fingerprint]
	if e.closed || p == nil {
		e.mu.Unlock()
		return "", nil, ErrOffline
	}
	p.files.Expire(p.online())
	if cmd.Action == "read" || cmd.Action == "discard" {
		data, err := p.files.Local(cmd)
		e.mu.Unlock()
		if cmd.Action == "discard" {
			e.publishFiles(p)
		}
		return "", data, err
	}
	if !p.online() || !p.personalLocked() {
		e.mu.Unlock()
		return "", nil, ErrOffline
	}
	s := p.session
	wire, id, err := p.files.Prepare(cmd)
	if err != nil {
		e.mu.Unlock()
		return "", nil, err
	}
	e.wg.Add(1)
	e.mu.Unlock()
	defer e.wg.Done()
	e.publishFiles(p)

	p.sendMu.Lock()
	_, err = s.SendReliable(wire)
	p.sendMu.Unlock()
	if err != nil {
		e.mu.Lock()
		if p.session == s {
			p.files.Drop(id)
		}
		e.mu.Unlock()
		e.publishFiles(p)
		return "", nil, ErrSend
	}
	return id, nil, nil
}

// receiveFile applies one file frame of session s.
func (e *Engine) receiveFile(p *peer, s *session.Session, msg map[string]any) {
	e.mu.Lock()
	if e.closed || p.session != s {
		e.mu.Unlock()
		return
	}
	p.files.Expire(p.online())
	receipt := p.files.Apply(msg)
	if receipt != nil {
		e.wg.Add(1)
	}
	e.mu.Unlock()
	e.publishFiles(p)
	if receipt == nil {
		return
	}
	// A receipt can wait for a transport ACK without blocking the inbox.
	go func() {
		defer e.wg.Done()
		p.sendMu.Lock()
		defer p.sendMu.Unlock()
		_, _ = s.SendReliable(receipt)
	}()
}

// publishFiles reports the peer's transfers if they changed since the last
// report.
func (e *Engine) publishFiles(p *peer) {
	e.mu.Lock()
	incoming, outgoing := p.files.Status()
	if sameFile(incoming, p.filesIn) && sameFile(outgoing, p.filesOut) {
		e.mu.Unlock()
		return
	}
	p.filesIn, p.filesOut = incoming, outgoing
	// Published under the lock so reports keep their order.
	e.bus.publish(Event{Kind: KindFile, Peer: p.fingerprint, Incoming: incoming, Outgoing: outgoing})
	e.mu.Unlock()
}

func sameFile(a, b *preview.AttachmentStatus) bool {
	return a == b || a != nil && b != nil && *a == *b
}

// expireFiles ends transfers that waited too long. Called by the scheduler.
func (e *Engine) expireFiles() {
	e.mu.Lock()
	var changed []*peer
	for _, p := range e.peers {
		if p.files.Expire(p.online()) {
			changed = append(changed, p)
		}
	}
	e.mu.Unlock()
	for _, p := range changed {
		e.publishFiles(p)
	}
}
