package preview

import (
	"context"
	"encoding/base64"
	"errors"
	"net"
	"net/netip"
	"strconv"
	"strings"
	"time"

	"twopchat/core/pkg/contactpresence"
	"twopchat/core/pkg/crypto"
	"twopchat/core/pkg/transport"
)

const searchDuration = 2 * time.Minute

var ErrPresence = errors.New("presence")

type contactSearch struct {
	cancel  context.CancelFunc
	done    chan struct{}
	stopped bool
}

func (n *Node) StartPresence(board, local, proxy string) error {
	board, err := presenceAddress(n.Route, board)
	if err != nil {
		return err
	}
	local, err = presenceAddress(n.Route, local)
	if err != nil {
		return err
	}
	_, port, _ := net.SplitHostPort(local)
	if port != strconv.Itoa(n.Port) || board == local {
		return ErrPresence
	}
	dialer, _, err := routeDialer(n.Route, board, proxy)
	if err != nil {
		return ErrPresence
	}
	n.mu.Lock()
	defer n.mu.Unlock()
	if n.closed || n.peer == "" {
		return ErrOffline
	}
	if n.presence != nil || n.active != nil && n.active.IsOnline() {
		return ErrBusy
	}
	decoded, err := base64.StdEncoding.Strict().DecodeString(n.peer)
	if err != nil {
		return ErrPeer
	}
	peer, err := crypto.X25519PublicKeyFromBytes(decoded)
	if err != nil {
		return ErrPeer
	}
	ctx, cancel := context.WithTimeout(n.ctx, searchDuration)
	exchange, err := contactpresence.NewExchange(ctx, n.identity, peer, string(n.Route), board, local, dialer.DialContext)
	if err != nil {
		cancel()
		return ErrPresence
	}
	search := &contactSearch{cancel: cancel, done: make(chan struct{})}
	n.presence = search
	n.searchEnded = false
	n.wg.Add(1)
	go n.seekContact(ctx, search, exchange, proxy)
	return nil
}

func (n *Node) StopPresence() {
	n.mu.Lock()
	search := n.presence
	n.searchEnded = false
	if search != nil {
		search.stopped = true
	}
	n.mu.Unlock()
	if search != nil {
		search.cancel()
		<-search.done
	}
}

func (n *Node) seekContact(ctx context.Context, search *contactSearch, exchange *contactpresence.Exchange, proxy string) {
	defer n.wg.Done()
	defer func() {
		timedOut := errors.Is(ctx.Err(), context.DeadlineExceeded)
		search.cancel()
		exchange.Close()
		n.mu.Lock()
		n.presence = nil
		n.searchEnded = !search.stopped && timedOut
		close(search.done)
		n.mu.Unlock()
	}()
	ticker := time.NewTicker(2 * time.Second)
	defer ticker.Stop()
	for ctx.Err() == nil && !n.connected() {
		if remote, err := exchange.Lookup(ctx); err == nil && remote != "" {
			if address, err := presenceAddress(n.Route, remote); err == nil && n.dial(ctx, address, proxy) == nil {
				return
			}
			if err := exchange.Reset(); err != nil {
				return
			}
		}
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
	}
}

func (n *Node) connected() bool {
	n.mu.Lock()
	defer n.mu.Unlock()
	return n.active != nil && n.active.IsOnline()
}

func presenceAddress(route Route, address string) (string, error) {
	if len(address) > 68 {
		return "", ErrPresence
	}
	host, port, err := net.SplitHostPort(address)
	if err != nil || !validPort(port) {
		return "", ErrPresence
	}
	class, err := transport.ClassifyEndpoint(address)
	if err != nil {
		return "", ErrPresence
	}
	lowerHost := strings.ToLower(host)
	switch {
	case route == Mesh && class == transport.TransportYggdrasil:
		parsed, err := netip.ParseAddrPort(address)
		if err != nil {
			return "", ErrPresence
		}
		return parsed.String(), nil
	case route == Onion && class == transport.TransportTor && strings.HasSuffix(lowerHost, "d.onion"):
		return lowerHost + ":" + port, nil
	default:
		return "", ErrPresence
	}
}
