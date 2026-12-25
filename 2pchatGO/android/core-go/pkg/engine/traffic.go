package engine

import (
	"encoding/json"
	"net"
	"path"
	"regexp"
	"slices"
	"strings"
	"sync"

	"twopchat/core/pkg/session"
)

// What the traffic of sessions was for. Service is the rest of what went over
// the wire: handshakes, encryption, receipts, keepalive and profiles.
const (
	TrafficMessages = "messages"
	TrafficPhotos   = "photos"
	TrafficVideos   = "videos"
	TrafficGIFs     = "gifs"
	TrafficStickers = "stickers"
	TrafficVoice    = "voice"
	TrafficFiles    = "files"
	TrafficService  = "service"
)

// Traffic is what one route carried for one purpose since the engine started.
// The overhead of Yggdrasil and Tor themselves, and of searches, is not in it.
type Traffic struct {
	Route         Route  `json:"route"`
	Kind          string `json:"kind"`
	Sent          int64  `json:"sent"`
	Received      int64  `json:"received"`
	SentItems     int64  `json:"sentItems"`
	ReceivedItems int64  `json:"receivedItems"`
}

type trafficKey struct {
	route Route
	kind  string
}

type traffic struct {
	mu   sync.Mutex
	kind map[trafficKey]*Traffic
	wire map[Route]*Traffic
}

func (t *traffic) add(route Route, kind string, sent, received, sentItems, receivedItems int64) {
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.kind == nil {
		t.kind = map[trafficKey]*Traffic{}
	}
	key := trafficKey{route, kind}
	c := t.kind[key]
	if c == nil {
		c = &Traffic{Route: route, Kind: kind}
		t.kind[key] = c
	}
	c.Sent += sent
	c.Received += received
	c.SentItems += sentItems
	c.ReceivedItems += receivedItems
}

func (t *traffic) addWire(route Route, sent, received int) {
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.wire == nil {
		t.wire = map[Route]*Traffic{}
	}
	c := t.wire[route]
	if c == nil {
		c = &Traffic{Route: route, Kind: TrafficService}
		t.wire[route] = c
	}
	c.Sent += int64(sent)
	c.Received += int64(received)
}

// Traffic returns the counters that are not zero.
func (e *Engine) Traffic() []Traffic {
	e.traffic.mu.Lock()
	defer e.traffic.mu.Unlock()
	var out []Traffic
	rest := map[Route]Traffic{}
	for route, c := range e.traffic.wire {
		rest[route] = *c
	}
	for _, c := range e.traffic.kind {
		out = append(out, *c)
		r := rest[c.Route]
		r.Sent -= c.Sent
		r.Received -= c.Received
		rest[c.Route] = r
	}
	for _, r := range rest {
		// What is being counted just now may be ahead of the wire.
		r.Sent, r.Received = max(0, r.Sent), max(0, r.Received)
		if r.Kind != "" && r.Sent+r.Received > 0 {
			out = append(out, r)
		}
	}
	slices.SortFunc(out, func(a, b Traffic) int {
		return strings.Compare(string(a.Route)+a.Kind, string(b.Route)+b.Kind)
	})
	return out
}

// meteredConn counts the bytes of a session.
type meteredConn struct {
	net.Conn
	route   Route
	traffic *traffic
}

func (c meteredConn) Read(p []byte) (int, error) {
	n, err := c.Conn.Read(p)
	c.traffic.addWire(c.route, 0, n)
	return n, err
}

func (c meteredConn) Write(p []byte) (int, error) {
	n, err := c.Conn.Write(p)
	c.traffic.addWire(c.route, n, 0)
	return n, err
}

func (e *Engine) metered(conn net.Conn, route Route) net.Conn {
	return meteredConn{conn, route, &e.traffic}
}

// routeNow is for the receiving side: the session's own lock is held while a
// frame is written.
func (e *Engine) routeNow(p *peer) Route {
	e.mu.Lock()
	defer e.mu.Unlock()
	return p.route
}

func sessionRoute(s *session.Session) Route {
	switch {
	case s.IsTorTransport():
		return Onion
	case s.IsYggdrasilTransport():
		return Mesh
	}
	return Direct
}

func frameSize(fields map[string]any) int64 {
	raw, err := json.Marshal(fields)
	if err != nil {
		return 0
	}
	return int64(len(raw))
}

var voiceFile = regexp.MustCompile(`^voice_[0-9]{1,20}\.(m4a|aac|ogg|opus)$`)

// trafficKind tells by the name what a file is. Both clients name them so.
func trafficKind(meta fileRef) string {
	name := strings.ToLower(meta.FileName)
	if strings.HasPrefix(name, stickerPrefix) || strings.HasPrefix(name, stickerPackPrefix) || name == "sticker.webp" {
		return TrafficStickers
	}
	if voiceFile.MatchString(name) {
		return TrafficVoice
	}
	switch path.Ext(name) {
	case ".gif":
		return TrafficGIFs
	case ".jpg", ".jpeg", ".png", ".webp", ".bmp", ".heic":
		return TrafficPhotos
	case ".mp4", ".m4v", ".mov", ".webm", ".3gp", ".mkv", ".avi":
		return TrafficVideos
	}
	return TrafficFiles
}
