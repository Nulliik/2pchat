package preview

import (
	"crypto/rand"
	"errors"
	"io"
	"os"
	"path/filepath"

	"golang.org/x/sys/windows"
	"twopchat/core/pkg/crypto"
)

const (
	profileKeyFile = "profile-key.dpapi"
	dpapiVersion   = 1
	maxDPAPIBlob   = 4096
)

func OpenStoredProfile(route Route, directory string) (*Node, error) {
	return open(route, func() (*crypto.IdentityKeyPair, error) {
		seed, err := LoadStoredSeed(directory)
		if err != nil {
			return nil, err
		}
		defer crypto.Zeroize(seed)
		return crypto.IdentityKeyPairFromSeed(seed)
	})
}

// LoadStoredSeed returns the DPAPI-protected profile seed in directory and
// creates it on first use. The caller zeroizes the result.
func LoadStoredSeed(directory string) ([]byte, error) {
	if !filepath.IsAbs(directory) {
		return nil, ErrProfile
	}
	seed, err := loadOrCreateSeed(filepath.Join(directory, profileKeyFile))
	if err != nil {
		return nil, ErrProfile
	}
	return seed, nil
}

// StoreSeed makes seed the identity of the profile in directory, which has none.
func StoreSeed(directory string, seed []byte) error {
	if !filepath.IsAbs(directory) || len(seed) != crypto.KeySize {
		return ErrProfile
	}
	protected, err := protectSeed(seed)
	if err == nil {
		err = writeNewKey(filepath.Join(directory, profileKeyFile), protected)
	}
	if err != nil {
		return ErrProfile
	}
	return nil
}

func loadOrCreateSeed(path string) ([]byte, error) {
	seed, err := readProtectedSeed(path)
	if !errors.Is(err, os.ErrNotExist) {
		return seed, err
	}
	seed = make([]byte, crypto.KeySize)
	if _, err := rand.Read(seed); err != nil {
		return nil, err
	}
	protected, err := protectSeed(seed)
	if err == nil {
		err = writeNewKey(path, protected)
	}
	if err == nil {
		return seed, nil
	}
	crypto.Zeroize(seed)
	// A concurrent opener may have won the first write. Use the same identity.
	if errors.Is(err, windows.ERROR_ALREADY_EXISTS) || errors.Is(err, windows.ERROR_FILE_EXISTS) {
		return readProtectedSeed(path)
	}
	return nil, err
}

func readProtectedSeed(path string) ([]byte, error) {
	file, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	data, err := io.ReadAll(io.LimitReader(file, maxDPAPIBlob+2))
	if err != nil {
		return nil, err
	}
	if len(data) < 2 || len(data) > maxDPAPIBlob+1 || data[0] != dpapiVersion {
		return nil, ErrProfile
	}
	plain, err := dpapiOpen(data[1:], nil, crypto.KeySize)
	if err != nil {
		return nil, err
	}
	if len(plain) != crypto.KeySize {
		crypto.Zeroize(plain)
		return nil, ErrProfile
	}
	return plain, nil
}

func protectSeed(seed []byte) ([]byte, error) {
	cipher, err := dpapiSeal(seed, nil, maxDPAPIBlob)
	if err != nil {
		return nil, err
	}
	return append([]byte{dpapiVersion}, cipher...), nil
}

func writeNewKey(path string, data []byte) error {
	file, err := os.CreateTemp(filepath.Dir(path), ".profile-key-*")
	if err != nil {
		return err
	}
	defer os.Remove(file.Name())
	_, err = file.Write(data)
	if err == nil {
		err = file.Sync()
	}
	closeErr := file.Close()
	if err := errors.Join(err, closeErr); err != nil {
		return err
	}
	source, err := windows.UTF16PtrFromString(file.Name())
	if err != nil {
		return err
	}
	target, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return err
	}
	// Publish a complete encrypted file. A competing process must never overwrite it.
	return windows.MoveFileEx(source, target, windows.MOVEFILE_WRITE_THROUGH)
}
