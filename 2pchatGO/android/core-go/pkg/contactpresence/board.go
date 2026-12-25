package contactpresence

import (
	"encoding/base64"
	"io"
	"net/http"
	"strings"
	"sync"
	"time"
)

const boardTTL = 45 * time.Second

type Board struct {
	mu      sync.Mutex
	records map[string]entry
	limit   int
	now     func() time.Time
}

type entry struct {
	wire    [wireSize]byte
	expires time.Time
}

func NewBoard(limit int) *Board {
	return &Board{limit: limit, records: make(map[string]entry), now: time.Now}
}

func (b *Board) Sweep() {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.expire(b.now())
}

func (b *Board) expire(now time.Time) {
	for id, record := range b.records {
		if !record.expires.After(now) {
			delete(b.records, id)
		}
	}
}

func (b *Board) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	id, ok := strings.CutPrefix(r.URL.Path, "/v1/slot/")
	if !ok || r.URL.RawQuery != "" || r.URL.EscapedPath() != r.URL.Path || len(id) != 43 {
		w.WriteHeader(http.StatusNotFound)
		return
	}
	if _, err := base64.RawURLEncoding.Strict().DecodeString(id); err != nil {
		w.WriteHeader(http.StatusNotFound)
		return
	}
	switch r.Method {
	case http.MethodGet:
		if r.ContentLength != 0 {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		b.get(w, id)
	case http.MethodPut:
		b.put(w, r, id)
	default:
		w.Header().Set("Allow", "GET, PUT")
		w.WriteHeader(http.StatusMethodNotAllowed)
	}
}

func (b *Board) get(w http.ResponseWriter, id string) {
	b.mu.Lock()
	value, ok := b.records[id]
	if ok && !value.expires.After(b.now()) {
		delete(b.records, id)
		ok = false
	}
	b.mu.Unlock()
	if !ok {
		w.WriteHeader(http.StatusNotFound)
		return
	}
	w.Header().Set("Content-Type", "application/octet-stream")
	_, _ = w.Write(value.wire[:])
}

func (b *Board) put(w http.ResponseWriter, r *http.Request, id string) {
	var value entry
	if r.ContentLength != wireSize {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	if _, err := io.ReadFull(r.Body, value.wire[:]); err != nil {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	b.mu.Lock()
	now := b.now()
	_, exists := b.records[id]
	if !exists && len(b.records) >= b.limit {
		b.expire(now)
		if len(b.records) >= b.limit {
			b.mu.Unlock()
			w.WriteHeader(http.StatusServiceUnavailable)
			return
		}
	}
	value.expires = now.Add(boardTTL)
	b.records[id] = value
	b.mu.Unlock()
	w.WriteHeader(http.StatusNoContent)
}
