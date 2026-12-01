package preview

import (
	"fmt"
	"strings"
	"testing"
	"time"
)

func TestDeliverySeparatesTransportAckFromApplicationReceipt(t *testing.T) {
	sender, recipient := pairedPreview(t, Direct)
	if err := sender.Dial(fmt.Sprintf("127.0.0.1:%d", recipient.Port), ""); err != nil {
		t.Fatal(err)
	}
	message := DeliveryEvent{ID: strings.Repeat("a", 32), Text: "durable message"}
	for range 2 {
		if err := sender.SendDelivery(message); err != nil {
			t.Fatal(err)
		}
		assertDelivery(t, recipient, message)
		if len(sender.Poll().Delivery) != 0 {
			t.Fatal("transport acknowledgement appeared as an application receipt")
		}
	}
	receipt := DeliveryEvent{ID: message.ID, Receipt: true}
	if err := recipient.SendDelivery(receipt); err != nil {
		t.Fatal(err)
	}
	assertDelivery(t, sender, receipt)
}

func assertDelivery(t *testing.T, node *Node, want DeliveryEvent) {
	t.Helper()
	for deadline := time.Now().Add(3 * time.Second); time.Now().Before(deadline); time.Sleep(10 * time.Millisecond) {
		status := node.Poll()
		if len(status.Messages) != 0 {
			t.Fatal("delivery appeared as a legacy text message")
		}
		if len(status.Delivery) != 0 {
			if len(status.Delivery) != 1 || status.Delivery[0] != want {
				t.Fatalf("unexpected delivery event: %#v", status.Delivery)
			}
			return
		}
	}
	t.Fatal("application delivery event did not arrive")
}
