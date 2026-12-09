package update

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

type site struct {
	*httptest.Server
	client *Client
	key    ed25519.PrivateKey
	tags   []string
	files  map[string][]byte
	asked  []string
}

func newSite(t *testing.T) *site {
	t.Helper()
	public, private, err := ed25519.GenerateKey(nil)
	if err != nil {
		t.Fatal(err)
	}
	s := &site{key: private, files: map[string][]byte{}}
	s.Server = httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		s.asked = append(s.asked, r.URL.Path)
		if r.UserAgent() != "2PChat" {
			t.Error(r.UserAgent())
		}
		if r.URL.Path == "/list" {
			var list []map[string]any
			for _, tag := range s.tags {
				list = append(list, map[string]any{"tag_name": tag, "draft": strings.HasSuffix(tag, ".9")})
			}
			_ = json.NewEncoder(w).Encode(list)
			return
		}
		data, ok := s.files[strings.TrimPrefix(r.URL.Path, "/files/")]
		if !ok {
			http.NotFound(w, r)
			return
		}
		_, _ = w.Write(data)
	}))
	t.Cleanup(s.Close)
	u, _ := url.Parse(s.URL)
	s.client = &Client{Key: public, List: s.URL + "/list", Files: s.URL + "/files/", Hosts: []string{u.Hostname()}, transport: s.Client().Transport.(*http.Transport)}
	return s
}

// publish puts a version with one file on the site; change alters it before signing.
func (s *site) publish(version string, content []byte, change func(*Manifest)) {
	hash := sha256.Sum256(content)
	m := Manifest{Version: version, Notes: "notes", Files: []File{{Platform: "p", Name: "a.zip", Size: int64(len(content)), SHA256: hex.EncodeToString(hash[:])}}}
	if change != nil {
		change(&m)
	}
	data, _ := json.Marshal(m)
	tag := tagPrefix + version
	s.tags = append(s.tags, tag)
	s.files[tag+"/"+ManifestName] = data
	s.files[tag+"/"+SignatureName] = Sign(s.key, data)
	s.files[tag+"/a.zip"] = content
}

func TestNewer(t *testing.T) {
	for _, c := range []struct {
		a, b string
		want bool
	}{{"0.1.1", "0.1.0", true}, {"0.1.0", "0.1.0", false}, {"0.0.9", "0.1.0", false}, {"0.10.0", "0.9.9", true}, {"1.0.0", "0.99.99", true},
		{"1.0", "0.1.0", false}, {"01.0.0", "0.1.0", false}, {"1.0.0-x", "0.1.0", false}, {"", "0.1.0", false}, {"1.0.0", "x", false}} {
		if Newer(c.a, c.b) != c.want {
			t.Error(c)
		}
	}
}

func TestLatestSignedVersionIsFound(t *testing.T) {
	s := newSite(t)
	ctx := context.Background()
	if r, err := s.client.Check(ctx, "0.1.0", "p"); r != nil || err != nil {
		t.Fatal(r, err)
	}
	s.tags = append(s.tags, "v9.9.9", "v0.0.9.5", "flutter-vx", "flutter-v0.2.9") // others, and a draft
	s.publish("0.1.0", []byte("same"), nil)
	s.publish("0.1.2", []byte("new"), nil)
	s.publish("0.1.1", []byte("between"), nil)
	r, err := s.client.Check(ctx, "0.1.0", "p")
	if err != nil || r == nil || r.Version != "0.1.2" || r.Notes != "notes" || r.File.Name != "a.zip" {
		t.Fatal(r, err)
	}
	if r, err := s.client.Check(ctx, "0.1.2", "p"); r != nil || err != nil {
		t.Fatal(r, err)
	}
	if r, err := s.client.Check(ctx, "0.1.0", "other"); r != nil || err != nil {
		t.Fatal(r, err)
	}
	// What is not signed hides nothing, and is not offered.
	s.publish("0.3.0", []byte("evil"), nil)
	s.files["flutter-v0.3.0/"+SignatureName] = s.files["flutter-v0.1.2/"+SignatureName]
	if r, err := s.client.Check(ctx, "0.1.0", "p"); err != nil || r == nil || r.Version != "0.1.2" {
		t.Fatal(r, err)
	}
	if r, err := s.client.Check(ctx, "0.2.0", "p"); r != nil || !errors.Is(err, ErrSignature) {
		t.Fatal(r, err)
	}
	// A signed old one under a new name.
	s.files["flutter-v0.3.0/"+ManifestName] = s.files["flutter-v0.1.1/"+ManifestName]
	s.files["flutter-v0.3.0/"+SignatureName] = s.files["flutter-v0.1.1/"+SignatureName]
	if r, err := s.client.Check(ctx, "0.2.0", "p"); r != nil || !errors.Is(err, ErrSignature) {
		t.Fatal(r, err)
	}
	s.client.Key = nil
	if _, err := s.client.Check(ctx, "0.1.0", "p"); !errors.Is(err, ErrSignature) {
		t.Fatal(err)
	}
}

