// Package group holds the group protocol of the Kotlin client: its frames, the
// texts that are signed and the encryption of events. It has no network and no
// storage.
//
// Parsing is stricter than in Kotlin, but only where no Kotlin client writes such
// a frame: whole numbers must be whole, identifiers are ASCII, keys and hashes
// have their one form. The suite is v1 alone.
package group

import (
	"bytes"
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"math"
	"strconv"
	"strings"
	"unicode/utf16"
	"unicode/utf8"

	"twopchat/core/pkg/crypto"
)

var (
	ErrFrame = errors.New("group frame")
	// ErrSuite is returned for a frame that is sound but of another suite.
	ErrSuite = errors.New("group suite")
	// ErrKind is returned for an event of an unknown kind.
	ErrKind = errors.New("group event kind")
	// ErrUnsupported is returned for frames this client does not take part in.
	ErrUnsupported = errors.New("unsupported group frame")
	ErrSignature   = errors.New("group signature")
)

const (
	version = 1
	Suite   = crypto.GroupCryptoSuiteV1

	MaxWire      = 1536 << 10 // of a received frame
	MaxSend      = 768 << 10  // of a frame to send
	maxDepth     = 8
	maxToken     = 128
	MaxPlaintext = 256 << 10
	maxName      = 160  // UTF-16 units
	maxAbout     = 2000 // UTF-16 units
	maxInteger   = 1 << 53
)

// Fields are a decoded frame. Numbers are float64, as the session leaves them, or
// json.Number.
type Fields = map[string]any

// Decode reads one JSON object. It refuses what decoders may understand
// differently: repeated names, invalid text and anything after the object.
func Decode(raw []byte) (Fields, error) {
	if len(raw) > MaxWire || !utf8.Valid(raw) {
		return nil, ErrFrame
	}
	d := json.NewDecoder(bytes.NewReader(raw))
	d.UseNumber()
	value, err := decodeValue(d, 0)
	if err != nil {
		return nil, ErrFrame
	}
	if _, err := d.Token(); err != io.EOF {
		return nil, ErrFrame
	}
	fields, ok := value.(Fields)
	if !ok {
		return nil, ErrFrame
	}
	return fields, nil
}

func decodeValue(d *json.Decoder, depth int) (any, error) {
	if depth > maxDepth {
		return nil, ErrFrame
	}
	token, err := d.Token()
	if err != nil {
		return nil, err
	}
	switch token {
	case json.Delim('{'):
		fields := Fields{}
		for d.More() {
			name, err := d.Token()
			if err != nil {
				return nil, err
			}
			key, ok := name.(string)
			if _, repeated := fields[key]; !ok || repeated {
				return nil, ErrFrame
			}
			if fields[key], err = decodeValue(d, depth+1); err != nil {
				return nil, err
			}
		}
		_, err = d.Token()
		return fields, err
	case json.Delim('['):
		list := []any{}
		for d.More() {
			value, err := decodeValue(d, depth+1)
			if err != nil {
				return nil, err
			}
			list = append(list, value)
		}
		_, err = d.Token()
		return list, err
	case json.Delim('}'), json.Delim(']'):
		return nil, ErrFrame
	}
	if n, ok := token.(json.Number); ok {
		// Larger ones are an error to other decoders.
		if _, err := n.Float64(); err != nil {
			return nil, err
		}
	}
	return token, nil
}

// reader takes values out of a frame. After the first that is wrong it fails, and
// what it returns means nothing.
type reader struct {
	f      Fields
	failed bool
}

func (r *reader) fail() { r.failed = true }

func (r *reader) err() error {
	if r.failed {
		return ErrFrame
	}
	return nil
}

func (r *reader) check(ok bool) {
	if !ok {
		r.fail()
	}
}

func (r *reader) frame(kind string) {
	r.check(r.str("type") == kind && r.integer("version") == version)
}

func (r *reader) str(key string) string {
	text, ok := r.f[key].(string)
	r.check(ok && utf8.ValidString(text) && !strings.Contains(text, "\x00"))
	return text
}

