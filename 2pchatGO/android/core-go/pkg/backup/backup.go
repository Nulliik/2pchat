// Package backup keeps a whole profile in one file that a password opens.
//
// The file is a header and pieces. The header holds the parameters of the key
// derivation; it is bound to every piece. A piece is XChaCha20-Poly1305 of up to
// 64 KiB under a nonce made of a random prefix, the number of the piece and a mark
// on the last one, so that pieces cannot be moved, left out or cut off.
//
// The content is a list of entries. The first one is the seed of the identity.
package backup

import (
	"bufio"
	"bytes"
	"crypto/cipher"
	"crypto/rand"
	"encoding/binary"
	"errors"
	"io"
	"os"
	"path"
	"path/filepath"
	"strings"
	"unicode/utf8"

	"golang.org/x/crypto/argon2"
	"golang.org/x/crypto/chacha20poly1305"

	"twopchat/core/pkg/crypto"
)

var (
	// ErrPassword: the first piece does not open. The file may also be damaged.
	ErrPassword = errors.New("backupPassword")
	// ErrBackup: not a backup, a damaged one, or one of a later version.
	ErrBackup = errors.New("backup")
)

const (
	// MinPassword is counted in characters.
	MinPassword = 8

	magic      = "2PBK"
	version    = 3 // 2 was the format of the former Android client
	saltSize   = 32
	prefixSize = chacha20poly1305.NonceSizeX - 9
	headerSize = len(magic) + 1 + 4 + 4 + 1 + saltSize + prefixSize
	pieceSize  = 64 << 10

	seedEntry = "identity"
	maxName   = 512

	argonTime    = 3
	argonMemory  = 64 << 10 // KiB
	argonThreads = 4
	// A file may ask for more in later versions, but not for all there is.
	maxTime   = 16
	maxMemory = 256 << 10
)

// What the content consists of. Data belongs to the entry begun last.
const (
	tagEntry = 'E'
	tagData  = 'D'
	tagEnd   = 'Z'
)

func deriveKey(password string, header []byte) (cipher.AEAD, error) {
	at := len(magic) + 1
	time, memory := binary.BigEndian.Uint32(header[at:]), binary.BigEndian.Uint32(header[at+4:])
	threads := header[at+8]
	if time < 1 || time > maxTime || memory < 8<<10 || memory > maxMemory || threads < 1 || threads > 16 {
		return nil, ErrBackup
	}
	secret := []byte(password)
	defer crypto.Zeroize(secret)
	key := argon2.IDKey(secret, header[at+9:at+9+saltSize], time, memory, threads, chacha20poly1305.KeySize)
	defer crypto.Zeroize(key)
	return chacha20poly1305.NewX(key)
}

func nonce(header []byte, number uint64, last bool) []byte {
	out := append(make([]byte, 0, chacha20poly1305.NonceSizeX), header[headerSize-prefixSize:]...)
	out = binary.BigEndian.AppendUint64(out, number)
	if last {
		return append(out, 1)
	}
	return append(out, 0)
}

// Writer makes a backup. It is not safe for concurrent use.
type Writer struct {
	file   *os.File
	path   string
	aead   cipher.AEAD
	header []byte
	number uint64
	plain  []byte // not sealed yet
	err    error
}

// Create begins a backup at path, which must not exist, with the seed of the
// identity.
func Create(path, password string, seed []byte) (*Writer, error) {
	if utf8.RuneCountInString(password) < MinPassword {
		return nil, ErrPassword
	}
	if len(seed) != crypto.KeySize {
		return nil, ErrBackup
	}
	header := append(make([]byte, 0, headerSize), magic...)
	header = append(header, version)
	header = binary.BigEndian.AppendUint32(header, argonTime)
	header = binary.BigEndian.AppendUint32(header, argonMemory)
	header = append(header, argonThreads)
	random := make([]byte, saltSize+prefixSize)
	if _, err := rand.Read(random); err != nil {
		return nil, err
	}
	header = append(header, random...)
	aead, err := deriveKey(password, header)
	if err != nil {
		return nil, err
	}
	file, err := os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o600)
	if err != nil {
		return nil, err
	}
	w := &Writer{file: file, path: path, aead: aead, header: header, plain: make([]byte, 0, 2*pieceSize)}
	_, w.err = file.Write(header)
	w.Begin(seedEntry)
	w.Write(seed)
	if w.err != nil {
		w.Abort()
		return nil, w.err
	}
	return w, nil
}

