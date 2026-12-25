package preview

import (
	"errors"
	"testing"
)

func TestDHTRequiresDirectRoute(t *testing.T) {
	for _, route := range []Route{Mesh, Onion} {
		n, err := Open(route)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(n.Close)
		if _, err := n.FindDHT("127.0.0.1:6881", "contact", "fixture", "", 1); !errors.Is(err, ErrDHT) {
			t.Fatalf("%s accepted a Direct DHT search: %v", route, err)
		}
	}
}
