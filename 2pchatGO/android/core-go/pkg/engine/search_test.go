package engine

import (
	"encoding/binary"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strconv"
	"testing"

	"twopchat/core/pkg/discovery"
)

func TestTrackerSearchReturnsPeerAndSkipsOwnPort(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	b := startNode(t, newSeed(t), t.TempDir())
	want, err := discovery.DeriveRendezvousKey("Example Friend", "fixture")
	if err != nil {
		t.Fatal(err)
	}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		q := r.URL.Query()
		if q.Get("info_hash") != string(want[:]) || q.Get("port") != strconv.Itoa(a.port) {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		var peers []byte
		for _, port := range []int{a.port, b.port} {
			peers = binary.BigEndian.AppendUint16(append(peers, 127, 0, 0, 1), uint16(port))
		}
		_, _ = fmt.Fprintf(w, "d8:intervali60e5:peers%d:%se", len(peers), peers)
	}))
	defer server.Close()

	result, err := a.FindTrackers(Direct, []string{server.URL + "/announce"}, "Example Friend", "fixture", "", "", 1)
	if err != nil {
		t.Fatal(err)
	}
	if len(result.Peers) != 1 || result.Peers[0] != b.endpoint() {
		t.Fatalf("candidates %v, want only %s", result.Peers, b.endpoint())
	}
}
