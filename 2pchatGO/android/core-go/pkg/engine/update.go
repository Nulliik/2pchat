package engine

import (
	"context"
	"net"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"twopchat/core/pkg/preview"
	"twopchat/core/pkg/update"
)

// New versions are asked for over the routes that the user allows: through Tor if
// the internet address must stay hidden, and then not at all without Tor.

type updates struct {
	mu     sync.Mutex
	found  *update.Release // the last one that was verified
	cancel context.CancelFunc
	done   atomic.Int64

	client func(dial func(ctx context.Context, network, address string) (net.Conn, error)) *update.Client // of tests
}

func (e *Engine) updateClient(tor bool) (*update.Client, error) {
	dial, err := e.updateDial(tor)
	if err != nil {
		return nil, err
	}
	if e.updates.client != nil {
		return e.updates.client(dial), nil
	}
	return update.NewClient(update.Key(), dial), nil
}

// updateDial returns how the internet may be reached now.
func (e *Engine) updateDial(tor bool) (func(ctx context.Context, network, address string) (net.Conn, error), error) {
	return e.internetDial(tor, nil)
}

// internetDial returns how the internet may be reached now. check sees the
// address of a connection that no proxy makes.
func (e *Engine) internetDial(tor bool, check func(network, address string, c syscall.RawConn) error) (func(ctx context.Context, network, address string) (net.Conn, error), error) {
	e.mu.Lock()
	defer e.mu.Unlock()
	proxy := ""
	switch {
	case e.closed:
		return nil, ErrClosed
	case tor || !e.allowedLocked(Direct):
		if r := e.routes[Onion]; r != nil && e.allowedLocked(Onion) {
			proxy = r.proxy
		}
		if proxy == "" {
			return nil, ErrRoute
		}
	case e.proxy == "":
		return (&net.Dialer{Timeout: 15 * time.Second, Control: check}).DialContext, nil
	default:
		proxy = e.proxy
	}
	return func(ctx context.Context, network, address string) (net.Conn, error) {
		return preview.ProxyDial(ctx, proxy, network, address)
	}, nil
}

// CheckUpdate returns a version after current for a platform, or nil.
func (e *Engine) CheckUpdate(current, platform string, tor bool) (*update.Release, error) {
	client, err := e.updateClient(tor)
	if err != nil {
		return nil, err
	}
	found, err := client.Check(e.ctx, current, platform)
	if err != nil {
		return nil, err
	}
	e.updates.mu.Lock()
	e.updates.found = found
	e.updates.mu.Unlock()
	return found, nil
}

// DownloadUpdate fetches what CheckUpdate found and returns its path.
func (e *Engine) DownloadUpdate(dir string, tor bool) (string, error) {
	client, err := e.updateClient(tor)
	if err != nil {
		return "", err
	}
	ctx, cancel := context.WithCancel(e.ctx)
	defer cancel()
	u := &e.updates
	u.mu.Lock()
	found := u.found
	if found == nil || u.cancel != nil {
		u.mu.Unlock()
		return "", preview.ErrBusy
	}
	u.cancel = cancel
	u.done.Store(0)
	u.mu.Unlock()
	defer func() {
		u.mu.Lock()
		u.cancel = nil
		u.mu.Unlock()
	}()
	return client.Download(ctx, found, dir, u.done.Store)
}

// UpdateProgress returns how much of the file is here.
func (e *Engine) UpdateProgress() int64 { return e.updates.done.Load() }

// CancelUpdate ends fetching.
func (e *Engine) CancelUpdate() {
	e.updates.mu.Lock()
	defer e.updates.mu.Unlock()
	if e.updates.cancel != nil {
		e.updates.cancel()
	}
}

// UnpackUpdate checks a fetched package again and unpacks it.
func (e *Engine) UnpackUpdate(path, dir string) error {
	e.updates.mu.Lock()
	found := e.updates.found
	e.updates.mu.Unlock()
	if found == nil {
		return update.ErrUpdate
	}
	if err := update.CheckFile(path, found.File); err != nil {
		return err
	}
	return update.Unpack(path, dir)
}