func TestManifestIsChecked(t *testing.T) {
	public, private, _ := ed25519.GenerateKey(nil)
	good := Manifest{Version: "1.2.3", Files: []File{{Platform: "windows-x64", Name: "a.zip", Size: 1, SHA256: strings.Repeat("0", 64)}}}
	parse := func(m Manifest) error {
		data, _ := json.Marshal(m)
		_, err := ParseManifest(public, data, Sign(private, data))
		return err
	}
	if err := parse(good); err != nil {
		t.Fatal(err)
	}
	for name, change := range map[string]func(*Manifest){
		"version":   func(m *Manifest) { m.Version = "1.2" },
		"no files":  func(m *Manifest) { m.Files = nil },
		"many":      func(m *Manifest) { m.Files = make([]File, maxFiles+1) },
		"notes":     func(m *Manifest) { m.Notes = strings.Repeat("x", maxNotes+1) },
		"path":      func(m *Manifest) { m.Files[0].Name = "../a.zip" },
		"folder":    func(m *Manifest) { m.Files[0].Name = "a/b.zip" },
		"drive":     func(m *Manifest) { m.Files[0].Name = "c:a.zip" },
		"hidden":    func(m *Manifest) { m.Files[0].Name = ".a" },
		"empty":     func(m *Manifest) { m.Files[0].Size = 0 },
		"huge":      func(m *Manifest) { m.Files[0].Size = maxFile + 1 },
		"hash":      func(m *Manifest) { m.Files[0].SHA256 = "00" },
		"platform":  func(m *Manifest) { m.Files[0].Platform = "A B" },
		"twice":     func(m *Manifest) { m.Files = append(m.Files, m.Files[0]) },
		"no digits": func(m *Manifest) { m.Version = "a.b.c" },
	} {
		m := good
		m.Files = append([]File{}, good.Files...)
		change(&m)
		if parse(m) == nil {
			t.Error(name)
		}
	}
	data, _ := json.Marshal(good)
	sig := Sign(private, data)
	for i := range data {
		bad := bytes.Clone(data)
		bad[i] ^= 1
		if _, err := ParseManifest(public, bad, sig); !errors.Is(err, ErrSignature) {
			t.Fatal(i)
		}
	}
	// A signature made for something else does not count.
	other := []byte(strings.TrimSpace(string(Sign(private, nil))))
	if _, err := ParseManifest(public, data, other); !errors.Is(err, ErrSignature) {
		t.Fatal(err)
	}
}

