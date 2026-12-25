package engine

import (
	"archive/zip"
	"bytes"
	"crypto/rand"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"io"
	"os"
	"strings"
	"time"

	"twopchat/core/pkg/session"
)

// Stickers and sticker packs as the Kotlin client has them: a sticker is a
// WebP file with a reserved name, a pack is a ZIP with pack.json. A pack is
// opened in memory and every sticker is sealed on its own; names inside the
// archive never become paths.
const (
	typeStickerPackRequest = "sticker_pack_request"

	stickerPrefix     = "2psticker_"
	stickerPackPrefix = "2pstickerpack_"
	stickerPackSuffix = ".2psticker"

	maxStickerSide     = 512
	maxStickerStatic   = 512 << 10
	maxStickerAnimated = 1 << 20
	maxStickerFrames   = 180
	maxStickerMillis   = 5000
	maxPackStickers    = 120
	maxStickerEmoji    = 8        // runes
	maxPackBytes       = 32 << 20 // Kotlin allows 100 MiB; a pack is opened in memory
	maxPackManifest    = 128 << 10
	stickerAskGap      = 10 * time.Second
)

// KindStickerPack: a contact asks for the pack ID.
const KindStickerPack = "stickerPack"

// Sticker is one sticker of a pack; Meta is the metadata of the sealed WebP.
type Sticker struct {
	ID    string `json:"id"`
	Emoji string `json:"emoji"`
	Meta  string `json:"meta"`
}

// StickerPack is a pack stored on this device.
type StickerPack struct {
	ID       string    `json:"id"`
	Title    string    `json:"title"`
	Author   string    `json:"author"`
	Stickers []Sticker `json:"stickers"`
}

// validSticker checks the size, the container and the animation of a sticker
// before anything decodes it.
func validSticker(data []byte) bool {
	if len(data) < 30 || !isWebP(data) || len(data) > maxStickerAnimated ||
		int64(binary.LittleEndian.Uint32(data[4:]))+8 != int64(len(data)) {
		return false
	}
	width, height, animated := 0, 0, false
	u24 := func(b []byte) int { return int(b[0]) | int(b[1])<<8 | int(b[2])<<16 }
	switch string(data[12:16]) {
	case "VP8X":
		width, height, animated = 1+u24(data[24:]), 1+u24(data[27:]), data[20]&2 != 0
	case "VP8 ":
		if data[23] != 0x9d || data[24] != 0x01 || data[25] != 0x2a {
			return false
		}
		width = int(binary.LittleEndian.Uint16(data[26:]) & 0x3fff)
		height = int(binary.LittleEndian.Uint16(data[28:]) & 0x3fff)
	case "VP8L":
		if data[20] != 0x2f {
			return false
		}
		size := binary.LittleEndian.Uint32(data[21:])
		width, height = 1+int(size&0x3fff), 1+int(size>>14&0x3fff)
	}
	if width < 1 || height < 1 || width > maxStickerSide || height > maxStickerSide {
		return false
	}
	if !animated {
		return len(data) <= maxStickerStatic
	}
	frames, millis, header := 0, 0, false
	for pos := 12; pos < len(data); {
		if pos+8 > len(data) {
			return false
		}
		size := int64(binary.LittleEndian.Uint32(data[pos+4:]))
		end := int64(pos) + 8 + size + size&1
		if end > int64(len(data)) {
			return false
		}
		switch string(data[pos : pos+4]) {
		case "ANIM":
			header = size >= 6
		case "ANMF":
			if size < 16 {
				return false
			}
			frame := data[pos+8:]
			if 2*u24(frame)+1+u24(frame[6:]) > width || 2*u24(frame[3:])+1+u24(frame[9:]) > height || u24(frame[12:]) < 1 {
				return false
			}
			frames, millis = frames+1, millis+u24(frame[12:])
		}
		pos = int(end)
	}
	return header && frames >= 1 && frames <= maxStickerFrames && millis <= maxStickerMillis
}

func safeStickerID(value, fallback string) string {
	var out strings.Builder
	for _, r := range strings.ToLower(value) {
		if r >= 'a' && r <= 'z' || r >= '0' && r <= '9' || r == '_' || r == '-' {
			out.WriteRune(r)
		} else {
			out.WriteByte('_')
		}
		if out.Len() == 40 {
			break
		}
	}
	if out.Len() == 0 {
		return fallback
	}
	return out.String()
}

