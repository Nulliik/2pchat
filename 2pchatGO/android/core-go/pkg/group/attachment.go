package group

import (
	"encoding/base64"
	"encoding/hex"
	"slices"
	"strconv"
	"strings"

	"twopchat/core/pkg/crypto"
)

// An attachment is cut into blocks, each encrypted with the key in its manifest
// and named by the hash of its ciphertext. The manifest is in the event; the
// blocks come from whoever has them.

const (
	MaxAttachment   = 512 << 20
	BlockSize       = 512 << 10
	minBlockSize    = 256 << 10
	MaxBlocks       = 1024
	MaxFiles        = 10 // of one message
	maxFileName     = 200
	maxMime         = 160
	blockOverhead   = 16
	attachmentNonce = crypto.GroupAEADNonceSize
)

// Manifest describes an attachment.
type Manifest struct {
	ID, Name, Mime string
	Size           int64
	Hash           string // of the content
	BlockSize      int64
	Key            []byte
	Blocks         []Block
}

// Block of an attachment.
type Block struct {
	CID, Nonce string
	Size       int64 // of the plaintext
}

// ParseManifest reads a manifest.
func ParseManifest(f Fields) (Manifest, error) {
	r := &reader{f: f}
	r.check(r.integer("version") == 1)
	m := Manifest{ID: r.token("attachment_id"), Name: FileName(r.str("file_name")), Mime: r.optional("mime_type"), Size: r.integer("plaintext_size"),
		Hash: r.hash("plaintext_sha256"), BlockSize: r.integer("chunk_size")}
	m.Key, _ = unbase64(r.data("content_key", crypto.GroupAEADKeySize))
	r.check(m.Size <= MaxAttachment && m.BlockSize >= minBlockSize && m.BlockSize <= BlockSize && units(m.Mime) <= maxMime && m.Name != "")
	if r.failed {
		return Manifest{}, ErrFrame
	}
	blocks := r.list("blocks", 0, MaxBlocks)
	r.check(int64(len(blocks)) == (m.Size+m.BlockSize-1)/m.BlockSize)
	for i, item := range blocks {
		b := Block{CID: item.hash("cid"), Nonce: item.data("nonce", attachmentNonce), Size: item.integer("plaintext_bytes")}
		want := min(m.BlockSize, m.Size-int64(i)*m.BlockSize)
		item.check(item.integer("index") == int64(i) && b.Size == want && item.integer("ciphertext_bytes") == want+blockOverhead)
		r.check(!item.failed)
		m.Blocks = append(m.Blocks, b)
	}
	if err := r.err(); err != nil {
		return Manifest{}, err
	}
	return m, nil
}

// Fields returns the manifest for an event.
func (m Manifest) Fields() Fields {
	blocks := make([]any, 0, len(m.Blocks))
	for i, b := range m.Blocks {
		blocks = append(blocks, Fields{"index": int64(i), "cid": b.CID, "nonce": b.Nonce, "plaintext_bytes": b.Size, "ciphertext_bytes": b.Size + blockOverhead})
	}
	return Fields{"version": int64(1), "attachment_id": m.ID, "file_name": m.Name, "mime_type": m.Mime, "plaintext_size": m.Size,
		"plaintext_sha256": m.Hash, "chunk_size": m.BlockSize, "content_key": base64.StdEncoding.EncodeToString(m.Key), "blocks": blocks}
}

// FileName makes the name of a file from a frame fit to be shown and stored.
func FileName(name string) string {
	if i := strings.LastIndexAny(name, `/\`); i >= 0 {
		name = name[i+1:]
	}
	name = CleanName(strings.Map(func(r rune) rune {
		if strings.ContainsRune(`<>:"|?*`, r) {
			return '_'
		}
		return r
	}, name))
	for units(name) > maxFileName {
		_, size := lastRune(name)
		name = name[:len(name)-size]
	}
	if strings.Trim(name, ". ") == "" {
		return ""
	}
	return name
}

