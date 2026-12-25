package update

import (
	"crypto/ed25519"
	"encoding/base64"
)

// publicKey is made by "go run ./cmd/2pchat-release key". While it is empty the
// application does not look for updates.
const publicKey = "HxoGpxgakzKD66Bd/WTq3Pm9wLg6lJeIOyj+poU4frk="

// Key returns the key that signs versions, or nil.
func Key() ed25519.PublicKey {
	key, err := base64.StdEncoding.DecodeString(publicKey)
	if err != nil || len(key) != ed25519.PublicKeySize {
		return nil
	}
	return key
}