func stickerFileName(pack, id string) string {
	return stickerPrefix + safeStickerID(pack, "pack") + "--" + safeStickerID(id, "sticker") + ".webp"
}

// ReadSticker returns a stored file if it is a sticker.
func (e *Engine) ReadSticker(f StoredFile) ([]byte, error) {
	ref, err := refOf(f)
	if err != nil || ref.FileSize > maxStickerAnimated {
		return nil, ErrFile
	}
	data, err := e.ReadFile(f)
	if err != nil || !validSticker(data) {
		return nil, ErrFile
	}
	return data, nil
}

// StoreSticker seals a sticker for a pack of this user.
func (e *Engine) StoreSticker(data []byte) (string, error) {
	if !validSticker(data) {
		return "", ErrFile
	}
	id, err := newFileID()
	if err != nil {
		return "", ErrFile
	}
	return e.PrepareData(data, "sticker.webp", id)
}

// SendableSticker prepares a copy of a stored sticker as message id.
func (e *Engine) SendableSticker(f StoredFile, pack, sticker, emoji, id string) (string, error) {
	data, err := e.ReadSticker(f)
	if err != nil {
		return "", err
	}
	return e.PrepareLabeledData(data, FileLabel{Name: stickerFileName(pack, sticker), Emoji: emoji}, id)
}

func newFileID() (string, error) {
	raw := make([]byte, 16)
	if _, err := rand.Read(raw); err != nil {
		return "", err
	}
	return hex.EncodeToString(raw), nil
}

type packManifest struct {
	Format   int           `json:"format"`
	PackID   string        `json:"pack_id"`
	Title    string        `json:"title"`
	Author   string        `json:"author"`
	Stickers []packSticker `json:"stickers"`
}

type packSticker struct {
	ID     string `json:"sticker_id"`
	Emoji  string `json:"emoji"`
	File   string `json:"file"`
	SHA256 string `json:"sha256"`
}

// ImportStickerPack opens a received pack and seals its stickers.
func (e *Engine) ImportStickerPack(f StoredFile) (StickerPack, error) {
	ref, err := refOf(f)
	if err != nil || ref.FileSize > maxPackBytes {
		return StickerPack{}, ErrFile
	}
	var archive bytes.Buffer
	archive.Grow(int(ref.FileSize))
	if err := e.decryptFile(ref, &archive); err != nil {
		return StickerPack{}, ErrFile
	}
	return e.importPack(archive.Bytes())
}

// ImportStickerPackFile opens a pack from a file the user chose.
func (e *Engine) ImportStickerPackFile(path string) (StickerPack, error) {
	in, err := os.Open(path)
	if err != nil {
		return StickerPack{}, ErrFile
	}
	defer func() { _ = in.Close() }()
	data, err := io.ReadAll(io.LimitReader(in, maxPackBytes+1))
	if err != nil || len(data) > maxPackBytes {
		return StickerPack{}, ErrFile
	}
	return e.importPack(data)
}

func (e *Engine) importPack(archive []byte) (StickerPack, error) {
	pack, files, err := openPack(archive)
	if err != nil {
		return StickerPack{}, err
	}
	for i := range pack.Stickers {
		if pack.Stickers[i].Meta, err = e.StoreSticker(files[i]); err != nil {
			e.DeleteStickers(pack.Stickers[:i])
			return StickerPack{}, ErrFile
		}
	}
	return pack, nil
}

// DeleteStickers removes sealed stickers of a pack.
func (e *Engine) DeleteStickers(stickers []Sticker) {
	for _, s := range stickers {
		_ = e.DeleteFile(StoredFile{e.Fingerprint, true, s.Meta})
	}
}

