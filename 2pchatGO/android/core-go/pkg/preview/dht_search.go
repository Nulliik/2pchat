package preview

import (
	"errors"
	"net/netip"
	"time"

	"twopchat/core/pkg/discovery"
	"twopchat/core/pkg/discovery/dht"
)

var (
	ErrDHT     = errors.New("dht")
	ErrDHTWait = errors.New("dhtWait")
)

type DHTResults struct {
	Peers     []string `json:"peers,omitempty"`
	Responded int      `json:"responded"`
	Announced int      `json:"announced"`
}

func (n *Node) FindDHT(seed, name, code, local string, id uint64) (DHTResults, error) {
	return n.finder.FindDHT(seed, name, code, local, id)
}

// FindDHT announces the finder's port in the Mainline DHT under the legacy
// key and returns candidate addresses. Direct only.
func (n *Finder) FindDHT(seed, name, code, local string, id uint64) (DHTResults, error) {
	if n.Route != Direct || len(seed) > 32 || len(name) > 256 || len(code) > 256 {
		return DHTResults{}, ErrDHT
	}
	var bootstrap netip.AddrPort
	if seed != "" {
		var ok bool
		bootstrap, ok = dht.ParseBootstrap(seed)
		if !ok {
			return DHTResults{}, ErrDHT
		}
	}
	hash, err := discovery.DeriveRendezvousKey(name, code)
	if err != nil {
		return DHTResults{}, ErrDHT
	}
	ctx, search, err := n.beginLookup(id)
	if err != nil {
		return DHTResults{}, err
	}
	defer n.finishLookup(search)
	if !n.allowDHTSearch() {
		return DHTResults{}, ErrDHTWait
	}
	result := dht.Search(ctx, bootstrap, hash, n.Port)
	if ctx.Err() != nil {
		return DHTResults{}, ErrOffline
	}
	if result.Responded == 0 {
		return DHTResults{}, ErrDHT
	}
	out := DHTResults{Responded: result.Responded, Announced: result.Announced}
	for _, endpoint := range result.Peers {
		if endpoint.String() != local && !(endpoint.Addr().IsLoopback() && int(endpoint.Port()) == n.Port) {
			out.Peers = append(out.Peers, endpoint.String())
		}
	}
	return out, nil
}

func (n *Finder) allowDHTSearch() bool {
	n.mu.Lock()
	defer n.mu.Unlock()
	now := time.Now()
	if n.dhtNext.After(now) {
		return false
	}
	n.dhtNext = now.Add(15 * time.Second)
	return true
}
