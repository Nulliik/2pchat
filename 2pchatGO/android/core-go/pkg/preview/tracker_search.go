package preview

import (
	"context"
	"crypto/rand"
	"errors"
	"sync"
	"time"

	"twopchat/core/pkg/discovery"
	"twopchat/core/pkg/transport"
)

var (
	ErrTracker     = errors.New("tracker")
	ErrTrackerWait = errors.New("trackerWait")
)

const (
	maxTrackers          = 16
	trackerWorkers       = 4
	maxTrackerCandidates = 16
)

type TrackerResults struct {
	Peers     []string `json:"peers,omitempty"`
	Responded int      `json:"responded"`
	Total     int      `json:"total"`
}

func (n *Node) FindTracker(rawURL, name, code, local, proxy string) ([]string, error) {
	result, err := n.FindTrackers([]string{rawURL}, name, code, local, TrackerProxies{TCP: proxy}, 0)
	return result.Peers, err
}

func (n *Node) FindTrackers(urls []string, name, code, local string, proxies TrackerProxies, id uint64) (TrackerResults, error) {
	return n.finder.FindTrackers(urls, name, code, local, proxies, id)
}

// FindTrackers announces the finder's port under the legacy name and code
// key on each tracker and returns candidate addresses for the route.
func (n *Finder) FindTrackers(urls []string, name, code, local string, proxies TrackerProxies, id uint64) (TrackerResults, error) {
	if len(name) > 256 || len(code) > 256 {
		return TrackerResults{}, ErrTracker
	}
	hash, err := discovery.DeriveRendezvousKey(name, code)
	if err != nil {
		return TrackerResults{}, ErrTracker
	}
	return n.FindTrackersKey(urls, hash, local, proxies, id)
}

// FindTrackersKey is FindTrackers under a key made elsewhere.
func (n *Finder) FindTrackersKey(urls []string, hash [20]byte, local string, proxies TrackerProxies, id uint64) (TrackerResults, error) {
	if len(urls) == 0 || len(urls) > maxTrackers {
		return TrackerResults{}, ErrTracker
	}
	targets := make([]*trackerTarget, 0, len(urls))
	seen := make(map[string]bool, len(urls))
	for _, rawURL := range urls {
		target, err := parseTracker(n.Route, rawURL, proxies)
		if err != nil {
			return TrackerResults{}, err
		}
		if !seen[target.key] {
			seen[target.key] = true
			targets = append(targets, target)
		}
	}
	ctx, search, err := n.beginLookup(id)
	if err != nil {
		return TrackerResults{}, err
	}
	defer n.finishLookup(search)
	eligible := n.eligibleTrackers(targets)
	if len(eligible) == 0 {
		return TrackerResults{}, ErrTrackerWait
	}
	results := n.queryTrackers(ctx, eligible, hash, local)
	if ctx.Err() != nil {
		return TrackerResults{}, ErrOffline
	}
	results.Total = len(targets)
	if results.Responded == 0 {
		return TrackerResults{}, ErrTracker
	}
	return results, nil
}

func (n *Finder) eligibleTrackers(targets []*trackerTarget) []*trackerTarget {
	n.mu.Lock()
	defer n.mu.Unlock()
	now := time.Now()
	for key, until := range n.trackerCooldowns {
		if !until.After(now) {
			delete(n.trackerCooldowns, key)
		}
	}
	eligible := make([]*trackerTarget, 0, len(targets))
	for _, target := range targets {
		if len(n.trackerCooldowns)+len(eligible) == 2*maxTrackers {
			break
		}
		if !n.trackerCooldowns[target.key].After(now) {
			eligible = append(eligible, target)
		}
	}
	return eligible
}

func (n *Finder) setTrackerCooldown(key string, result *discovery.AnnounceResult) {
	n.mu.Lock()
	defer n.mu.Unlock()
	if n.trackerCooldowns == nil {
		n.trackerCooldowns = make(map[string]time.Time)
	}
	delay := 10 * time.Second
	if result != nil {
		delay = result.RetryAfter()
	}
	n.trackerCooldowns[key] = time.Now().Add(delay)
}

type trackerReply struct {
	peers     []string
	responded bool
}

func (n *Finder) queryTrackers(ctx context.Context, targets []*trackerTarget, hash [20]byte, local string) TrackerResults {
	jobs := make(chan int, len(targets))
	replies := make([]trackerReply, len(targets))
	for i := range targets {
		jobs <- i
	}
	close(jobs)
	var workers sync.WaitGroup
	for range min(trackerWorkers, len(targets)) {
		workers.Go(func() {
			for i := range jobs {
				if ctx.Err() != nil {
					return
				}
				replies[i] = n.queryTracker(ctx, targets[i], hash, local)
			}
		})
	}
	workers.Wait()
	var result TrackerResults
	seen := make(map[string]bool)
	for _, reply := range replies {
		if reply.responded {
			result.Responded++
		}
		for _, peer := range reply.peers {
			if !seen[peer] && len(result.Peers) < maxTrackerCandidates {
				seen[peer] = true
				result.Peers = append(result.Peers, peer)
			}
		}
	}
	return result
}

func (n *Finder) queryTracker(ctx context.Context, target *trackerTarget, hash [20]byte, local string) trackerReply {
	var peerID [20]byte
	if _, err := rand.Read(peerID[:]); err != nil {
		return trackerReply{}
	}
	request, cancel := context.WithTimeout(ctx, 6*time.Second)
	defer cancel()
	result, err := target.announce(request, hash, peerID, n.Port)
	n.setTrackerCooldown(target.key, result)
	if err != nil {
		return trackerReply{}
	}
	return trackerReply{peers: n.trackerCandidates(result.Peers, target.allowLAN, local), responded: true}
}

func (n *Finder) trackerCandidates(peers []discovery.PeerEndpoint, allowLAN bool, local string) []string {
	seen := make(map[string]bool)
	var candidates []string
	for _, peer := range peers {
		endpoint := peer.String()
		if endpoint == local || peer.Port == 0 || seen[endpoint] ||
			peer.IP.IsLoopback() && peer.Port == n.Port {
			continue
		}
		class, err := transport.ClassifyEndpoint(endpoint)
		if err != nil || !(n.Route == Mesh && class == transport.TransportYggdrasil ||
			n.Route == Direct && class.IsDirect() && (allowLAN || class != transport.TransportLAN)) {
			continue
		}
		seen[endpoint] = true
		candidates = append(candidates, endpoint)
		if len(candidates) == maxTrackerCandidates {
			break
		}
	}
	return candidates
}