func lastRune(s string) (rune, int) {
	var last rune
	at := 0
	for i, r := range s {
		last, at = r, i
	}
	return last, len(s) - at
}

// NewManifest begins an attachment; SealBlock adds to it.
func NewManifest(name, mime string) Manifest {
	return Manifest{ID: randomHex()[:32], Name: FileName(name), Mime: mime, BlockSize: BlockSize, Key: newSecret()}
}

func (m Manifest) aad(index int) []byte { return []byte(m.ID + ":" + strconv.Itoa(index)) }

// SealBlock encrypts the next block and returns its ciphertext.
func (m *Manifest) SealBlock(plain []byte) ([]byte, error) {
	if len(plain) == 0 || int64(len(plain)) > m.BlockSize || len(m.Blocks) >= MaxBlocks {
		return nil, ErrFrame
	}
	nonce, text, err := crypto.GroupEncrypt(m.Key, m.aad(len(m.Blocks)), plain)
	if err != nil {
		return nil, ErrFrame
	}
	sealed, _ := unbase64(text)
	m.Blocks = append(m.Blocks, Block{CID: sum(string(sealed)), Nonce: nonce, Size: int64(len(plain))})
	m.Size += int64(len(plain))
	return sealed, nil
}

// OpenBlock decrypts a block.
func (m Manifest) OpenBlock(index int, sealed []byte) ([]byte, error) {
	if index < 0 || index >= len(m.Blocks) || int64(len(sealed)) != m.Blocks[index].Size+blockOverhead {
		return nil, ErrFrame
	}
	plain, err := crypto.GroupDecrypt(m.Key, m.aad(index), m.Blocks[index].Nonce, base64.StdEncoding.EncodeToString(sealed))
	if err != nil {
		return nil, ErrFrame
	}
	return plain, nil
}

// Manifests returns the attachments of a message.
func (s *State) Manifests(id string) []Manifest {
	e := s.Entries[id]
	if e == nil || e.Event.Kind != Media || e.Verdict != Accepted {
		return nil
	}
	f := s.Content(id)
	items, _ := f["attachments"].([]any)
	if len(items) == 0 {
		items = []any{f["attachment"]}
	}
	var out []Manifest
	for _, item := range items {
		fields, ok := item.(Fields)
		if !ok {
			continue
		}
		if m, err := ParseManifest(fields); err == nil && !slices.ContainsFunc(out, func(o Manifest) bool { return o.ID == m.ID }) {
			out = append(out, m)
		}
		if len(out) == MaxFiles {
			break
		}
	}
	return out
}

// Attach makes a message with attachments.
func (s *State) Attach(k Signer, manifests []Manifest, caption string, now int64) (Event, []Change, error) {
	if len(manifests) == 0 || len(manifests) > MaxFiles {
		return Event{}, nil, ErrFrame
	}
	text := strings.TrimSpace(caption)
	if units(text) > MaxText {
		return Event{}, nil, ErrFrame
	}
	if text == "" {
		// Kotlin wants some text, and shows it.
		text = manifests[0].Name
		if len(manifests) > 1 || hasLink(text) {
			text = "📎"
		}
	}
	f := Fields{"text": text, "attachment": manifests[0].Fields()}
	if len(manifests) > 1 {
		list := make([]any, 0, len(manifests))
		for _, m := range manifests {
			list = append(list, m.Fields())
		}
		f["attachments"] = list
	}
	return s.Emit(k, Media, f, "", now)
}

// BlockName returns the name under which a block may be stored, or nothing.
func BlockName(cid string) string {
	if b, err := hex.DecodeString(cid); err != nil || len(b) != 32 || strings.ToLower(cid) != cid {
		return ""
	}
	return cid
}

// BlockIs reports whether a ciphertext is the block of a name.
func BlockIs(cid string, sealed []byte) bool { return sum(string(sealed)) == cid }
