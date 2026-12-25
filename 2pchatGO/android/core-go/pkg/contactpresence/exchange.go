package contactpresence

import (
	"bytes"
	"context"
	"crypto/rand"
	"errors"
	"io"
	"net"
	"net/http"
	"time"

	"twopchat/core/pkg/crypto"
)

var errBoard = errors.New("rendezvous unavailable")

// Exchange owns one challenge and a pair of mailboxes. Use it sequentially.
type Exchange struct {
	client   *http.Client
	baseURL  string
	address  string
	outgoing slot
	incoming slot
	ask      challenge
}

func NewExchange(
	search context.Context,
	identity *crypto.IdentityKeyPair, peer *crypto.X25519PublicKey,
	route, board, localAddress string,
	dial func(context.Context, string, string) (net.Conn, error),
) (*Exchange, error) {
	shared, err := crypto.DH(identity.Private, peer)
	if err != nil {
		return nil, err
	}
	defer crypto.Zeroize(shared)
	scope := route + "\n" + board
	e := &Exchange{baseURL: "http://" + board, address: localAddress}
	e.outgoing, err = mailbox(shared, scope, identity.Public, peer)
	if err != nil {
		return nil, err
	}
	e.incoming, err = mailbox(shared, scope, peer, identity.Public)
	if err != nil {
		crypto.Zeroize(e.outgoing.key[:])
		return nil, err
	}
	e.client = &http.Client{
		Transport: &http.Transport{DialContext: func(ctx context.Context, network, address string) (net.Conn, error) {
			if network != "tcp" || address != board {
				return nil, errBoard
			}
			// net/http can continue a dial after its first request is canceled.
			dialContext, cancel := context.WithCancel(ctx)
			defer cancel()
			stop := context.AfterFunc(search, cancel)
			defer stop()
			return dial(dialContext, network, address)
		}, DisableCompression: true,
			MaxIdleConns: 1, IdleConnTimeout: 5 * time.Second, MaxResponseHeaderBytes: 4096},
		Timeout: 10 * time.Second,
		CheckRedirect: func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
	if err := e.Reset(); err != nil {
		e.Close()
		return nil, err
	}
	return e, nil
}

func (e *Exchange) Reset() error {
	_, err := rand.Read(e.ask[:])
	return err
}

func (e *Exchange) Close() {
	e.client.CloseIdleConnections()
	crypto.Zeroize(e.outgoing.key[:])
	crypto.Zeroize(e.incoming.key[:])
}

// Lookup returns an address only after a fresh, authenticated challenge response.
func (e *Exchange) Lookup(ctx context.Context) (string, error) {
	remote, err := e.read(ctx)
	if err != nil {
		return "", err
	}
	wire, err := e.outgoing.seal(record{address: e.address, ask: e.ask, answer: remote.ask}, time.Now())
	if err != nil {
		return "", err
	}
	if err := e.publish(ctx, wire); err != nil {
		return "", err
	}
	if remote.answer == e.ask {
		return remote.address, nil
	}
	return "", nil
}

func (e *Exchange) read(ctx context.Context) (record, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, e.baseURL+e.incoming.path(), nil)
	if err != nil {
		return record{}, errBoard
	}
	response, err := e.client.Do(req)
	if err != nil {
		return record{}, errBoard
	}
	defer response.Body.Close()
	if response.StatusCode == http.StatusNotFound {
		return record{}, nil
	}
	if response.StatusCode != http.StatusOK {
		return record{}, errBoard
	}
	wire, err := io.ReadAll(io.LimitReader(response.Body, wireSize+1))
	if err != nil {
		return record{}, errBoard
	}
	// An untrusted board can return expired, malformed or unrelated ciphertext.
	// Keep publishing our challenge so the peer can replace the bad record.
	remote, _ := e.incoming.open(wire, time.Now())
	return remote, nil
}

func (e *Exchange) publish(ctx context.Context, wire []byte) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodPut, e.baseURL+e.outgoing.path(), bytes.NewReader(wire))
	if err != nil {
		return errBoard
	}
	req.Header.Set("Content-Type", "application/octet-stream")
	response, err := e.client.Do(req)
	if err != nil {
		return errBoard
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusNoContent {
		return errBoard
	}
	return nil
}
