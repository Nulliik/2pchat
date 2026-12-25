package preview

import (
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"twopchat/core/pkg/discovery"
)

func TestFindTrackersMergesIndependentReplies(t *testing.T) {
	n, _ := pairedPreview(t, Direct)
	var failedCalls, firstCalls, secondCalls atomic.Int32
	failed := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		failedCalls.Add(1)
		w.WriteHeader(http.StatusServiceUnavailable)
	}))
	t.Cleanup(failed.Close)
	healthy := func(calls *atomic.Int32, ports ...uint16) string {
		tracker := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
			calls.Add(1)
			var peers []byte
			for _, port := range ports {
				peers = binary.BigEndian.AppendUint16(append(peers, 127, 0, 0, 1), port)
			}
			_, _ = fmt.Fprintf(w, "d8:intervali60e5:peers%d:%se", len(peers), peers)
		}))
		t.Cleanup(tracker.Close)
		return tracker.URL
	}
	first := healthy(&firstCalls, 2001)
	second := healthy(&secondCalls, 2001, 2002)
	urls := []string{failed.URL, first + "/announce", second, first + "/alias"}
	result, err := n.FindTrackers(urls, "contact", "fixture", "", TrackerProxies{}, 1)
	if err != nil || result.Responded != 2 || result.Total != 3 ||
		strings.Join(result.Peers, ",") != "127.0.0.1:2001,127.0.0.1:2002" {
		t.Fatalf("unexpected merged result: %+v (%v)", result, err)
	}
	if failedCalls.Load() != 1 || firstCalls.Load() != 1 || secondCalls.Load() != 1 {
		t.Fatal("expected one request to each configured tracker")
	}
	if _, err := n.FindTrackers(urls, "contact", "fixture", "", TrackerProxies{}, 2); !errors.Is(err, ErrTrackerWait) {
		t.Fatalf("expected cooldown to apply to the batch, got %v", err)
	}
}

func TestStopTrackerCancelsBatchWithoutStartingQueuedRequests(t *testing.T) {
	n, _ := pairedPreview(t, Direct)
	started := make(chan struct{}, trackerWorkers+1)
	var urls []string
	for range trackerWorkers + 1 {
		server := httptest.NewServer(http.HandlerFunc(func(_ http.ResponseWriter, r *http.Request) {
			started <- struct{}{}
			select {
			case <-r.Context().Done():
			case <-time.After(3 * time.Second):
			}
		}))
		t.Cleanup(server.Close)
		urls = append(urls, server.URL)
	}
	done := make(chan error, 1)
	go func() {
		_, err := n.FindTrackers(urls, "contact", "fixture", "", TrackerProxies{}, 3)
		done <- err
	}()
	deadline, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	for range trackerWorkers {
		select {
		case <-started:
		case <-deadline.Done():
			t.Fatal("worker did not start")
		}
	}
	n.StopTracker(2) // An earlier stop must not cancel the active search.
	select {
	case <-done:
		t.Fatal("an older stop canceled the current tracker search")
	default:
	}
	go n.StopTracker(3)
	select {
	case err := <-done:
		if !errors.Is(err, ErrOffline) {
			t.Fatalf("expected cancellation, got %v", err)
		}
	case <-deadline.Done():
		t.Fatal("tracker batch did not stop")
	}
	select {
	case <-started:
		t.Fatal("the queued tracker was contacted")
	default:
	}
}

func TestStopTrackerDiscardsRequestsThatArriveLate(t *testing.T) {
	n, _ := pairedPreview(t, Direct)
	n.StopTracker(2)
	var calls atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		calls.Add(1)
		_, _ = fmt.Fprint(w, "d5:peers0:e")
	}))
	t.Cleanup(server.Close)
	urls := []string{server.URL}
	if _, err := n.FindTrackers(urls, "contact", "fixture", "", TrackerProxies{}, 2); !errors.Is(err, ErrOffline) {
		t.Fatalf("canceled search could still start: %v", err)
	}
	if _, err := n.FindTrackers(urls, "contact", "fixture", "", TrackerProxies{}, 3); err != nil || calls.Load() != 1 {
		t.Fatalf("new search failed or canceled search sent a request: %v, %d calls", err, calls.Load())
	}
}

