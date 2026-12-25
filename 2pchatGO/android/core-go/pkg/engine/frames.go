package engine

import (
	"strings"
	"unicode"
	"unicode/utf8"

	"twopchat/core/pkg/preview"
	"twopchat/core/pkg/protocol"
	"twopchat/core/pkg/session"
)

// Chat frames are those of the Kotlin client: text and reply carry a message,
// the others act on a message by its ID. The preview node of the earlier
// Flutter screens uses delivery v1 inside chat frames; a peer that sends those
// is answered the same way.
//
// The engine checks form and size only. The application decides which
// messages a peer may change: never ones it did not write.
const (
	typeText     = "text"
	typeReply    = "reply"
	typeReceived = "delivery_receipt"
	typeRead     = "read_receipt"
	typeEdit     = "edit_message"
	typeDelete   = "delete_message"
	typeReaction = "reaction"
	// typeUnreact takes a reaction back. The Kotlin client knows no such
	// frame and would show any other one as an added reaction, so it gets none.
	typeUnreact = "reaction_remove"
	typeAck     = "edit_ack"
	typePin     = "pin_message"
	typeUnpin   = "unpin_message"
	typePinAck  = "pin_state_ack"

	maxFrameText = 16000
	maxQuote     = 500
	maxFrameID   = 64
	maxEmoji     = 32
	// maxPinVersion leaves room to count on after any accepted version.
	maxPinVersion = 1 << 40
)

// Message is one text to send. ReplyTo and ReplyText quote an earlier message.
type Message struct {
	ID        string
	Text      string
	ReplyTo   string
	ReplyText string
	OneTime   bool
}

// Control acts on a message: read, edit, delete, reaction, pin, unpin, or ack of
// a control.
type Control struct {
	Kind    string
	ID      string // message ID, or the control ID for an ack
	Text    string // new text or emoji
	Control string // ID the peer returns in its ack
	Version int64  // of a pin or unpin; the higher one wins
	Own     bool   // the pinned message was written here
}

func validID(id string) bool {
	if id == "" || len(id) > maxFrameID {
		return false
	}
	for _, ch := range id {
		if !(ch >= '0' && ch <= '9' || ch >= 'a' && ch <= 'z' || ch >= 'A' && ch <= 'Z' || ch == '-' || ch == '_' || ch == ':') {
			return false
		}
	}
	return true
}

func validFrameText(text string) bool {
	return len(text) <= maxFrameText && utf8.ValidString(text) && strings.TrimSpace(text) != ""
}

func validEmoji(text string) bool {
	return text != "" && len(text) <= maxEmoji && utf8.ValidString(text) && strings.TrimSpace(text) == text &&
		strings.IndexFunc(text, unicode.IsControl) == -1
}

// quote shortens a quoted text to whole runes.
func quote(text string) string {
	text = strings.ToValidUTF8(text, "")
	if len(text) <= maxQuote {
		return text
	}
	end := maxQuote
	for !utf8.RuneStart(text[end]) {
		end--
	}
	return text[:end]
}

// SendMessage sends one message to an online peer. The peer confirms with a
// receipt after it stored the message.
func (e *Engine) SendMessage(fingerprint string, m Message) error {
	if !validID(m.ID) || !validFrameText(m.Text) || m.ReplyTo != "" && !validID(m.ReplyTo) {
		return preview.ErrText
	}
	if m.OneTime {
		e.mu.Lock()
		p := e.peers[fingerprint]
		e.mu.Unlock()
		if !e.supportsViewOnceText(p) {
			return preview.ErrText
		}
		fields := map[string]any{"type": typeText, "message_id": m.ID, "text": m.Text, "view_once": true}
		if m.ReplyTo != "" {
			fields["type"] = typeReply
			fields["reply_to_id"], fields["reply_to_text"] = m.ReplyTo, quote(m.ReplyText)
		}
		return e.sendCounted(fingerprint, fields)
	}
	if e.usesDeliveryV1(fingerprint) {
		fields, err := preview.DeliveryFields(preview.DeliveryEvent{ID: m.ID, Text: m.Text})
		if err != nil {
			return err
		}
		return e.sendCounted(fingerprint, fields)
	}
	fields := map[string]any{"type": typeText, "message_id": m.ID, "text": m.Text}
	if m.ReplyTo != "" {
		fields["type"] = typeReply
		fields["reply_to_id"], fields["reply_to_text"] = m.ReplyTo, quote(m.ReplyText)
	}
	return e.sendCounted(fingerprint, fields)
}