// optional returns an empty text for an absent value.
func (r *reader) optional(key string) string {
	if r.f[key] == nil {
		return ""
	}
	return r.str(key)
}

// flag returns false for an absent value.
func (r *reader) flag(key string) bool {
	if r.f[key] == nil {
		return false
	}
	on, ok := r.f[key].(bool)
	r.check(ok)
	return on
}

// integer returns a whole number from 0 to 2^53.
func (r *reader) integer(key string) int64 {
	n, ok := whole(r.f[key])
	r.check(ok)
	return n
}

func (r *reader) optionalInteger(key string) int64 {
	if r.f[key] == nil {
		return 0
	}
	return r.integer(key)
}

func whole(value any) (int64, bool) {
	switch n := value.(type) {
	case float64:
		if n < 0 || n > maxInteger || n != math.Trunc(n) {
			return 0, false
		}
		return int64(n), true
	case json.Number:
		v, err := strconv.ParseInt(string(n), 10, 64)
		return v, err == nil && v >= 0 && v <= maxInteger && strconv.FormatInt(v, 10) == string(n)
	case int64: // made here
		return n, n >= 0 && n <= maxInteger
	case int:
		return int64(n), n >= 0 && int64(n) <= maxInteger
	}
	return 0, false
}

// positive returns a whole number above 0.
func (r *reader) positive(key string) int64 {
	n := r.integer(key)
	r.check(n > 0)
	return n
}

func (r *reader) token(key string) string {
	text := r.str(key)
	r.check(validToken(text))
	return text
}

func validToken(text string) bool {
	if text == "" || len(text) > maxToken {
		return false
	}
	for _, c := range []byte(text) {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || strings.IndexByte("-_.:=", c) >= 0) {
			return false
		}
	}
	return true
}

func (r *reader) hash(key string) string {
	text := r.str(key)
	r.check(validHash(text))
	return text
}

// optionalHash returns an empty text for an absent or empty value.
func (r *reader) optionalHash(key string) string {
	text := r.optional(key)
	r.check(text == "" || validHash(text))
	return text
}

