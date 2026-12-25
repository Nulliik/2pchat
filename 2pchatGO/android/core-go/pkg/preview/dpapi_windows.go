package preview

import (
	"errors"
	"unsafe"

	"golang.org/x/sys/windows"
	"twopchat/core/pkg/crypto"
)

var errDPAPI = errors.New("invalid protected data")

func dataBlob(data []byte) *windows.DataBlob {
	if len(data) == 0 {
		return nil
	}
	return &windows.DataBlob{Size: uint32(len(data)), Data: &data[0]}
}

func dpapiSeal(data, scope []byte, maxSize uint32) ([]byte, error) {
	var out windows.DataBlob
	if err := windows.CryptProtectData(dataBlob(data), nil, dataBlob(scope), 0, nil,
		windows.CRYPTPROTECT_UI_FORBIDDEN, &out); err != nil {
		return nil, err
	}
	defer windows.LocalFree(windows.Handle(unsafe.Pointer(out.Data)))
	if out.Data == nil || out.Size == 0 || out.Size > maxSize {
		return nil, errDPAPI
	}
	return append([]byte(nil), unsafe.Slice(out.Data, out.Size)...), nil
}

func dpapiOpen(data, scope []byte, maxSize uint32) ([]byte, error) {
	var out windows.DataBlob
	if err := windows.CryptUnprotectData(dataBlob(data), nil, dataBlob(scope), 0, nil,
		windows.CRYPTPROTECT_UI_FORBIDDEN, &out); err != nil {
		return nil, err
	}
	defer windows.LocalFree(windows.Handle(unsafe.Pointer(out.Data)))
	if out.Data == nil || out.Size == 0 {
		return nil, errDPAPI
	}
	plain := unsafe.Slice(out.Data, out.Size)
	defer crypto.Zeroize(plain)
	if out.Size > maxSize {
		return nil, errDPAPI
	}
	return append([]byte(nil), plain...), nil
}

// ProtectHistory seals or opens one history record for the supplied row scope.
func ProtectHistory(seal bool, scope string, data []byte) ([]byte, error) {
	const version = 1
	const maxSealed = maxText + 4096
	if len(scope) == 0 || len(scope) > 256 || len(data) == 0 || len(data) > maxSealed+1 {
		return nil, errDPAPI
	}
	binding := []byte("2pchat/flutter/history/v1\x00" + scope)
	if seal {
		if len(data) > maxText {
			return nil, errDPAPI
		}
		cipher, err := dpapiSeal(data, binding, maxSealed)
		if err != nil {
			return nil, err
		}
		return append([]byte{version}, cipher...), nil
	}
	if len(data) < 2 || data[0] != version {
		return nil, errDPAPI
	}
	return dpapiOpen(data[1:], binding, maxText)
}