func (e *Engine) sendCounted(fingerprint string, fields map[string]any) error {
	route, err := e.sendRouted(fingerprint, fields)
	if err == nil {
		e.traffic.add(route, TrafficMessages, frameSize(fields), 0, 1, 0)
	}
	return err
}

// SendReceipt tells the peer that the application stored message id.
func (e *Engine) SendReceipt(fingerprint, id string) error {
	if e.usesDeliveryV1(fingerprint) {
		fields, err := preview.DeliveryFields(preview.DeliveryEvent{ID: id, Receipt: true})
		if err != nil {
			return err
		}
		return e.sendFrame(fingerprint, fields)
	}
	if !validID(id) {
		return preview.ErrText
	}
	return e.sendFrame(fingerprint, map[string]any{
		"type": typeReceived, "message_id": id, "control_id": "delivery:" + id,
	})
}

// Send delivers one delivery v1 message or receipt to an online peer.
func (e *Engine) Send(fingerprint string, event preview.DeliveryEvent) error {
	if event.Receipt {
		return e.SendReceipt(fingerprint, event.ID)
	}
	return e.SendMessage(fingerprint, Message{ID: event.ID, Text: event.Text})
}

// SendControl sends an action on a message to an online peer.
func (e *Engine) SendControl(fingerprint string, c Control) error {
	if c.Control != "" && len(c.Control) > 2*maxFrameID {
		return preview.ErrText
	}
	fields := map[string]any{"message_id": c.ID}
	ok := validID(c.ID)
	switch c.Kind {
	case "read":
		fields["type"] = typeRead
	case "delete":
		fields["type"] = typeDelete
	case "edit":
		fields["type"], fields["text"] = typeEdit, c.Text
		ok = ok && validFrameText(c.Text)
	case "reaction":
		fields["type"], fields["emoji"] = typeReaction, c.Text
		ok = ok && validEmoji(c.Text)
	case "unreact":
		fields["type"], fields["emoji"] = typeUnreact, c.Text
		ok = ok && validEmoji(c.Text) && !e.isKotlin(fingerprint)
	case "ack", "pinAck":
		fields = map[string]any{"type": typeAck, "control_id": c.Control}
		if c.Kind == "pinAck" {
			fields["type"] = typePinAck
		}
		ok = validControl(c.Control)
	case "pin", "unpin":
		ok = c.Version > 0 && c.Version <= maxPinVersion
		fields = map[string]any{"type": typeUnpin, "pin_version": c.Version, "pin_actor": e.Fingerprint}
		if c.Kind == "pin" {
			fields["type"], fields["msg_id"] = typePin, c.ID
			fields["text"], fields["is_from_sender"] = quote(c.Text), c.Own
			ok = ok && validID(c.ID)
		}
	default:
		ok = false
	}
	if !ok {
		return preview.ErrText
	}
	if c.Control != "" {
		fields["control_id"] = c.Control
	}
	return e.sendFrame(fingerprint, fields)
}

func validControl(id string) bool {
	return len(id) <= 2*maxFrameID && validID(id[:min(len(id), maxFrameID)]) &&
		(len(id) <= maxFrameID || validID(id[maxFrameID:]))
}

// isKotlin reports whether the peer announced the Kotlin client.
func (e *Engine) isKotlin(fingerprint string) bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	p := e.peers[fingerprint]
	return p != nil && p.kotlin
}

func (e *Engine) usesDeliveryV1(fingerprint string) bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	p := e.peers[fingerprint]
	return p != nil && p.deliveryV1
}

func (e *Engine) setDeliveryV1(p *peer, v1 bool) {
	e.mu.Lock()
	p.deliveryV1 = v1
	e.mu.Unlock()
}