// Begin starts an entry.
func (w *Writer) Begin(name string) error {
	if w.err == nil && (name == "" || len(name) > maxName) {
		return ErrBackup
	}
	return w.record(tagEntry, []byte(name))
}

// Write adds data to the entry.
func (w *Writer) Write(data []byte) (int, error) {
	for rest := data; len(rest) > 0; {
		n := min(len(rest), pieceSize)
		if err := w.record(tagData, rest[:n]); err != nil {
			return 0, err
		}
		rest = rest[n:]
	}
	return len(data), nil
}

// AddFile adds a file as an entry. One that is gone is left out.
func (w *Writer) AddFile(name, source string) error {
	file, err := os.Open(source)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	defer file.Close()
	if err := w.Begin(name); err != nil {
		return err
	}
	_, err = io.CopyBuffer(struct{ io.Writer }{w}, struct{ io.Reader }{file}, make([]byte, pieceSize))
	return err
}

// AddTree adds what accept names among the files under root.
func (w *Writer) AddTree(prefix, root string, accept func(name string) bool) error {
	return filepath.WalkDir(root, func(at string, item os.DirEntry, err error) error {
		if errors.Is(err, os.ErrNotExist) {
			return nil
		}
		if err != nil || !item.Type().IsRegular() {
			return err
		}
		name, err := filepath.Rel(root, at)
		if err != nil {
			return err
		}
		if name = filepath.ToSlash(name); !accept(name) {
			return nil
		}
		return w.AddFile(prefix+name, at)
	})
}

func (w *Writer) record(tag byte, data []byte) error {
	if w.err != nil {
		return w.err
	}
	w.plain = append(w.plain, tag)
	w.plain = binary.BigEndian.AppendUint32(w.plain, uint32(len(data)))
	w.plain = append(w.plain, data...)
	for len(w.plain) > pieceSize && w.err == nil {
		w.seal(w.plain[:pieceSize], false)
		n := copy(w.plain, w.plain[pieceSize:])
		crypto.Zeroize(w.plain[n:])
		w.plain = w.plain[:n]
	}
	return w.err
}

func (w *Writer) seal(plain []byte, last bool) {
	_, w.err = w.file.Write(w.aead.Seal(nil, nonce(w.header, w.number, last), plain, w.header))
	w.number++
}

// Close completes the backup. Without it the file does not open.
func (w *Writer) Close() error {
	if w.record(tagEnd, nil) == nil {
		w.seal(w.plain, true)
	}
	if w.err == nil {
		w.err = w.file.Sync()
	}
	if w.err != nil {
		w.Abort()
		return w.err
	}
	crypto.Zeroize(w.plain)
	err := w.file.Close()
	w.err = os.ErrClosed
	return err
}

// Abort removes an unfinished backup.
func (w *Writer) Abort() {
	crypto.Zeroize(w.plain)
	_ = w.file.Close()
	_ = os.Remove(w.path)
	if w.err == nil {
		w.err = os.ErrClosed
	}
}

// Reader reads a backup from the beginning to the end.
type Reader struct {
	Seed []byte

	file   *os.File
	in     *bufio.Reader
	aead   cipher.AEAD
	header []byte
	number uint64
	last   bool
	plain  []byte // opened and not read yet
	buffer []byte
	left   int  // of the data record that is being read
	entry  bool // the head of an entry was read ahead
	name   string
	ended  bool
}

// Open opens the backup at path and reads the seed.
func Open(path, password string) (*Reader, error) {
	file, err := os.Open(path)
	if err != nil {
		return nil, ErrBackup
	}
	r := &Reader{file: file, in: bufio.NewReaderSize(file, 2*pieceSize), header: make([]byte, headerSize)}
	if err := r.begin(password); err != nil {
		r.Close()
		return nil, err
	}
	return r, nil
}

