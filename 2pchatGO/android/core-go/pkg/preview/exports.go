package preview

import (
	"io"
	"time"

	"twopchat/core/pkg/session"
	"twopchat/core/pkg/transport"
)

// DialerFor returns the dialer and timeout for endpoint on route. It applies the
// same address-class and loopback-proxy checks as the preview node.
func DialerFor(route Route, endpoint, localProxy string) (*transport.AdaptiveDialer, time.Duration, error) {
	return routeDialer(route, endpoint, localProxy)
}

// SuperviseChild ties a child process of this process to a job object that
// terminates it when the returned closer or the process closes (Windows).
func SuperviseChild(pid uint32) (io.Closer, error) {
	if pid == 0 {
		return nil, ErrRoute
	}
	return newRouteJob(pid)
}

// PresenceAddress canonicalizes an address for rendezvous on route
// (numeric Yggdrasil IPv6 or Tor v3 onion with a port).
func PresenceAddress(route Route, address string) (string, error) {
	return presenceAddress(route, address)
}

// KeepaliveFor returns the ping interval and lost-session silence for route.
func KeepaliveFor(route Route) (time.Duration, time.Duration) { return keepaliveFor(route) }

// AttachmentSet is the file state of one peer. The caller serializes access.
type AttachmentSet struct{ state attachmentState }

// IsAttachment reports whether fields is a file frame.
func IsAttachment(fields map[string]any) bool {
	_, ok := fields[attachmentField]
	return ok
}

// ValidFileName reports whether name is safe to show and to suggest for saving.
func ValidFileName(name string) bool { return validAttachmentName(name) }

// Prepare checks a command, updates the state and returns the frame to send.
func (a *AttachmentSet) Prepare(cmd AttachmentCommand) (map[string]any, string, error) {
	return a.state.prepare(cmd)
}

// Apply updates the state from a received frame and returns a receipt to send,
// or nil.
func (a *AttachmentSet) Apply(fields map[string]any) map[string]any { return a.state.apply(fields) }

// Local reads or discards a received file.
func (a *AttachmentSet) Local(cmd AttachmentCommand) ([]byte, error) { return a.state.local(cmd) }

// Expire ends stalled transfers, and every pending one while offline. It
// reports whether anything changed.
func (a *AttachmentSet) Expire(online bool) bool {
	in, out := a.state.in.State, a.state.out.State
	a.state.expire(online)
	return in != a.state.in.State || out != a.state.out.State
}

// Drop ends a pending transfer whose frame could not be sent.
func (a *AttachmentSet) Drop(id string) {
	if file := a.state.byID(id); file != nil && file.pending() {
		file.end()
	}
}

// Clear releases all file data.
func (a *AttachmentSet) Clear() { a.state.clear() }

// Status returns the incoming and outgoing transfer, or nil.
func (a *AttachmentSet) Status() (incoming, outgoing *AttachmentStatus) {
	if status := a.state.in.AttachmentStatus; status.ID != "" {
		incoming = &status
	}
	if status := a.state.out.AttachmentStatus; status.ID != "" {
		outgoing = &status
	}
	return incoming, outgoing
}

// DeliveryFields encodes a delivery v1 message or receipt as a chat frame.
func DeliveryFields(event DeliveryEvent) (map[string]any, error) {
	if !validDeliveryID(event.ID) || event.Receipt && event.Text != "" ||
		!event.Receipt && !validText(event.Text) {
		return nil, ErrText
	}
	kind := "message"
	if event.Receipt {
		kind = "receipt"
	}
	return map[string]any{
		"type": string(session.TypeChat), deliveryField: kind, deliveryIDField: event.ID, "body": event.Text,
	}, nil
}

// DecodeChat reads a chat frame. delivery is nil for a legacy chat message
// without a delivery ID, whose text is returned instead.
func DecodeChat(fields map[string]any) (text string, delivery *DeliveryEvent, ok bool) {
	chat, ok := decodeChat(fields)
	return chat.text, chat.delivery, ok
}
