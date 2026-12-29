package engine

import (
	"compress/gzip"
	"context"
	"crypto/sha256"
	_ "embed"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"time"

	"twopchat/core/pkg/preview"
)

//go:embed speech_models.json
var speechCatalog []byte

type speechPack struct {
	Bytes, Raw int64
	SHA256     string
}

var (
	errSpeechPack = errors.New("invalid speech pack")

	// ErrSpeechDownload means that a speech pack did not arrive.
	ErrSpeechDownload = errors.New("speech_download")
	// ErrSpeechCanceled means that the user stopped the download.
	ErrSpeechCanceled = errors.New("speech_canceled")
)

const (
	speechIdle  = time.Minute // without a single byte
	speechTries = 4           // in a row without progress
	speechPart  = ".speech-part-"
)

// speechDownloads are the packs that arrive now.
type speechDownloads struct {
	mu     sync.Mutex
	active map[string]*speechDownload

	base  string        // of tests
	pause time.Duration // of tests
}

type speechDownload struct {
	cancel   context.CancelFunc
	canceled atomic.Bool
	done     atomic.Int64
}

// DownloadSpeechPack uses the same route policy as app updates. Only a pinned
// model identifier is sent to GitHub. Audio stays in the Android decoder.
// What arrived before a lost connection is kept, and the next call goes on from there.
func (e *Engine) DownloadSpeechPack(name, dir string, tor bool) error {
	var catalog map[string]speechPack
	if json.Unmarshal(speechCatalog, &catalog) != nil {
		return ErrSpeechDownload
	}
	pack, ok := catalog[name]
	if !ok || dir == "" {
		return ErrSpeechDownload
	}
	return e.downloadSpeechPack(name, pack, dir, tor)
}

func (e *Engine) downloadSpeechPack(name string, pack speechPack, dir string, tor bool) error {
	if _, err := e.updateDial(tor); err != nil {
		return err
	}
	ctx, cancel := context.WithCancel(e.ctx)
	defer cancel()
	d := &speechDownload{cancel: cancel}
	s := &e.speech
	s.mu.Lock()
	if s.active[name] != nil {
		s.mu.Unlock()
		return preview.ErrBusy
	}
	if s.active == nil {
		s.active = make(map[string]*speechDownload)
	}
	s.active[name] = d
	base, pause := s.base, s.pause
	s.mu.Unlock()
	defer func() {
		s.mu.Lock()
		delete(s.active, name)
		s.mu.Unlock()
	}()
	if base == "" {
		base = "https://raw.githubusercontent.com/dkaraush/tinyasr/ded454fb883c967cbb970a866170ada4b7f85fc9/models/"
	}
	if pause == 0 {
		pause = 2 * time.Second
	}
	if os.MkdirAll(dir, 0o700) != nil {
		return ErrSpeechDownload
	}
	path := filepath.Join(dir, speechPart+pack.SHA256)
	part, err := os.OpenFile(path, os.O_RDWR|os.O_CREATE, 0o600)
	if err != nil {
		return ErrSpeechDownload
	}
	defer part.Close()

	for tries := 0; ; {
		before := d.done.Load()
		// The route is asked for again, since it may have changed meanwhile.
		dial, err := e.updateDial(tor)
		if err == nil {
			err = pack.fetch(ctx, dial, base+name+".tzf.gz", part, &d.done)
		}
		if d.canceled.Load() {
			os.Remove(path)
			return ErrSpeechCanceled
		}
		if err == nil {
			break
		}
		if tries++; d.done.Load() > before {
			tries = 1
		}
		if errors.Is(err, ErrRoute) {
			return err
		}
		if ctx.Err() != nil || tries >= speechTries {
			return ErrSpeechDownload
		}
		select {
		case <-ctx.Done():
		case <-time.After(pause * time.Duration(tries)):
		}
	}
	if _, err := part.Seek(0, io.SeekStart); err != nil {
		return ErrSpeechDownload
	}
	err = pack.install(part, dir)
	os.Remove(path) // a complete file is not needed again, a wrong one must not stay
	if err != nil {
		return ErrSpeechDownload
	}
	return nil
}

// fetch adds to part what it lacks.
func (p speechPack) fetch(ctx context.Context, dial func(ctx context.Context, network, address string) (net.Conn, error), url string, part *os.File, done *atomic.Int64) error {
	have, err := part.Seek(0, io.SeekEnd)
	if err != nil {
		return err
	}
	if have > p.Bytes {
		have = 0
	}
	done.Store(have)
	if have == p.Bytes {
		return nil
	}
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	idle := time.AfterFunc(speechIdle, cancel)
	defer idle.Stop()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return err
	}
	if have > 0 {
		req.Header.Set("Range", fmt.Sprintf("bytes=%d-", have))
	}
	client := http.Client{Transport: &http.Transport{DialContext: dial, DisableCompression: true, DisableKeepAlives: true}, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	switch {
	case resp.StatusCode == http.StatusOK:
		have = 0
	case have > 0 && resp.StatusCode == http.StatusPartialContent &&
		resp.Header.Get("Content-Range") == fmt.Sprintf("bytes %d-%d/%d", have, p.Bytes-1, p.Bytes):
	default:
		return errSpeechPack
	}
	if err := part.Truncate(have); err != nil {
		return err
	}
	if _, err := part.Seek(have, io.SeekStart); err != nil {
		return err
	}
	done.Store(have)
	buffer := make([]byte, 64<<10)
	for {
		n, err := resp.Body.Read(buffer)
		if n > 0 {
			idle.Reset(speechIdle)
			if have += int64(n); have > p.Bytes {
				part.Truncate(0)
				return errSpeechPack
			}
			if _, err := part.Write(buffer[:n]); err != nil {
				return err
			}
			done.Store(have)
		}
		if err != nil {
			if have == p.Bytes {
				return nil
			}
			return err
		}
	}
}

// SpeechPackProgress returns how much of a pack is here while it arrives.
func (e *Engine) SpeechPackProgress(name string) int64 {
	e.speech.mu.Lock()
	defer e.speech.mu.Unlock()
	if d := e.speech.active[name]; d != nil {
		return d.done.Load()
	}
	return 0
}

// CancelSpeechPack ends a download and removes what arrived.
func (e *Engine) CancelSpeechPack(name string) {
	e.speech.mu.Lock()
	defer e.speech.mu.Unlock()
	if d := e.speech.active[name]; d != nil {
		d.canceled.Store(true)
		d.cancel()
	}
}

func (p speechPack) install(body io.Reader, dir string) error {
	limited := &io.LimitedReader{R: body, N: p.Bytes + 1}
	reader, err := gzip.NewReader(limited)
	if err != nil {
		return err
	}
	defer reader.Close()
	if err = os.MkdirAll(dir, 0700); err != nil {
		return err
	}
	f, err := os.CreateTemp(dir, ".speech-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	h := sha256.New()
	n, err := io.Copy(io.MultiWriter(f, h), io.LimitReader(reader, p.Raw+1))
	closeErr := f.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	if limited.N != 1 || n != p.Raw || fmt.Sprintf("%x", h.Sum(nil)) != p.SHA256 {
		return errSpeechPack
	}
	return os.Rename(f.Name(), filepath.Join(dir, p.SHA256+".tzf"))
}