func (e *Engine) supportsViewOnceText(p *peer) bool {
	if p == nil {
		return false
	}
	e.mu.Lock()
	s, presented := p.session, p.presented
	e.mu.Unlock()
	if s == nil || !presented {
		return false
	}
	n := s.NegotiatedProtocol()
	return n != nil && n.Supports(protocol.ViewOnceText)
}

// receiveChat handles one chat frame and reports whether it was one.
func (e *Engine) receiveChat(p *peer, s *session.Session, msg map[string]any) bool {
	str := func(key string) string { value, _ := msg[key].(string); return value }
	kind := str("type")
	id := str("message_id")
	switch kind {
	case string(session.TypeChat):
		text, delivery, ok := preview.DecodeChat(msg)
		if !ok {
			return true
		}
		e.setTyping(p, s, false)
		switch {
		case delivery == nil:
			e.traffic.add(e.routeNow(p), TrafficMessages, 0, frameSize(msg), 0, 1)
			e.bus.publish(Event{Kind: KindMessage, Peer: p.fingerprint, Text: text})
		case delivery.Receipt:
			e.bus.publish(Event{Kind: KindReceipt, Peer: p.fingerprint, ID: delivery.ID})
		default:
			e.setDeliveryV1(p, true)
			e.traffic.add(e.routeNow(p), TrafficMessages, 0, frameSize(msg), 0, 1)
			e.bus.publish(Event{Kind: KindMessage, Peer: p.fingerprint, ID: delivery.ID, Text: delivery.Text})
		}
	case typeText, typeReply:
		if id == "" {
			id = str("id")
		}
		text := str("text")
		if text == "" {
			text = str("body")
		}
		if !validID(id) || !validFrameText(text) {
			return true
		}
		oneTime := msg["view_once"] == true
		if oneTime && !e.supportsViewOnceText(p) {
			return true
		}
		e.setTyping(p, s, false)
		e.setDeliveryV1(p, false)
		event := Event{Kind: KindMessage, Peer: p.fingerprint, ID: id, Text: text, OneTime: oneTime}
		if kind == typeReply && validID(str("reply_to_id")) {
			event.ReplyTo, event.ReplyText = str("reply_to_id"), quote(str("reply_to_text"))
		}
		e.traffic.add(e.routeNow(p), TrafficMessages, 0, frameSize(msg), 0, 1)
		e.bus.publish(event)
	case typeReceived, typeRead, typeEdit, typeDelete, typeReaction, typeUnreact:
		event := Event{Peer: p.fingerprint, ID: id}
		if control := str("control_id"); control != "" && validControl(control) {
			event.Control = control
		}
		ok := validID(id)
		switch kind {
		case typeReceived:
			event.Kind = KindReceipt
		case typeRead:
			event.Kind = KindRead
		case typeDelete:
			event.Kind = KindDelete
		case typeEdit:
			event.Kind, event.Text = KindEdit, str("text")
			ok = ok && validFrameText(event.Text)
		case typeReaction:
			event.Kind, event.Text = KindReaction, str("emoji")
			ok = ok && validEmoji(event.Text)
		case typeUnreact:
			event.Kind, event.Text = KindUnreact, str("emoji")
			ok = ok && validEmoji(event.Text)
		}
		if ok {
			e.bus.publish(event)
		}
	case typePin, typeUnpin:
		version, _ := msg["pin_version"].(float64)
		event := Event{Kind: KindPin, Peer: p.fingerprint, Version: int64(version), State: "unpin"}
		if control := str("control_id"); control != "" && validControl(control) {
			event.Control = control
		}
		// Without a version the Kotlin client meant: after the current one.
		ok := version >= 0 && version <= maxPinVersion && version == float64(event.Version)
		if kind == typePin {
			event.ID, event.State = str("msg_id"), "pin"
			event.Own, _ = msg["is_from_sender"].(bool)
			ok = ok && validID(event.ID)
		}
		if ok {
			e.bus.publish(event)
		}
	case typeAck, typePinAck:
		if control := str("control_id"); control != "" && validControl(control) {
			e.bus.publish(Event{Kind: KindAck, Peer: p.fingerprint, Control: control})
		}
	default:
		return false
	}
	return true
}