// validHash accepts a SHA-256 in lower case hex: event IDs, device IDs and CIDs.
func validHash(text string) bool {
	if len(text) != 2*sha256.Size {
		return false
	}
	for _, c := range []byte(text) {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

// text returns a text of one to limit UTF-16 units that is not blank.
func (r *reader) text(key string, limit int) string {
	text := r.str(key)
	r.check(strings.TrimSpace(text) != "" && units(text) <= limit)
	return text
}

func units(text string) int {
	n := 0
	for _, c := range text {
		n += max(utf16.RuneLen(c), 1)
	}
	return n
}

// data returns the Base64 text of exactly size bytes.
func (r *reader) data(key string, size int) string {
	text := r.str(key)
	b, ok := unbase64(text)
	r.check(ok && len(b) == size)
	return text
}

// bounded returns the Base64 text of low to high bytes.
func (r *reader) bounded(key string, low, high int) string {
	text := r.str(key)
	if len(text) > base64.StdEncoding.EncodedLen(high) {
		r.fail()
		return ""
	}
	b, ok := unbase64(text)
	r.check(ok && len(b) >= low && len(b) <= high)
	return text
}

// unbase64 accepts the one padded form.
func unbase64(text string) ([]byte, bool) {
	b, err := base64.StdEncoding.Strict().DecodeString(text)
	return b, err == nil && base64.StdEncoding.EncodeToString(b) == text
}

// key32 returns a fingerprint or a signing key.
func (r *reader) key32(key string) string { return r.data(key, 32) }

// identity returns a fingerprint and its device ID, which must belong together.
func (r *reader) identity(fingerprint, device string) (string, string) {
	f, d := r.key32(fingerprint), r.hash(device)
	r.check(d == DeviceID(f))
	return f, d
}

func (r *reader) suite(key string) error {
	if s := r.str(key); !r.failed && s != Suite {
		return ErrSuite
	}
	return r.err()
}

// list returns the objects of an array of low to high.
func (r *reader) list(key string, low, high int) []*reader {
	items, ok := r.f[key].([]any)
	if !ok || len(items) < low || len(items) > high {
		r.fail()
		return nil
	}
	out := make([]*reader, 0, len(items))
	for _, item := range items {
		fields, ok := item.(Fields)
		if !ok {
			r.fail()
			return nil
		}
		out = append(out, &reader{f: fields})
	}
	return out
}

// strs returns the texts of an array of low to high.
func (r *reader) strs(key string, low, high int) []string {
	items, ok := r.f[key].([]any)
	if !ok || len(items) < low || len(items) > high {
		r.fail()
		return nil
	}
	out := make([]string, 0, len(items))
	for _, item := range items {
		text, ok := item.(string)
		if !ok {
			r.fail()
			return nil
		}
		out = append(out, text)
	}
	return out
}

// cursors returns an object of device IDs to sequences.
func (r *reader) cursors(key string, high int) map[string]int64 {
	items, ok := r.f[key].(Fields)
	if !ok || len(items) > high {
		r.fail()
		return nil
	}
	out := make(map[string]int64, len(items))
	for device, value := range items {
		n, ok := whole(value)
		if !ok || !validHash(device) {
			r.fail()
			return nil
		}
		out[device] = n
	}
	return out
}

func sum(text string) string {
	h := sha256.Sum256([]byte(text))
	return hex.EncodeToString(h[:])
}

// DeviceID names the one device of a fingerprint.
func DeviceID(fingerprint string) string { return sum("2pchat-group-device-v1\x00" + fingerprint) }

// lines joins values as most signed texts do.
func lines(values ...any) string {
	var b strings.Builder
	for i, value := range values {
		if i > 0 {
			b.WriteByte('\n')
		}
		switch v := value.(type) {
		case string:
			b.WriteString(v)
		case int64:
			b.WriteString(strconv.FormatInt(v, 10))
		case int:
			b.WriteString(strconv.Itoa(v))
		case bool:
			b.WriteString(strconv.FormatBool(v))
		default:
			panic("lines")
		}
	}
	return b.String()
}

// netstring counts UTF-16 units, as Kotlin does.
func netstring(text string) string { return strconv.Itoa(units(text)) + ":" + text + "\n" }

// quote is JSONObject.quote of Android, which escapes the slash, and no other.
func quote(text string) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, c := range text {
		switch c {
		case '"', '\\', '/':
			b.WriteByte('\\')
			b.WriteRune(c)
		case '\t':
			b.WriteString(`\t`)
		case '\b':
			b.WriteString(`\b`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\f':
			b.WriteString(`\f`)
		default:
			if c <= 0x1f {
				b.WriteString(`\u00`)
				b.WriteString(hex.EncodeToString([]byte{byte(c)}))
				continue
			}
			b.WriteRune(c)
		}
	}
	b.WriteByte('"')
	return b.String()
}

// orNil writes an absent value as Kotlin does.
func orNil(text string) any {
	if text == "" {
		return nil
	}
	return text
}

// Signer makes the signatures of this device.
type Signer struct{ Key ed25519.PrivateKey }

func (s Signer) sign(text string) (string, error) { return crypto.SignGroupPayload(s.Key, text) }

// Public returns the signing key as frames carry it.
func (s Signer) Public() string {
	return base64.StdEncoding.EncodeToString(s.Key.Public().(ed25519.PublicKey))
}

// verify checks a signature with a key the caller trusts, never with the one that
// came in the frame: that one must only be equal to it.
func verify(trusted ed25519.PublicKey, named, text, signature string) error {
	if len(trusted) != ed25519.PublicKeySize || named != base64.StdEncoding.EncodeToString(trusted) ||
		!crypto.VerifyGroupPayload(trusted, text, signature) {
		return ErrSignature
	}
	return nil
}
