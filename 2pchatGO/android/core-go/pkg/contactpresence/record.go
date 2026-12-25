// Package contactpresence implements short-lived, pairwise address discovery.
package contactpresence

import (
	"bytes"
	"crypto/hkdf"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"errors"
	"time"

	"golang.org/x/crypto/chacha20poly1305"
	"twopchat/core/pkg/crypto"
)

const (
	domain         = "2pchat-contact-presence/v1"
	challengeSize  = 16
	addressOffset  = 8 + 2*challengeSize
	maxAddressSize = 68
	payloadSize    = addressOffset + maxAddressSize
	wireSize       = chacha20poly1305.NonceSizeX + payloadSize + chacha20poly1305.Overhead
	maxAge         = 30 * time.Second
	maxClockLead   = 5 * time.Second
)

var errRecord = errors.New("invalid contact announcement")

type challenge [challengeSize]byte

type record struct {
	address string
	ask     challenge
	answer  challenge
}

type slot struct {
	key [chacha20poly1305.KeySize]byte
	id  [sha256.Size]byte
}

func mailbox(shared []byte, scope string, from, to *crypto.X25519PublicKey) (slot, error) {
	var result slot
	info := scope + "\n" + string(from[:]) + string(to[:])
	material, err := hkdf.Key(sha256.New, shared, []byte(domain), info, len(result.key)+len(result.id))
	if err != nil {
		return result, err
	}
	defer crypto.Zeroize(material)
	copy(result.key[:], material)
	copy(result.id[:], material[len(result.key):])
	return result, nil
}

func (s *slot) path() string { return "/v1/slot/" + base64.RawURLEncoding.EncodeToString(s.id[:]) }

func (s *slot) seal(r record, now time.Time) ([]byte, error) {
	if len(r.address) == 0 || len(r.address) > maxAddressSize || r.ask == (challenge{}) {
		return nil, errRecord
	}
	var plaintext [payloadSize]byte
	binary.BigEndian.PutUint64(plaintext[:8], uint64(now.Unix()))
	copy(plaintext[8:], r.ask[:])
	copy(plaintext[8+challengeSize:], r.answer[:])
	copy(plaintext[addressOffset:], r.address)
	aead, err := chacha20poly1305.NewX(s.key[:])
	if err != nil {
		return nil, err
	}
	out := make([]byte, aead.NonceSize(), wireSize)
	if _, err := rand.Read(out); err != nil {
		return nil, err
	}
	return aead.Seal(out, out, plaintext[:], s.id[:]), nil
}

func (s *slot) open(wire []byte, now time.Time) (record, error) {
	if len(wire) != wireSize {
		return record{}, errRecord
	}
	aead, err := chacha20poly1305.NewX(s.key[:])
	if err != nil {
		return record{}, err
	}
	plaintext, err := aead.Open(nil, wire[:aead.NonceSize()], wire[aead.NonceSize():], s.id[:])
	if err != nil {
		return record{}, errRecord
	}
	issued := int64(binary.BigEndian.Uint64(plaintext[:8]))
	if issued <= now.Add(-maxAge).Unix() || issued > now.Add(maxClockLead).Unix() {
		return record{}, errRecord
	}
	r := record{address: string(bytes.TrimRight(plaintext[addressOffset:], "\x00"))}
	copy(r.ask[:], plaintext[8:8+challengeSize])
	copy(r.answer[:], plaintext[8+challengeSize:addressOffset])
	if r.ask == (challenge{}) || r.address == "" {
		return record{}, errRecord
	}
	return r, nil
}