func TestTrackerSearchFindsDirectPeerByLegacyInfoHash(t *testing.T) {
	first, second := pairedPreview(t, Direct)
	want, err := discovery.DeriveRendezvousKey("Example Friend", "test fixture")
	if err != nil {
		t.Fatal(err)
	}
	var requests atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		requests.Add(1)
		q := r.URL.Query()
		if q.Get("info_hash") != string(want[:]) || len(q.Get("peer_id")) != 20 ||
			q.Get("port") != strconv.Itoa(second.Port) {
			t.Error("announce did not use the legacy lookup key and current listener port")
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		var peers []byte
		for _, port := range []int{first.Port, first.Port, second.Port} {
			peers = binary.BigEndian.AppendUint16(append(peers, 127, 0, 0, 1), uint16(port))
		}
		_, _ = fmt.Fprintf(w, "d8:intervali60e5:peers%d:%se", len(peers), peers)
	}))
	defer server.Close()
	peers, err := second.FindTracker(server.URL+"/announce", " Example   FRIEND ", "test fixture", "", "")
	if err != nil || len(peers) != 1 || peers[0] != net.JoinHostPort("127.0.0.1", strconv.Itoa(first.Port)) {
		t.Fatalf("unexpected candidates %v, %v", peers, err)
	}
	if second.Poll().Online {
		t.Fatal("tracker discovery dialed an unselected candidate")
	}
	if _, err := second.FindTracker(server.URL+"/announce", "example friend", "test fixture", "", ""); !errors.Is(err, ErrTrackerWait) {
		t.Fatalf("repeat announce returned %v", err)
	}
	if requests.Load() != 1 {
		t.Fatal("repeat announce contacted the tracker")
	}
	if err := second.Dial(peers[0], ""); err != nil {
		t.Fatal(err)
	}
	assertExchange(t, first, second)
}

func TestStopTrackerCancelsPendingUDPAnnounce(t *testing.T) {
	node, _ := pairedPreview(t, Direct)
	tracker, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	defer tracker.Close()
	address := "udp://" + tracker.LocalAddr().String() + "/announce"
	done := make(chan error, 1)
	go func() {
		_, err := node.FindTracker(address, "Local test", "fixture", "", "")
		done <- err
	}()
	_ = tracker.SetReadDeadline(time.Now().Add(2 * time.Second))
	var request [16]byte
	if n, _, err := tracker.ReadFromUDP(request[:]); n != len(request) || err != nil {
		t.Fatalf("missing UDP tracker request: %v", err)
	}
	go node.StopTracker(0)
	select {
	case err := <-done:
		if !errors.Is(err, ErrOffline) {
			t.Fatalf("stopped tracker lookup returned %v", err)
		}
	case <-time.After(time.Second):
		t.Fatal("tracker request was still waiting for UDP response")
	}
}

func TestTrackerScopeRejectsConflictingRoutes(t *testing.T) {
	for _, input := range []struct {
		route Route
		url   string
	}{
		{Onion, "udp://127.0.0.1:1337/announce"},
		{Onion, "https://tracker.example/announce"},
		{Mesh, "https://tracker.example/announce"},
		{Mesh, "udp://tracker.example:1337/announce"},
		{Mesh, "udp://[2001:db8::1]:1337/announce"},
		{Direct, "udp://[200::1]:1337/announce"},
		{Direct, "http://[200::1]:8080/announce"},
		{Direct, "http://tracker.onion./announce"},
		{Direct, "http://user@127.0.0.1/announce"},
	} {
		if _, err := parseTracker(input.route, input.url, TrackerProxies{TCP: "127.0.0.1:9000", UDP: "127.0.0.1:9001"}); !errors.Is(err, ErrTracker) {
			t.Errorf("%s accepted %s", input.route, input.url)
		}
	}
	if _, err := parseTracker(Mesh, "http://[200::1]/announce", TrackerProxies{TCP: "127.0.0.1:9000"}); err != nil {
		t.Fatal(err)
	}
}
