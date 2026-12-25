package preview

import "twopchat/core/pkg/session"

type DeliveryEvent struct {
	ID      string `json:"id"`
	Text    string `json:"text,omitempty"`
	Receipt bool   `json:"receipt,omitempty"`
}

type receivedChat struct {
	text     string
	delivery *DeliveryEvent
}

const deliveryField = "preview_delivery_v1"
const deliveryIDField = "preview_message_id"

func (n *Node) SendDelivery(event DeliveryEvent) error {
	fields, err := DeliveryFields(event)
	if err != nil {
		return err
	}
	// SendReliable assigns a separate transport id on every application retry.
	return n.sendChat(fields)
}

func decodeChat(fields map[string]any) (receivedChat, bool) {
	if fields["type"] != string(session.TypeChat) {
		return receivedChat{}, false
	}
	body, hasBody := fields["body"].(string)
	kind, hasDelivery := fields[deliveryField]
	if !hasDelivery {
		// Reject unknown versions instead of treating them as a legacy message.
		if _, hasID := fields[deliveryIDField]; hasID {
			return receivedChat{}, false
		}
		return receivedChat{text: body}, hasBody && validText(body)
	}
	id, _ := fields[deliveryIDField].(string)
	if !validDeliveryID(id) || !hasBody {
		return receivedChat{}, false
	}
	switch kind {
	case "message":
		if validText(body) {
			return receivedChat{delivery: &DeliveryEvent{ID: id, Text: body}}, true
		}
	case "receipt":
		if body == "" {
			return receivedChat{delivery: &DeliveryEvent{ID: id, Receipt: true}}, true
		}
	}
	return receivedChat{}, false
}

func validDeliveryID(id string) bool {
	if len(id) != 32 {
		return false
	}
	for _, ch := range id {
		if !(ch >= '0' && ch <= '9' || ch >= 'a' && ch <= 'f') {
			return false
		}
	}
	return true
}