func TestDownloadIsChecked(t *testing.T) {
	s := newSite(t)
	ctx := context.Background()
	content := bytes.Repeat([]byte("content "), 50000)
	s.publish("0.2.0", content, nil)
	r, err := s.client.Check(ctx, "0.1.0", "p")
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	var done int64
	path, err := s.client.Download(ctx, r, dir, func(n int64) { done = n })
	if got, _ := os.ReadFile(path); err != nil || !bytes.Equal(got, content) || done != int64(len(content)) {
		t.Fatal(err)
	}
	// It is there, so nothing is asked; damaged, it is fetched again.
	before := len(s.asked)
	if _, err := s.client.Download(ctx, r, dir, func(int64) {}); err != nil || len(s.asked) != before {
		t.Fatal(err)
	}
	_ = os.WriteFile(path, content[:10], 0o600)
	if _, err := s.client.Download(ctx, r, dir, func(int64) {}); err != nil || len(s.asked) != before+1 {
		t.Fatal(err)
	}
	for name, bad := range map[string][]byte{"longer": append(bytes.Clone(content), 'x'), "shorter": content[1:], "other": append([]byte("X"), content[1:]...)} {
		s.files["flutter-v0.2.0/a.zip"] = bad
		empty := t.TempDir()
		if _, err := s.client.Download(ctx, r, empty, func(int64) {}); err == nil {
			t.Error(name)
		}
		if left, _ := os.ReadDir(empty); len(left) != 0 {
			t.Error(name, left)
		}
	}
	// One that never ends is left soon.
	s.files["flutter-v0.2.0/a.zip"] = bytes.Repeat(content, 40)
	if _, err := s.client.Download(ctx, r, t.TempDir(), func(n int64) { done = n }); err == nil || done > int64(len(content)) {
		t.Fatal(done, err)
	}
	cancelled, cancel := context.WithCancel(ctx)
	cancel()
	if _, err := s.client.Download(cancelled, r, t.TempDir(), func(int64) {}); err == nil {
		t.Fatal("cancelled")
	}
}

func TestOnlyKnownHostsAreAsked(t *testing.T) {
	c := NewClient(nil, nil)
	for address, want := range map[string]bool{
		"https://github.com/Nulliik/2pchat/x": true, "https://release-assets.githubusercontent.com/x": true, "https://api.github.com:443/x": true,
		"http://github.com/x": false, "https://github.com:444/x": false, "https://evil.example/x": false, "https://u@github.com/x": false,
		"https://github.com.evil.example/x": false, "ftp://github.com/x": false, "https://[::1]/x": false,
	} {
		u, err := url.Parse(address)
		if err != nil || c.allowed(u) != want {
			t.Error(address)
		}
	}
	if _, err := c.get(context.Background(), "https://evil.example/x", 10); !errors.Is(err, ErrUpdate) {
		t.Error(err)
	}
	// Nor after a redirect. The certificate of the test is also that of example.com.
	s := newSite(t)
	other := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { _, _ = w.Write([]byte("x")) }))
	defer other.Close()
	away := httptest.NewTLSServer(http.RedirectHandler("https://example.com/", http.StatusFound))
	defer away.Close()
	s.client.transport = s.client.transport.Clone()
	s.client.transport.DialContext = func(ctx context.Context, network, address string) (net.Conn, error) {
		if strings.HasPrefix(address, "example.com") {
			address = other.Listener.Addr().String()
		}
		return new(net.Dialer).DialContext(ctx, network, address)
	}
	if _, err := s.client.get(context.Background(), away.URL, 10); !errors.Is(err, ErrUpdate) {
		t.Error("another host", err)
	}
	s.client.Hosts = append(s.client.Hosts, "example.com")
	if data, err := s.client.get(context.Background(), away.URL, 10); err != nil || string(data) != "x" {
		t.Error("a known host", err)
	}
}

func pack(t *testing.T, entries ...string) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "p.zip")
	out, err := os.Create(path)
	if err != nil {
		t.Fatal(err)
	}
	w := zip.NewWriter(out)
	for _, name := range entries {
		f, err := w.Create(name)
		if err == nil && !strings.HasSuffix(name, "/") {
			_, err = f.Write([]byte("new " + name))
		}
		if err != nil {
			t.Fatal(err)
		}
	}
	if w.Close() != nil || out.Close() != nil {
		t.Fatal("zip")
	}
	return path
}