func (r *Reader) begin(password string) error {
	if _, err := io.ReadFull(r.in, r.header); err != nil || !bytes.HasPrefix(r.header, append([]byte(magic), version)) {
		return ErrBackup
	}
	var err error
	if r.aead, err = deriveKey(password, r.header); err != nil {
		return err
	}
	if r.piece() != nil {
		return ErrPassword
	}
	if name, err := r.Next(); err != nil || name != seedEntry {
		return ErrBackup
	}
	seed, err := io.ReadAll(io.LimitReader(r, crypto.KeySize+1))
	if err != nil || len(seed) != crypto.KeySize {
		return ErrBackup
	}
	r.Seed = seed
	return nil
}

// piece opens the next piece. It is called when the one before is used up.
func (r *Reader) piece() error {
	if r.last {
		return ErrBackup
	}
	sealed := make([]byte, pieceSize+r.aead.Overhead())
	n, err := io.ReadFull(r.in, sealed)
	if err != nil && !errors.Is(err, io.ErrUnexpectedEOF) {
		return ErrBackup
	}
	if _, err := r.in.Peek(1); err != nil {
		if !errors.Is(err, io.EOF) {
			return ErrBackup
		}
		r.last = true
	}
	r.buffer, err = r.aead.Open(r.buffer[:0], nonce(r.header, r.number, r.last), sealed[:n], r.header)
	if err != nil {
		return ErrBackup
	}
	r.plain = r.buffer
	r.number++
	return nil
}

// take fills out from the content.
func (r *Reader) take(out []byte) error {
	for len(out) > 0 {
		if len(r.plain) == 0 {
			if err := r.piece(); err != nil {
				return err
			}
		}
		n := copy(out, r.plain)
		out, r.plain = out[n:], r.plain[n:]
	}
	return nil
}

// advance reads the head of the next record: data of this entry, another entry,
// or the end.
func (r *Reader) advance() error {
	var head [5]byte
	if err := r.take(head[:]); err != nil {
		return err
	}
	size := binary.BigEndian.Uint32(head[1:])
	switch {
	case head[0] == tagData && size > 0 && size <= pieceSize:
		r.left = int(size)
	case head[0] == tagEntry && size > 0 && size <= maxName:
		name := make([]byte, size)
		if err := r.take(name); err != nil {
			return err
		}
		r.name, r.entry = string(name), true
	case head[0] == tagEnd && size == 0 && r.last && len(r.plain) == 0:
		r.ended = true
	default:
		return ErrBackup
	}
	return nil
}

// Next goes to the next entry, or returns io.EOF after the last one. Only then is
// it certain that the backup is whole.
func (r *Reader) Next() (string, error) {
	for !r.entry {
		if r.ended {
			return "", io.EOF
		}
		if r.left > 0 {
			if _, err := io.Copy(io.Discard, r); err != nil {
				return "", err
			}
			continue
		}
		if err := r.advance(); err != nil {
			return "", err
		}
	}
	r.entry = false
	return r.name, nil
}

// Read reads the data of the entry.
func (r *Reader) Read(out []byte) (int, error) {
	if len(out) == 0 {
		return 0, nil
	}
	for r.left == 0 {
		if r.entry || r.ended {
			return 0, io.EOF
		}
		if err := r.advance(); err != nil {
			return 0, err
		}
	}
	n := min(len(out), r.left)
	if err := r.take(out[:n]); err != nil {
		return 0, err
	}
	r.left -= n
	return n, nil
}

// Extract writes the entry to the file name under root.
func (r *Reader) Extract(root, name string) error {
	if !filepath.IsLocal(filepath.FromSlash(name)) || path.Clean(name) != name || strings.ContainsAny(name, "\\:") {
		return ErrBackup
	}
	target := filepath.Join(root, filepath.FromSlash(name))
	if err := os.MkdirAll(filepath.Dir(target), 0o700); err != nil {
		return err
	}
	file, err := os.OpenFile(target, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o600)
	if err != nil {
		return err
	}
	_, err = io.CopyBuffer(struct{ io.Writer }{file}, struct{ io.Reader }{r}, make([]byte, pieceSize))
	return errors.Join(err, file.Close())
}

// Close forgets the seed and what was opened.
func (r *Reader) Close() {
	crypto.Zeroize(r.Seed)
	crypto.Zeroize(r.buffer[:cap(r.buffer)])
	_ = r.file.Close()
}
