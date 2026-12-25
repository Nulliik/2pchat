package engine

import (
	"bytes"
	"encoding/base64"
	"image/jpeg"
	"os"
	"path/filepath"

	"twopchat/core/pkg/crypto"
)

// A preview is a small JPEG of a picture or of the first frame of a video. The
// offer of a file carries it beside the metadata, so the receiver sees what
// comes before accepting it. It is not part of the metadata: that is limited
// to maxFileMeta and earlier versions refuse a larger one.
//
// Invariants:
//   - a preview is a baseline JPEG of at most maxPreview bytes and
//     maxPreviewSide pixels a side; anything else is dropped, never stored;
//   - it is stored next to its file, sealed with the file's key under a random
//     nonce, and removed with it;
//   - only a saved contact's offer stores one, as for the file itself.
const (
	maxPreview     = 12 << 10
	maxPreviewSide = 320

	// FormatPreview makes a preview for SetFilePreview.
	FormatPreview = "preview"

	previewField  = "preview"
	previewSuffix = ".preview"
)

// validPreview reports whether data is a preview this engine accepts.
func validPreview(data []byte) bool {
	if len(data) < 3 || len(data) > maxPreview || !bytes.HasPrefix(data, []byte{0xff, 0xd8, 0xff}) {
		return false
	}
	cfg, err := jpeg.DecodeConfig(bytes.NewReader(data))
	return err == nil && cfg.Width >= 1 && cfg.Height >= 1 &&
		cfg.Width <= maxPreviewSide && cfg.Height <= maxPreviewSide
}

// encodePreview makes a preview of a picture no larger than maxPreviewSide.
func encodePreview(width, height int, encode func(quality int) ([]byte, error)) ([]byte, error) {
	if width > maxPreviewSide || height > maxPreviewSide {
		return nil, ErrFile
	}
	for quality := 70; quality >= 10; quality -= 20 {
		out, err := encode(quality)
		if err != nil {
			return nil, ErrFile
		}
		if validPreview(out) {
			return out, nil
		}
	}
	return nil, ErrFile
}

// SetFilePreview stores the preview that the offers of a prepared file, raw
// its metadata, carry.
func (e *Engine) SetFilePreview(raw string, data []byte) error {
	ref, err := outgoingRef(raw)
	if err != nil || ref.OneTime || !validPreview(data) {
		return ErrFile
	}
	if _, err := os.Stat(e.filePath(ref, ".enc")); err != nil {
		return ErrFile
	}
	return e.storePreview(ref, data)
}

// outgoingRef is the store of a prepared file, whoever it goes to.
func outgoingRef(raw string) (fileRef, error) {
	meta, err := parseFile(raw)
	if err != nil {
		return fileRef{}, ErrFile
	}
	return newRef(meta, "", true), nil
}

// FilePreview returns the preview of a file; ErrFile if it has none.
func (e *Engine) FilePreview(f StoredFile) ([]byte, error) {
	ref, err := refOf(f)
	if err != nil || ref.OneTime {
		return nil, ErrFile
	}
	return e.loadPreview(ref)
}

func (e *Engine) storePreview(ref fileRef, data []byte) error {
	sealed, err := crypto.SecretBoxEncrypt(ref.FileKey, data)
	if err != nil {
		return ErrFile
	}
	path := e.filePath(ref, previewSuffix)
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return ErrFile
	}
	// Whole or not at all: readers may look at it at any time.
	temp, err := os.CreateTemp(filepath.Dir(path), "preview-*")
	if err != nil {
		return ErrFile
	}
	_, err = temp.Write(sealed)
	if closeErr := temp.Close(); err == nil {
		err = closeErr
	}
	if err == nil {
		err = os.Rename(temp.Name(), path)
	}
	if err != nil {
		_ = os.Remove(temp.Name())
		return ErrFile
	}
	return nil
}

func (e *Engine) loadPreview(ref fileRef) ([]byte, error) {
	sealed, err := os.ReadFile(e.filePath(ref, previewSuffix))
	if err != nil || len(sealed) > maxPreview+crypto.SecretBoxNonceSize+crypto.SecretBoxOverhead {
		return nil, ErrFile
	}
	data, err := crypto.SecretBoxDecrypt(ref.FileKey, sealed)
	if err != nil || !validPreview(data) {
		return nil, ErrFile
	}
	return data, nil
}

// encodedPreview is the offer's preview field of an outgoing file, empty if it
// has none.
func (e *Engine) encodedPreview(ref fileRef) string {
	if ref.OneTime {
		return ""
	}
	data, err := e.loadPreview(ref)
	if err != nil {
		return ""
	}
	return base64.StdEncoding.EncodeToString(data)
}

// receivePreview stores the preview of an offer from a contact, if it is one.
// A wrong one is dropped: the file comes all the same.
func (e *Engine) receivePreview(ref fileRef, msg map[string]any) {
	if ref.OneTime {
		return
	}
	text, _ := msg[previewField].(string)
	if text == "" || len(text) > base64.StdEncoding.EncodedLen(maxPreview) {
		return
	}
	data, err := base64.StdEncoding.DecodeString(text)
	if err != nil || !validPreview(data) {
		return
	}
	_ = e.storePreview(ref, data)
}
