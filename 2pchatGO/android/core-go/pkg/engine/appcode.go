package engine

import "golang.org/x/crypto/argon2"

// HashCode derives the verifier of the application code. The code is short, so
// each guess is made slow; it opens the screen and is not a key of any data.
func HashCode(code string, salt []byte) ([]byte, error) {
	if len(code) < 4 || len(code) > 256 || len(salt) != 16 {
		return nil, ErrFile
	}
	return argon2.IDKey([]byte(code), salt, 3, 64<<10, 1, 32), nil
}
