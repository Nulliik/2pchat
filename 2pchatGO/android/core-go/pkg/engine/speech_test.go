package engine

import (
	"bytes"
	"compress/gzip"
	"crypto/rand"
	"crypto/sha256"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"
)

func TestSpeechInstall(t *testing.T) {
	var b bytes.Buffer
	w := gzip.NewWriter(&b)
	w.Write([]byte("model"))
	w.Close()
	dir := t.TempDir()
	p := speechPack{int64(b.Len()), 5, fmt.Sprintf("%x", sha256.Sum256([]byte("model")))}
	for _, bad := range []speechPack{{p.Bytes, 4, p.SHA256}, {p.Bytes, 5, "wrong"}, {p.Bytes - 1, 5, p.SHA256}} {
		if bad.install(bytes.NewReader(b.Bytes()), dir) == nil {
			t.Fatal("accepted invalid pack")
		}
		if files, _ := os.ReadDir(dir); len(files) != 0 {
			t.Fatal("partial file")
		}
	}
	if err := p.install(&b, dir); err != nil {
		t.Fatal(err)
	}
	if data, err := os.ReadFile(filepath.Join(dir, p.SHA256+".tzf")); err != nil || string(data) != "model" {
		t.Fatal(err)
	}
}

func TestSpeechDownload(t *testing.T) {
	model := make([]byte, 300<<10)
	rand.Read(model)
	var b bytes.Buffer
	w := gzip.NewWriter(&b)
	w.Write(model)
	w.Close()
	packed := b.Bytes()
	pack := speechPack{int64(len(packed)), int64(len(model)), fmt.Sprintf("%x", sha256.Sum256(model))}

	// What each request in turn gets: at most this many bytes, -1 for a refusal.
	run := func(t *testing.T, plan []int, ranges bool) (*Engine, string, *[]string) {
		var mu sync.Mutex
		asked := &[]string{}
		server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			mu.Lock()
			limit := len(packed)
			if len(*asked) < len(plan) {
				limit = plan[len(*asked)]
			}
			*asked = append(*asked, r.Header.Get("Range"))
			mu.Unlock()
			if limit < 0 {
				w.WriteHeader(http.StatusBadGateway)
				return
			}
			from := 0
			if ranges {
				fmt.Sscanf(r.Header.Get("Range"), "bytes=%d-", &from)
			}
			w.Header().Set("Content-Length", fmt.Sprint(len(packed)-from))
			if from > 0 {
				w.Header().Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", from, len(packed)-1, len(packed)))
				w.WriteHeader(http.StatusPartialContent)
			}
			w.Write(packed[from:min(from+limit, len(packed))])
			if from+limit < len(packed) {
				w.(http.Flusher).Flush()
				if limit == 7 { // hangs until the client leaves
					<-r.Context().Done()
				}
				panic(http.ErrAbortHandler)
			}
		}))
		t.Cleanup(server.Close)
		e := startNode(t, newSeed(t), t.TempDir()).Engine
		e.speech.base, e.speech.pause = server.URL+"/", time.Millisecond
		return e, t.TempDir(), asked
	}
	check := func(t *testing.T, dir string, want bool) {
		t.Helper()
		data, err := os.ReadFile(filepath.Join(dir, pack.SHA256+".tzf"))
		if got := err == nil && bytes.Equal(data, model); got != want {
			t.Fatalf("installed %v, want %v", got, want)
		}
	}

	t.Run("resumes", func(t *testing.T) {
		e, dir, asked := run(t, []int{100 << 10, -1, 100 << 10}, true)
		if err := e.downloadSpeechPack("x", pack, dir, false); err != nil {
			t.Fatal(err)
		}
		check(t, dir, true)
		if (*asked)[0] != "" || len(*asked) != 4 || (*asked)[1] == "" || (*asked)[1] != (*asked)[2] || (*asked)[3] <= (*asked)[2] {
			t.Fatal(*asked)
		}
		if files, _ := os.ReadDir(dir); len(files) != 1 {
			t.Fatal("something stayed")
		}
	})
	t.Run("server without ranges", func(t *testing.T) {
		e, dir, _ := run(t, []int{100 << 10}, false)
		if err := e.downloadSpeechPack("x", pack, dir, false); err != nil {
			t.Fatal(err)
		}
		check(t, dir, true)
	})
	t.Run("goes on in the next call", func(t *testing.T) {
		e, dir, asked := run(t, []int{100 << 10, -1, -1, -1}, true)
		if err := e.downloadSpeechPack("x", pack, dir, false); !errors.Is(err, ErrSpeechDownload) {
			t.Fatal(err)
		}
		check(t, dir, false)
		if err := e.downloadSpeechPack("x", pack, dir, false); err != nil {
			t.Fatal(err)
		}
		check(t, dir, true)
		if last := (*asked)[len(*asked)-1]; last == "" {
			t.Fatal("started again")
		}
	})
	t.Run("wrong content does not stay", func(t *testing.T) {
		e, dir, _ := run(t, nil, true)
		wrong := pack
		wrong.SHA256 = "wrong"
		if err := e.downloadSpeechPack("x", wrong, dir, false); !errors.Is(err, ErrSpeechDownload) {
			t.Fatal(err)
		}
		if files, _ := os.ReadDir(dir); len(files) != 0 {
			t.Fatal("something stayed")
		}
	})
	t.Run("cancel", func(t *testing.T) {
		e, dir, _ := run(t, []int{7}, true)
		result := make(chan error, 1)
		go func() { result <- e.downloadSpeechPack("x", pack, dir, false) }()
		for limit := time.Now().Add(10 * time.Second); e.SpeechPackProgress("x") != 7; time.Sleep(time.Millisecond) {
			if time.Now().After(limit) {
				t.Fatal("no progress")
			}
		}
		e.CancelSpeechPack("x")
		if err := <-result; !errors.Is(err, ErrSpeechCanceled) {
			t.Fatal(err)
		}
		if files, _ := os.ReadDir(dir); len(files) != 0 {
			t.Fatal("something stayed")
		}
	})
	t.Run("no route", func(t *testing.T) {
		e, dir, asked := run(t, nil, true)
		if err := e.downloadSpeechPack("x", pack, dir, true); !errors.Is(err, ErrRoute) || len(*asked) != 0 {
			t.Fatal(err, *asked)
		}
	})
}

// The real server: SPEECH_NETWORK=1.
func TestSpeechDownloadNetwork(t *testing.T) {
	if os.Getenv("SPEECH_NETWORK") == "" {
		t.Skip("needs the internet")
	}
	e, dir := startNode(t, newSeed(t), t.TempDir()).Engine, t.TempDir()
	if err := e.DownloadSpeechPack("en-ru-uk", dir, false); err != nil {
		t.Fatal(err)
	}
}
