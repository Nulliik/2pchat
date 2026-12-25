package discovery

import (
	"crypto/sha1"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"strings"
)

const RendezvousContext = "2pchat-rendezvous-v1"

// DeriveRendezvousKey returns the shared 20-byte tracker/DHT namespace used by
// both the Python and Go clients. SHA-1 is used as a fixed-width namespace
// function because BitTorrent info_hash values are exactly 20 bytes; the
// secret rendezvous code supplies the anti-enumeration entropy.
func DeriveRendezvousKey(nickname, sharedCode string) ([sha1.Size]byte, error) {
	var zero [sha1.Size]byte
	normalizedNickname := strings.Join(strings.Fields(strings.ToLower(strings.TrimSpace(nickname))), " ")
	normalizedCode := strings.TrimSpace(sharedCode)
	if normalizedNickname == "" || normalizedCode == "" {
		return zero, errors.New("nickname and shared code must not be empty")
	}
	payload := RendezvousContext + ":" + normalizedNickname + ":" + normalizedCode
	return sha1.Sum([]byte(payload)), nil
}

// AddressContext separates the keys of search addresses from all others.
const AddressContext = "2pchat-address-v2"

// DeriveAddressKey is the tracker key of a search address: its name and the
// whole code of 20 hexadecimal digits. DeriveRendezvousKey takes 8 of them,
// 32 bits, so a tracker could try every code of a common name and learn whose
// address it publishes; 80 bits leave that out of reach.
func DeriveAddressKey(nickname, code string) ([sha1.Size]byte, error) {
	var key [sha1.Size]byte
	name := strings.Join(strings.Fields(strings.ToLower(strings.TrimSpace(nickname))), " ")
	if name == "" || len(code) != 20 {
		return key, errors.New("a name and a whole code are needed")
	}
	sum := sha256.Sum256([]byte(AddressContext + ":" + name + ":" + code))
	copy(key[:], sum[:])
	return key, nil
}

func DeriveRendezvousKeyHex(nickname, sharedCode string) (string, error) {
	key, err := DeriveRendezvousKey(nickname, sharedCode)
	if err != nil {
		return "", err
	}
	return hex.EncodeToString(key[:]), nil
}
