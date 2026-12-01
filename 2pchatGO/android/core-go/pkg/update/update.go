// Package update finds, verifies and fetches new versions of the application.
//
// A version counts only with a manifest that the key of the project has signed:
// where it is published is not trusted. The manifest names the files with their
// sizes and hashes. Nothing older than what runs is accepted.
package update

import (
	"context"
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
)

const (
	ManifestName  = "update.json"
	SignatureName = "update.json.sig"

	context1     = "2pchat-update-v1\x00"
	tagPrefix    = "flutter-v"
	maxList      = 4 << 20
	maxManifest  = 64 << 10
	maxNotes     = 8000
	maxFile      = 300 << 20
	maxFiles     = 16
	maxTried     = 3
	replyTimeout = 45 * time.Second
	idleTimeout  = time.Minute
)

var (
	ErrUpdate    = errors.New("update")
	ErrSignature = errors.New("updateSignature")

	versionText  = regexp.MustCompile(`^(0|[1-9][0-9]{0,4})\.(0|[1-9][0-9]{0,4})\.(0|[1-9][0-9]{0,4})$`)
	fileName     = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$`)
	platformName = regexp.MustCompile(`^[a-z0-9][a-z0-9_-]{0,31}$`)
)

// File is what one platform installs.
type File struct {
	Platform string `json:"platform"`
	Name     string `json:"name"`
	Size     int64  `json:"size"`
	SHA256   string `json:"sha256"`
}

// Manifest describes a version. It is signed as it is written.
type Manifest struct {
	Version string `json:"version"`
	Notes   string `json:"notes,omitempty"`
	Files   []File `json:"files"`
}

// Release is a verified version and its file for this platform.
type Release struct {
	Version string `json:"version"`
	Notes   string `json:"notes,omitempty"`
	Page    string `json:"page"`
	File    File   `json:"file"`
}

func parseVersion(text string) ([3]int, bool) {
	m := versionText.FindStringSubmatch(text)
	if m == nil {
		return [3]int{}, false
	}
	var out [3]int
	for i := range out {
		out[i], _ = strconv.Atoi(m[i+1])
	}
	return out, true
}

// Newer reports whether a is a later version than b.
func Newer(a, b string) bool {
	x, ok := parseVersion(a)
	y, known := parseVersion(b)
	return ok && known && slices.Compare(x[:], y[:]) > 0
}

// Sign signs a manifest as it is written.
func Sign(key ed25519.PrivateKey, manifest []byte) []byte {
	return []byte(base64.StdEncoding.EncodeToString(ed25519.Sign(key, append([]byte(context1), manifest...))))
}

// ParseManifest checks the signature, then the content.
func ParseManifest(key ed25519.PublicKey, data, signature []byte) (*Manifest, error) {
	raw, err := base64.StdEncoding.Strict().DecodeString(strings.TrimSpace(string(signature)))
	if len(key) != ed25519.PublicKeySize || err != nil || !ed25519.Verify(key, append([]byte(context1), data...), raw) {
		return nil, ErrSignature
	}
	var m Manifest
	if json.Unmarshal(data, &m) != nil {
		return nil, ErrUpdate
	}
	if _, ok := parseVersion(m.Version); !ok || len(m.Notes) > maxNotes || len(m.Files) == 0 || len(m.Files) > maxFiles {
		return nil, ErrUpdate
	}
	seen := map[string]bool{}
	for _, f := range m.Files {
		hash, err := hex.DecodeString(f.SHA256)
		if err != nil || len(hash) != sha256.Size || !platformName.MatchString(f.Platform) || seen[f.Platform] ||
			!fileName.MatchString(f.Name) || f.Size < 1 || f.Size > maxFile {
			return nil, ErrUpdate
		}
		seen[f.Platform] = true
	}
	return &m, nil
}

// Client asks one place of publication.
type Client struct {
	Key  ed25519.PublicKey
	Dial func(ctx context.Context, network, address string) (net.Conn, error)

	// Where versions are listed and their files lie.
	List  string
	Files string
	// Hosts that may be asked, also after a redirect.
	Hosts []string

	transport *http.Transport // of tests
}

// NewClient asks the project's releases on GitHub.
func NewClient(key ed25519.PublicKey, dial func(ctx context.Context, network, address string) (net.Conn, error)) *Client {
	return &Client{
		Key: key, Dial: dial,
		List:  "https://api.github.com/repos/Nulliik/2pchat/releases?per_page=30",
		Files: "https://github.com/Nulliik/2pchat/releases/download/",
		Hosts: []string{"api.github.com", "github.com", "objects.githubusercontent.com", "release-assets.githubusercontent.com"},
	}
}

func (c *Client) allowed(u *url.URL) bool {
	return u.Scheme == "https" && u.User == nil && (u.Port() == "" || u.Port() == "443" || c.transport != nil) && slices.Contains(c.Hosts, u.Hostname())
}

func (c *Client) open(ctx context.Context, address string) (*http.Response, error) {
	u, err := url.Parse(address)
	if err != nil || !c.allowed(u) {
		return nil, ErrUpdate
	}
	transport := c.transport
	if transport == nil {
		transport = &http.Transport{DialContext: c.Dial, TLSHandshakeTimeout: replyTimeout, ResponseHeaderTimeout: replyTimeout, DisableKeepAlives: true}
	}
	client := &http.Client{Transport: transport, CheckRedirect: func(r *http.Request, via []*http.Request) error {
		if len(via) > 5 || !c.allowed(r.URL) {
			return ErrUpdate
		}
		return nil
	}}
	r, err := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
	if err != nil {
		return nil, ErrUpdate
	}
	// Nothing about this device or its version.
	r.Header.Set("User-Agent", "2PChat")
	reply, err := client.Do(r)
	if err != nil {
		return nil, fmt.Errorf("%w: %v", ErrUpdate, err)
	}
	if reply.StatusCode != http.StatusOK {
		reply.Body.Close()
		return nil, fmt.Errorf("%w: %d", ErrUpdate, reply.StatusCode)
	}
	return reply, nil
}

func (c *Client) get(ctx context.Context, address string, limit int64) ([]byte, error) {
	ctx, cancel := context.WithTimeout(ctx, replyTimeout)
	defer cancel()
	reply, err := c.open(ctx, address)
	if err != nil {
		return nil, err
	}
	defer reply.Body.Close()
	data, err := io.ReadAll(io.LimitReader(reply.Body, limit+1))
	if err != nil || int64(len(data)) > limit {
		return nil, ErrUpdate
	}
	return data, nil
}

// Check returns the latest version after current that this platform can install,
// or nil. One that is not signed is passed over.
func (c *Client) Check(ctx context.Context, current, platform string) (*Release, error) {
	if len(c.Key) != ed25519.PublicKeySize {
		return nil, ErrSignature
	}
	if _, ok := parseVersion(current); !ok {
		return nil, ErrUpdate
	}
	data, err := c.get(ctx, c.List, maxList)
	if err != nil {
		return nil, err
	}
	var list []struct {
		Tag   string `json:"tag_name"`
		Draft bool   `json:"draft"`
	}
	if json.Unmarshal(data, &list) != nil {
		return nil, ErrUpdate
	}
	var versions []string
	for _, r := range list {
		if version, ok := strings.CutPrefix(r.Tag, tagPrefix); ok && !r.Draft && Newer(version, current) {
			versions = append(versions, version)
		}
	}
	slices.SortFunc(versions, func(a, b string) int {
		x, _ := parseVersion(a)
		y, _ := parseVersion(b)
		return slices.Compare(y[:], x[:])
	})
	var failed error
	for _, version := range versions[:min(len(versions), maxTried)] {
		m, err := c.manifest(ctx, version)
		if err != nil {
			failed = err
			continue
		}
		for _, f := range m.Files {
			if f.Platform == platform {
				return &Release{Version: version, Notes: m.Notes, File: f,
					Page: "https://github.com/Nulliik/2pchat/releases/tag/" + tagPrefix + version}, nil
			}
		}
	}
	return nil, failed
}

func (c *Client) manifest(ctx context.Context, version string) (*Manifest, error) {
	data, err := c.get(ctx, c.Files+tagPrefix+version+"/"+ManifestName, maxManifest)
	if err != nil {
		return nil, err
	}
	signature, err := c.get(ctx, c.Files+tagPrefix+version+"/"+SignatureName, 1<<10)
	if err != nil {
		return nil, err
	}
	m, err := ParseManifest(c.Key, data, signature)
	if err == nil && m.Version != version {
		return nil, ErrSignature // an older one under a new name
	}
	return m, err
}

// Download fetches the file of a release into a folder and returns its path. A file
// that is there and right is not fetched again.
func (c *Client) Download(ctx context.Context, r *Release, dir string, progress func(done int64)) (string, error) {
	if !fileName.MatchString(r.File.Name) || os.MkdirAll(dir, 0o700) != nil {
		return "", ErrUpdate
	}
	path := filepath.Join(dir, r.File.Name)
	if CheckFile(path, r.File) == nil {
		return path, nil
	}
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	reply, err := c.open(ctx, c.Files+tagPrefix+r.Version+"/"+r.File.Name)
	if err != nil {
		return "", err
	}
	defer reply.Body.Close()
	tmp, err := os.CreateTemp(dir, ".part-*")
	if err != nil {
		return "", ErrUpdate
	}
	defer os.Remove(tmp.Name())
	defer tmp.Close()
	hash := sha256.New()
	buffer := make([]byte, 64<<10)
	idle := time.AfterFunc(idleTimeout, cancel)
	defer idle.Stop()
	var done int64
	for {
		n, err := reply.Body.Read(buffer)
		if n > 0 {
			idle.Reset(idleTimeout)
			if done += int64(n); done > r.File.Size {
				return "", ErrUpdate
			}
			hash.Write(buffer[:n])
			if _, werr := tmp.Write(buffer[:n]); werr != nil {
				return "", ErrUpdate
			}
			progress(done)
		}
		if err == io.EOF {
			break
		}
		if err != nil {
			return "", ErrUpdate
		}
	}
	if done != r.File.Size || hex.EncodeToString(hash.Sum(nil)) != strings.ToLower(r.File.SHA256) {
		return "", ErrSignature
	}
	if tmp.Sync() != nil || tmp.Close() != nil || os.Rename(tmp.Name(), path) != nil {
		return "", ErrUpdate
	}
	return path, nil
}

// CheckFile checks that a file is what the manifest says.
func CheckFile(path string, f File) error {
	in, err := os.Open(path)
	if err != nil {
		return ErrUpdate
	}
	defer in.Close()
	hash := sha256.New()
	n, err := io.Copy(hash, io.LimitReader(in, f.Size+1))
	if err != nil || n != f.Size || hex.EncodeToString(hash.Sum(nil)) != strings.ToLower(f.SHA256) {
		return ErrSignature
	}
	return nil
}
