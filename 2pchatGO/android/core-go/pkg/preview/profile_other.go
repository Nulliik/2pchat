//go:build !windows

package preview

func OpenStoredProfile(_ Route, _ string) (*Node, error) {
	return nil, ErrProfile
}

func LoadStoredSeed(_ string) ([]byte, error) {
	return nil, ErrProfile
}

func StoreSeed(_ string, _ []byte) error { return ErrProfile }

func ProtectHistory(_ bool, _ string, _ []byte) ([]byte, error) {
	return nil, ErrProfile
}
