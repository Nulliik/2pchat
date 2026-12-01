package engine

import (
	"context"
	"errors"
	"slices"
	"sync"
	"testing"
	"time"
)

type fakeMapper struct {
	mu       sync.Mutex
	external string
	err      error
	port     int
	unmapped int
}

func (m *fakeMapper) DiscoverAndMapPort(_ context.Context, port int) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.port = port
	return m.err
}

func (m *fakeMapper) GetStatus() (bool, string, int, string) {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.err == nil, m.external, m.port, "test"
}

func (m *fakeMapper) Unmap() {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.unmapped++
}

func TestPortIsMappedOnlyOnRequest(t *testing.T) {
	for _, c := range []struct {
		external, state string
		err             error
	}{
		{"198.51.101.7", MappingOpen, nil},
		{"100.64.3.2", MappingPrivate, nil},
		{"192.168.7.1", MappingPrivate, nil},
		{"<evil>", MappingFailed, nil},
		{"", MappingFailed, errors.New("no router")},
	} {
		mapper := &fakeMapper{external: c.external, err: c.err}
		made := 0
		before := newPortMapper
		newPortMapper = func() portMapper { made++; return mapper }
		a := startNode(t, newSeed(t), t.TempDir())
		if state, _ := a.PortMapping(); state != MappingOff || made != 0 {
			t.Fatal(state, made)
		}
		a.SetPortMapping(true)
		a.SetPortMapping(true)
		var endpoint string
		until(t, 5*time.Second, c.state, func() bool {
			var state string
			state, endpoint = a.PortMapping()
			return state == c.state
		})
		if open := c.state == MappingOpen; open != (endpoint != "") || mapper.port != a.port {
			t.Fatal(c.external, endpoint, mapper.port)
		}
		a.SetPortMapping(false)
		if state, endpoint := a.PortMapping(); state != MappingOff || endpoint != "" {
			t.Fatal(state, endpoint)
		}
		a.Close()
		newPortMapper = before
		if mapper.unmapped != 1 || made != 1 {
			t.Fatalf("made %d, unmapped %d", made, mapper.unmapped)
		}
	}
}

// What a contact no longer tells is not dialed for ever.
func TestOldLocalAddressesAreForgotten(t *testing.T) {
	a, b := pair(t)
	told := []string{"10.1.1.1:41000", "10.1.1.2:41000", "100.64.2.9:41000", testMesh}
	if err := b.SetLocalEndpoints(told); err != nil {
		t.Fatal(err)
	}
	first := a.known(b.Fingerprint)[0]
	until(t, 5*time.Second, "told", func() bool { return len(a.known(b.Fingerprint)) == 5 })
	if err := b.SetLocalEndpoints([]string{"10.2.2.2:41000", testMesh}); err != nil {
		t.Fatal(err)
	}
	want := []string{first, "10.2.2.2:41000", testMesh, "100.64.2.9:41000"}
	until(t, 5*time.Second, "changed", func() bool { return slices.Equal(a.known(b.Fingerprint), want) })
	// Telling only other routes says nothing about this one.
	if err := b.SetLocalEndpoints([]string{testMesh}); err != nil {
		t.Fatal(err)
	}
	time.Sleep(200 * time.Millisecond)
	if got := a.known(b.Fingerprint); !slices.Contains(got, "10.2.2.2:41000") {
		t.Fatal(got)
	}
}
