package preview

import (
	"errors"

	"twopchat/core/pkg/session"
)

var ErrAttachment = errors.New("attachment")

func (n *Node) Attachment(cmd AttachmentCommand) (string, []byte, error) {
	if cmd.Action == "read" || cmd.Action == "discard" {
		n.mu.Lock()
		defer n.mu.Unlock()
		n.attachments.expire(!n.closed && n.active != nil && n.active.IsOnline())
		if n.closed {
			return "", nil, ErrAttachment
		}
		data, err := n.attachments.local(cmd)
		return "", data, err
	}
	if !n.sendMu.TryLock() {
		return "", nil, ErrBusy
	}
	defer n.sendMu.Unlock()
	n.mu.Lock()
	active := n.active
	online := !n.closed && active != nil && active.IsOnline()
	n.attachments.expire(online)
	if !online {
		n.mu.Unlock()
		return "", nil, ErrOffline
	}
	wire, id, err := n.attachments.prepare(cmd)
	if err != nil {
		n.mu.Unlock()
		return "", nil, err
	}
	n.wg.Add(1)
	n.mu.Unlock()
	defer n.wg.Done()
	if _, err := active.SendReliable(wire); err != nil {
		n.mu.Lock()
		if a := n.attachments.byID(id); n.active == active && a != nil && a.pending() {
			a.end()
		}
		n.mu.Unlock()
		return "", nil, ErrSend
	}
	return id, nil, nil
}

func (n *Node) receiveAttachment(active *session.Session, fields map[string]any) {
	n.mu.Lock()
	if n.closed || n.active != active || !active.IsOnline() {
		n.mu.Unlock()
		return
	}
	n.attachments.expire(active.IsOnline())
	receipt := n.attachments.apply(fields)
	if receipt == nil {
		n.mu.Unlock()
		return
	}
	n.wg.Add(1)
	n.mu.Unlock()
	// A receipt can wait for a transport ACK without blocking the inbox. It is
	// tied to this session even if another connection replaces it meanwhile.
	go func() {
		defer n.wg.Done()
		_, _ = active.SendReliable(receipt)
	}()
}
