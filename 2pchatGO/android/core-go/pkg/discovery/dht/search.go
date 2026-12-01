package dht

import (
	"context"
	"crypto/rand"
	"net/netip"
	"sort"
	"sync"
	"time"
)

const (
	lookupBudget   = 32
	maxPending     = 64
	parallelism    = 4
	announceBudget = 8
	maxPeers       = 16
)

type Result struct {
	Peers     []netip.AddrPort
	Responded int
	Announced int
}

type contact struct {
	address netip.AddrPort
	id      nodeID
	seed    bool
}

type publication struct {
	contact
	token string
}

// Search finds addresses, then publishes the current TCP port at the closest
// responding nodes. An invalid bootstrap address selects the built-in list.
func Search(ctx context.Context, bootstrap netip.AddrPort, hash [20]byte, port int) Result {
	if port < 1 || port > 65535 || ctx.Err() != nil {
		return Result{}
	}
	var id nodeID
	if _, err := rand.Read(id[:]); err != nil {
		return Result{}
	}
	args := arguments{ID: string(id[:]), InfoHash: string(hash[:])}
	seeds := []netip.AddrPort{bootstrap}
	if !bootstrap.IsValid() {
		seeds = resolveBootstrap(ctx)
	}
	lookup, cancel := context.WithTimeout(ctx, 8*time.Second)
	result, publications := walk(lookup, seeds, args, nodeID(hash), bootstrap)
	cancel()
	result.Announced = publish(ctx, args, nodeID(hash), port, publications)
	return result
}

func walk(ctx context.Context, addresses []netip.AddrPort, args arguments, hash nodeID, bootstrap netip.AddrPort) (Result, []publication) {
	local := isLocal(bootstrap)
	var result Result
	var publications []publication
	var pending []contact
	nodesSeen := make(map[netip.AddrPort]bool)
	peersSeen := make(map[netip.AddrPort]bool)
	for _, endpoint := range addresses {
		if !nodesSeen[endpoint] {
			pending = append(pending, contact{address: endpoint, seed: true})
			nodesSeen[endpoint] = true
		}
	}
	for queried := 0; ctx.Err() == nil && len(pending) > 0 && queried < lookupBudget; {
		sort.SliceStable(pending, func(i, j int) bool {
			if pending[i].seed != pending[j].seed {
				return pending[i].seed
			}
			return closer(pending[i].id, pending[j].id, hash)
		})
		count := min(parallelism, len(pending), lookupBudget-queried)
		batch := pending[:count]
		pending = pending[count:]
		queried += count
		replies := queryPeers(ctx, batch, args)
		for i, r := range replies {
			if r.ID == "" {
				continue
			}
			result.Responded++
			if len(r.Token) > 0 && len(r.Token) <= 64 {
				publications = append(publications, publication{
					contact: contact{address: batch[i].address, id: nodeID([]byte(r.ID))}, token: r.Token,
				})
			}
			for _, value := range r.Values {
				endpoint := compactEndpoint(value)
				allowed := isPublic(endpoint)
				if local {
					allowed = isLocal(endpoint) && endpoint.Addr().IsLoopback() == bootstrap.Addr().IsLoopback()
				}
				if allowed && !peersSeen[endpoint] && len(result.Peers) < maxPeers {
					peersSeen[endpoint] = true
					result.Peers = append(result.Peers, endpoint)
				}
			}
			if !local {
				pending = appendReferrals(pending, nodesSeen, r.Nodes)
			}
		}
	}
	return result, publications
}

func queryPeers(ctx context.Context, batch []contact, args arguments) []reply {
	replies := make([]reply, len(batch))
	var workers sync.WaitGroup
	for i, node := range batch {
		workers.Go(func() { replies[i], _ = query(ctx, node.address, "get_peers", args) })
	}
	workers.Wait()
	return replies
}

func appendReferrals(pending []contact, seen map[netip.AddrPort]bool, compact string) []contact {
	const size = 20 + 6
	if len(compact)%size != 0 {
		return pending
	}
	for offset := 0; offset < len(compact) && len(seen) < maxPending; offset += size {
		entry := compact[offset : offset+size]
		address := compactEndpoint(entry[20:])
		if isPublic(address) && !seen[address] {
			seen[address] = true
			pending = append(pending, contact{address: address, id: nodeID([]byte(entry[:20]))})
		}
	}
	return pending
}

func publish(ctx context.Context, args arguments, hash nodeID, port int, publications []publication) int {
	sort.SliceStable(publications, func(i, j int) bool { return closer(publications[i].id, publications[j].id, hash) })
	publications = publications[:min(len(publications), announceBudget)]
	args.Port = port
	count := 0
	for len(publications) > 0 && ctx.Err() == nil {
		width := min(len(publications), parallelism)
		var accepted [parallelism]bool
		var workers sync.WaitGroup
		for i, publication := range publications[:width] {
			workers.Go(func() {
				announce := args
				announce.Token = publication.token
				response, ok := query(ctx, publication.address, "announce_peer", announce)
				accepted[i] = ok && response.ID == string(publication.id[:])
			})
		}
		workers.Wait()
		for _, ok := range accepted[:width] {
			if ok {
				count++
			}
		}
		publications = publications[width:]
	}
	return count
}

func closer(a, b, target nodeID) bool {
	for i, value := range target {
		if left, right := a[i]^value, b[i]^value; left != right {
			return left < right
		}
	}
	return false
}