func TestUnpackStaysInItsFolder(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "new")
	if err := Unpack(pack(t, "./", "./"+Program, "./"+Helper, "./data/", "./data/app.so"), dir); err != nil {
		t.Fatal(err)
	}
	if got, _ := os.ReadFile(filepath.Join(dir, "data", "app.so")); string(got) != "new ./data/app.so" {
		t.Fatalf("%s", got)
	}
	for _, bad := range []string{"../x", "data/../../x", "/x", "c:/x", "c:x", "a\\..\\..\\x", "x:stream", previousDir + "-1/x", "NUL", "nul.txt", "data/Com1.so", "lpt²", "data/con /x", "x.", "data/x /y", "a/" + strings.Repeat("x", maxEntryName)} {
		if Unpack(pack(t, Program, Helper, bad), filepath.Join(t.TempDir(), "new")) == nil {
			t.Error(bad)
		}
	}
	for _, missing := range [][]string{{Program}, {Helper}, {Program + "/", Helper}} {
		if Unpack(pack(t, missing...), filepath.Join(t.TempDir(), "new")) == nil {
			t.Error(missing)
		}
	}
	if Unpack(pack(t, Program, Helper, Program), filepath.Join(t.TempDir(), "new")) == nil {
		t.Error("twice")
	}
}

func write(t *testing.T, dir string, files map[string]string) {
	t.Helper()
	for name, text := range files {
		path := filepath.Join(dir, filepath.FromSlash(name))
		if os.MkdirAll(filepath.Dir(path), 0o700) != nil || os.WriteFile(path, []byte(text), 0o600) != nil {
			t.Fatal(name)
		}
	}
}

func read(t *testing.T, dir string) map[string]string {
	t.Helper()
	out := map[string]string{}
	_ = filepath.Walk(dir, func(path string, info os.FileInfo, err error) error {
		if err == nil && !info.IsDir() {
			data, _ := os.ReadFile(path)
			local, _ := filepath.Rel(dir, path)
			out[filepath.ToSlash(local)] = string(data)
		}
		return err
	})
	return out
}

func TestReplaceAllOrNothing(t *testing.T) {
	old := map[string]string{Program: "1", "data/app.so": "1", "tor/tor.exe": "1", "kept.txt": "mine"}
	fresh := map[string]string{Program: "2", Helper: "2", "data/app.so": "2", "data/more/x": "2"}
	from, to := t.TempDir(), t.TempDir()
	write(t, to, old)
	write(t, from, fresh)
	if err := Replace(from, to); err != nil {
		t.Fatal(err)
	}
	got := read(t, to)
	want := map[string]string{Program: "2", Helper: "2", "data/app.so": "2", "data/more/x": "2", "tor/tor.exe": "1", "kept.txt": "mine"}
	if len(got) != len(want) {
		t.Fatal(got)
	}
	for name, text := range want {
		if got[name] != text {
			t.Fatal(name, got)
		}
	}
	// A folder in the way of a file: everything is as before.
	from, to = t.TempDir(), t.TempDir()
	write(t, to, old)
	write(t, from, map[string]string{Program: "2", "added.txt": "2", "data/app.so": "2", "kept.txt/x": "2"})
	write(t, to, map[string]string{"zz": "file"})
	write(t, from, map[string]string{"zz/y": "2"})
	if Replace(from, to) == nil {
		t.Fatal("replaced")
	}
	got = read(t, to)
	if len(got) != len(old)+1 || got["zz"] != "file" {
		t.Fatal(got)
	}
	for name, text := range old {
		if got[name] != text {
			t.Fatal(name, got)
		}
	}
	// Not a folder of the application.
	other := t.TempDir()
	if Replace(from, other) == nil || len(read(t, other)) != 0 {
		t.Fatal("another folder")
	}
}

func FuzzParseManifest(f *testing.F) {
	public, private, _ := ed25519.GenerateKey(bytes.NewReader(make([]byte, 64)))
	f.Add([]byte(`{"version":"1.2.3","files":[{"platform":"p","name":"a","size":1,"sha256":"00"}]}`))
	f.Fuzz(func(t *testing.T, data []byte) {
		m, err := ParseManifest(public, data, Sign(private, data))
		if err != nil {
			return
		}
		for _, file := range m.Files {
			if filepath.Base(file.Name) != file.Name || !filepath.IsLocal(file.Name) || file.Size > maxFile {
				t.Fatal(file)
			}
		}
	})
}
