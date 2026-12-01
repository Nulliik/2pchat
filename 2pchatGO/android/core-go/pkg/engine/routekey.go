package engine

import (
	"crypto/ed25519"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"

	"twopchat/core/pkg/crypto"
)

// RouteKeyMaterial is a long-lived overlay key in the form its process reads.
type RouteKeyMaterial struct {
	// Seed is the secret to store; the platform seals it with DPAPI or Keystore.
	Seed []byte `json:"seed"`
	// Key is the Yggdrasil private key in hex, or the 64-byte expanded Tor v3
	// secret key in Base64 as ADD_ONION expects.
	Key string `json:"key"`
	// Host is the onion name for Tor, empty for Yggdrasil.
	Host string `json:"host,omitempty"`
}

// RouteKey builds the overlay key of route from a stored seed, or from a new
// random one when seed is empty. The seed is independent of the identity key:
// an identity leak does not reveal overlay addresses, and a new address does
// not change the identity.
func RouteKey(route Route, seed []byte) (RouteKeyMaterial, error) {
	if route != Mesh && route != Onion || len(seed) != 0 && len(seed) != crypto.KeySize {
		return RouteKeyMaterial{}, ErrRoute
	}
	if len(seed) == 0 {
		seed = make([]byte, crypto.KeySize)
		if _, err := rand.Read(seed); err != nil {
			return RouteKeyMaterial{}, ErrRoute
		}
	}
	out := RouteKeyMaterial{Seed: seed}
	if route == Mesh {
		key := ed25519.NewKeyFromSeed(seed)
		out.Key = hex.EncodeToString(key)
		crypto.Zeroize(key)
		return out, nil
	}
	host, file, err := crypto.DeriveTorOnionKey(seed, 0)
	if err != nil {
		return RouteKeyMaterial{}, ErrRoute
	}
	// The file form is a fixed header followed by the expanded key.
	out.Host = host
	out.Key = base64.StdEncoding.EncodeToString(file[len(crypto.TorV3SecretKeyHeader):])
	crypto.Zeroize(file)
	return out, nil
}