// openPack checks an archive and returns the pack with its files in order.
func openPack(archive []byte) (StickerPack, [][]byte, error) {
	none := func() (StickerPack, [][]byte, error) { return StickerPack{}, nil, ErrFile }
	reader, err := zip.NewReader(bytes.NewReader(archive), int64(len(archive)))
	if err != nil || len(reader.File) > maxPackStickers+1 {
		return none()
	}
	entries := map[string][]byte{}
	total := 0
	for _, entry := range reader.File {
		limit := maxStickerAnimated
		if entry.Name == "pack.json" {
			limit = maxPackManifest
		} else if !strings.HasSuffix(strings.ToLower(entry.Name), ".webp") || strings.ContainsAny(entry.Name, "/\\") {
			return none()
		}
		if entries[entry.Name] != nil {
			return none()
		}
		in, err := entry.Open()
		if err != nil {
			return none()
		}
		// The size an entry claims may be a lie.
		data, err := io.ReadAll(io.LimitReader(in, int64(limit)+1))
		_ = in.Close()
		if total += len(data); err != nil || len(data) == 0 || len(data) > limit || total > maxPackBytes {
			return none()
		}
		entries[entry.Name] = data
	}
	var manifest packManifest
	if json.Unmarshal(entries["pack.json"], &manifest) != nil || manifest.Format != 1 ||
		len(manifest.Stickers) < 1 || len(manifest.Stickers) > maxPackStickers {
		return none()
	}
	pack := StickerPack{
		ID:     safeStickerID(manifest.PackID, "pack"),
		Title:  profileText(manifest.Title, 80, false),
		Author: profileText(manifest.Author, 80, false),
	}
	if pack.Title == "" || pack.Author == "" {
		return none()
	}
	var files [][]byte
	seen := map[string]bool{}
	for _, item := range manifest.Stickers {
		id := safeStickerID(item.ID, "sticker")
		data := entries[item.File]
		sum := sha256.Sum256(data)
		if seen[id] || item.File == "pack.json" || !validSticker(data) ||
			item.SHA256 != "" && !strings.EqualFold(item.SHA256, hex.EncodeToString(sum[:])) {
			return none()
		}
		seen[id] = true
		pack.Stickers = append(pack.Stickers, Sticker{ID: id, Emoji: profileText(item.Emoji, maxStickerEmoji, false)})
		files = append(files, data)
	}
	return pack, files, nil
}

// ExportStickerPack prepares a pack as a file to send as message id.
func (e *Engine) ExportStickerPack(pack StickerPack, id string) (string, error) {
	if len(pack.Stickers) < 1 || len(pack.Stickers) > maxPackStickers {
		return "", ErrFile
	}
	manifest := packManifest{Format: 1, PackID: safeStickerID(pack.ID, "pack"),
		Title: profileText(pack.Title, 80, false), Author: profileText(pack.Author, 80, false)}
	if manifest.Title == "" || manifest.Author == "" {
		return "", ErrFile
	}
	var archive bytes.Buffer
	out := zip.NewWriter(&archive)
	add := func(name string, data []byte) error {
		// Stickers are compressed already.
		w, err := out.CreateHeader(&zip.FileHeader{Name: name, Method: zip.Store})
		if err == nil {
			_, err = w.Write(data)
		}
		return err
	}
	seen := map[string]bool{}
	for _, s := range pack.Stickers {
		data, err := e.ReadSticker(StoredFile{e.Fingerprint, true, s.Meta})
		name := stickerFileName(pack.ID, s.ID)
		if err != nil || seen[name] || archive.Len()+len(data) > maxPackBytes-maxPackManifest || add(name, data) != nil {
			return "", ErrFile
		}
		seen[name] = true
		sum := sha256.Sum256(data)
		manifest.Stickers = append(manifest.Stickers, packSticker{
			ID: safeStickerID(s.ID, "sticker"), Emoji: profileText(s.Emoji, maxStickerEmoji, false), File: name, SHA256: hex.EncodeToString(sum[:]),
		})
	}
	encoded, err := json.Marshal(manifest)
	if err != nil || add("pack.json", encoded) != nil || out.Close() != nil {
		return "", ErrFile
	}
	return e.PrepareData(archive.Bytes(), stickerPackPrefix+manifest.PackID+stickerPackSuffix, id)
}

// AskStickerPack asks an online contact for a pack it sent a sticker of.
func (e *Engine) AskStickerPack(fingerprint, pack string) error {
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
	return e.sendOn(fingerprint, s, map[string]any{"type": typeStickerPackRequest, "pack_id": safeStickerID(pack, "pack")})
}

// receiveStickerRequest handles the frame and reports whether msg was one.
func (e *Engine) receiveStickerRequest(p *peer, s *session.Session, msg map[string]any) bool {
	if msg["type"] != typeStickerPackRequest {
		return false
	}
	id, ok := msg["pack_id"].(string)
	e.mu.Lock()
	ok = ok && id != "" && !e.closed && p.contact && p.session == s && time.Since(p.packAsked) >= stickerAskGap
	if ok {
		p.packAsked = time.Now()
	}
	e.mu.Unlock()
	if ok {
		e.bus.publish(Event{Kind: KindStickerPack, Peer: p.fingerprint, ID: safeStickerID(id, "pack")})
	}
	return true
}
