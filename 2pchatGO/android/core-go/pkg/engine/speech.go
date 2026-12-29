package engine

import (
	"compress/gzip"
	"crypto/sha256"
	_ "embed"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"time"
)

//go:embed speech_models.json
var speechCatalog []byte

type speechPack struct {
	Bytes, Raw int64
	SHA256     string
}

var errSpeechPack = errors.New("invalid speech pack")

// DownloadSpeechPack uses the same route policy as app updates. Only a pinned
// model identifier is sent to GitHub. Audio stays in the Android decoder.
func (e *Engine) DownloadSpeechPack(name, dir string, tor bool) error {
	var catalog map[string]speechPack
	if json.Unmarshal(speechCatalog, &catalog) != nil {
		return errSpeechPack
	}
	pack, ok := catalog[name]
	if !ok || dir == "" {
		return errSpeechPack
	}
	dial, err := e.updateDial(tor)
	if err != nil {
		return err
	}
	const base = "https://raw.githubusercontent.com/dkaraush/tinyasr/8bdecc4d2bdd3eb53f3c7961372f8b102ea86dd0/models/"
	req, err := http.NewRequestWithContext(e.ctx, http.MethodGet, base+name+".tzf.gz", nil)
	if err != nil {
		return err
	}
	client := http.Client{Transport: &http.Transport{DialContext: dial, DisableCompression: true, DisableKeepAlives: true}, Timeout: 5 * time.Minute, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return errSpeechPack
	}
	return pack.install(resp.Body, dir)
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
