package preview

import (
	"bytes"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"time"

	"twopchat/core/pkg/session"
)

const (
	attachmentOffer  = "offered"
	attachmentActive = "active"
	attachmentReady  = "ready"
	attachmentDone   = "done"
	attachmentEnded  = "ended"
)

type AttachmentStatus struct {
	ID          string `json:"id"`
	Name        string `json:"name"`
	Size        int    `json:"size"`
	Transferred int    `json:"transferred"`
	State       string `json:"state"`
}

type attachment struct {
	AttachmentStatus
	expires time.Time
	data    []byte
}

type attachmentState struct {
	in, out attachment
}

func newAttachment(id, name string, size int) attachment {
	return attachment{
		AttachmentStatus: AttachmentStatus{ID: id, Name: name, Size: size, State: attachmentOffer},
		expires:          time.Now().Add(90 * time.Second),
	}
}

func (a *attachment) end() {
	clear(a.data)
	a.data = nil
	a.State = attachmentEnded
}

func (a *attachment) move(state string, idle time.Duration) {
	a.State, a.expires = state, time.Now().Add(idle)
}

func (a *attachment) pending() bool {
	return a.State == attachmentOffer || a.State == attachmentActive
}

func (s *attachmentState) expire(online bool) {
	now := time.Now()
	for _, a := range []*attachment{&s.in, &s.out} {
		if a.pending() && (!online || !now.Before(a.expires)) || a.State == attachmentReady && !now.Before(a.expires) {
			a.end()
		}
	}
}

func (s *attachmentState) clear() {
	clear(s.in.data)
	*s = attachmentState{}
}

func (s *attachmentState) byID(id string) *attachment {
	if !validDeliveryID(id) {
		return nil
	}
	if s.in.ID == id {
		return &s.in
	}
	if s.out.ID == id {
		return &s.out
	}
	return nil
}

// local never accepts a filesystem path.
func (s *attachmentState) local(cmd AttachmentCommand) ([]byte, error) {
	a := s.byID(cmd.ID)
	if a == nil {
		return nil, ErrAttachment
	}
	if cmd.Action == "discard" && !a.pending() {
		a.end()
		*a = attachment{}
		return nil, nil
	}
	if cmd.Action == "read" && a.State == attachmentReady && cmd.Offset >= 0 && cmd.Offset < len(a.data) {
		return bytes.Clone(a.data[cmd.Offset:min(len(a.data), cmd.Offset+attachmentChunk)]), nil
	}
	return nil, ErrAttachment
}

func (s *attachmentState) prepare(cmd AttachmentCommand) (map[string]any, string, error) {
	if cmd.Action == "offer" {
		if s.out.pending() || !validAttachmentName(cmd.Name) || cmd.Size < 1 || cmd.Size > maxAttachmentBytes {
			return nil, "", ErrAttachment
		}
		var randomID [16]byte
		if _, err := rand.Read(randomID[:]); err != nil {
			return nil, "", ErrAttachment
		}
		id := hex.EncodeToString(randomID[:])
		s.out = newAttachment(id, cmd.Name, cmd.Size)
		wire := attachmentFrame("offer", id)
		wire["attachment_name"], wire["attachment_size"] = cmd.Name, cmd.Size
		return wire, id, nil
	}
	a := s.byID(cmd.ID)
	if a == nil {
		return nil, "", ErrAttachment
	}
	wire := attachmentFrame(cmd.Action, cmd.ID)
	switch cmd.Action {
	case "accept":
		if a != &s.in || a.State != attachmentOffer {
			return nil, "", ErrAttachment
		}
		a.data = make([]byte, 0, a.Size)
		a.move(attachmentActive, 45*time.Second)
	case "chunk":
		if a != &s.out || a.State != attachmentActive || cmd.Offset != a.Transferred ||
			len(cmd.Data) == 0 || len(cmd.Data) != min(attachmentChunk, a.Size-a.Transferred) {
			return nil, "", ErrAttachment
		}
		wire["attachment_offset"] = cmd.Offset
		wire["attachment_data"] = base64.StdEncoding.EncodeToString(cmd.Data)
		a.Transferred += len(cmd.Data)
		a.move(attachmentActive, 45*time.Second)
	case "cancel":
		if !a.pending() {
			return nil, "", ErrAttachment
		}
		a.end()
	default:
		return nil, "", ErrAttachment
	}
	return wire, cmd.ID, nil
}

// apply returns a receipt only after an accepted inbound transfer is complete.
func (s *attachmentState) apply(fields map[string]any) map[string]any {
	if fields["type"] != string(session.TypeChat) {
		return nil
	}
	id, _ := fields["attachment_id"].(string)
	if !validDeliveryID(id) {
		return nil
	}
	switch fields[attachmentField] {
	case "offer":
		name, _ := fields["attachment_name"].(string)
		size, ok := attachmentNumber(fields["attachment_size"])
		if ok && size > 0 && validAttachmentName(name) && s.byID(id) == nil && !s.in.pending() && s.in.State != attachmentReady {
			s.in = newAttachment(id, name, size)
		}
	case "accept":
		if s.out.ID == id && s.out.State == attachmentOffer {
			s.out.move(attachmentActive, 45*time.Second)
		}
	case "cancel":
		if a := s.byID(id); a != nil && a.pending() {
			a.end()
		}
	case "chunk":
		return s.receiveChunk(id, fields)
	case "receipt":
		if s.out.ID == id && s.out.State == attachmentActive && s.out.Transferred == s.out.Size {
			s.out.State = attachmentDone
		}
	}
	return nil
}

func (s *attachmentState) receiveChunk(id string, fields map[string]any) map[string]any {
	in := &s.in
	offset, ok := attachmentNumber(fields["attachment_offset"])
	if in.ID != id || in.State != attachmentActive || !ok || offset != in.Transferred {
		return nil
	}
	block, ok := decodeAttachmentChunk(fields["attachment_data"], min(attachmentChunk, in.Size-offset))
	defer clear(block)
	if !ok {
		return nil
	}
	in.data = append(in.data, block...)
	in.Transferred += len(block)
	if in.Transferred != in.Size {
		in.move(attachmentActive, 45*time.Second)
		return nil
	}
	in.move(attachmentReady, 5*time.Minute)
	return attachmentFrame("receipt", id)
}
