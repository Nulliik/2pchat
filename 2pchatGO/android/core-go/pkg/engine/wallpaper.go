package engine

import (
	"bytes"
	"encoding/base64"

	"twopchat/core/pkg/session"
)

// A wallpaper set "for both" goes to the contact with the Kotlin client's
// direct_wallpaper_update. It is accepted from saved contacts only and sealed
// like every file.
const (
	typeWallpaper      = "direct_wallpaper_update"
	wallpaperTarget    = 400 << 10 // of the pictures made here; slow overlays carry them
	maxWallpaper       = 1400 << 10
	maxWallpaperDim    = 80
	maxWallpaperFrames = 8 // accepted from a peer per session
)

// KindWallpaper: Text is the stored picture's metadata, empty when removed;
// Done is the dimming in percent and Own whether it is blurred.
const KindWallpaper = "wallpaper"

// SendWallpaper gives an online contact the picture of a file prepared here.
// Empty metadata removes the contact's wallpaper.
func (e *Engine) SendWallpaper(fingerprint, raw string, dim int, blur bool) error {
	data := []byte(nil)
	if raw != "" {
		var err error
		if data, err = e.ReadFile(StoredFile{e.Fingerprint, true, raw}); err != nil {
			return err
		}
		if !validWallpaper(data) {
			return ErrFile
		}
	}
	e.mu.Lock()
	p := e.peers[fingerprint]
	if p == nil || !p.contact {
		e.mu.Unlock()
		return ErrPeer
	}
	s, online := p.session, !e.closed && p.online()
	e.mu.Unlock()
	if !online {
		return ErrOffline
	}
	return e.sendOn(fingerprint, s, map[string]any{
		"type": typeWallpaper, "wallpaper_data": base64.StdEncoding.EncodeToString(data),
		"dimming": min(max(dim, 0), maxWallpaperDim), "is_blur": blur,
	})
}

func validWallpaper(data []byte) bool {
	return len(data) <= maxWallpaper && isPicture(data)
}

// receiveWallpaper handles the frame and reports whether msg was one.
func (e *Engine) receiveWallpaper(p *peer, s *session.Session, msg map[string]any) bool {
	if msg["type"] != typeWallpaper {
		return false
	}
	e.mu.Lock()
	ok := !e.closed && p.contact && p.session == s && p.wallpaperFrames < maxWallpaperFrames
	if ok {
		p.wallpaperFrames++
	}
	e.mu.Unlock()
	encoded, text := msg["wallpaper_data"].(string)
	if !ok || !text || len(encoded) > base64.StdEncoding.EncodedLen(maxWallpaper) {
		return true
	}
	meta := ""
	if encoded != "" {
		data, err := base64.StdEncoding.DecodeString(encoded)
		if err != nil || !validWallpaper(data) {
			return true
		}
		id, err := newFileID()
		if err != nil {
			return true
		}
		if meta, err = e.sealFile(bytes.NewReader(data), int64(len(data)), FileLabel{Name: "wallpaper"}, id); err != nil {
			return true
		}
	}
	dim := 30
	if value, ok := msg["dimming"].(float64); ok {
		dim = int(min(max(value, 0), maxWallpaperDim))
	}
	blur, _ := msg["is_blur"].(bool)
	e.bus.publish(Event{Kind: KindWallpaper, Peer: p.fingerprint, Text: meta, Done: int64(dim), Own: blur})
	return true
}
