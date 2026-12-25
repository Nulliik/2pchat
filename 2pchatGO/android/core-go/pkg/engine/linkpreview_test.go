package engine

import (
	"bytes"
	"context"
	"crypto/tls"
	"errors"
	"image"
	"image/jpeg"
	"image/png"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"net/url"
	"strings"
	"testing"
)

// linkSite serves pages for any host name.
func linkSite(t *testing.T, serve http.HandlerFunc) http.RoundTripper {
	t.Helper()
	server := httptest.NewTLSServer(serve)
	t.Cleanup(server.Close)
	return &http.Transport{
		DialContext: func(ctx context.Context, network, _ string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, network, server.Listener.Addr().String())
		},
		TLSClientConfig: &tls.Config{InsecureSkipVerify: true},
	}
}

func linkOf(t *testing.T, transport http.RoundTripper, address string) (*LinkPreview, error) {
	t.Helper()
	page, err := linkAddress(address)
	if err != nil {
		t.Fatal(err)
	}
	return fetchLink(context.Background(), transport, page)
}

func TestLinkPreview(t *testing.T) {
	var drawn bytes.Buffer
	if err := png.Encode(&drawn, image.NewRGBA(image.Rect(0, 0, 1200, 600))); err != nil {
		t.Fatal(err)
	}
	site := linkSite(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Cookie")+r.Header.Get("Referer") != "" || r.UserAgent() != "Mozilla/5.0" {
			t.Errorf("told the site too much: %v", r.Header)
		}
		http.SetCookie(w, &http.Cookie{Name: "id", Value: "1"})
		switch r.URL.Path {
		case "/old":
			http.Redirect(w, r, "https://www.example.org/page", http.StatusFound)
		case "/page":
			w.Header().Set("Content-Type", "text/html; charset=utf-8")
			_, _ = w.Write([]byte(`<html><head><title>Plain</title><meta property="og:title" content="Tom &amp;
				Jerry"><meta name=description content="Two` + "\u202e" + ` friends"><meta property='og:image' content='/a.png'></head>`))
		case "/a.png":
			_, _ = w.Write(drawn.Bytes())
		case "/title":
			w.Header().Set("Content-Type", "text/html")
			_, _ = w.Write([]byte("<title> Only a title </title>" + strings.Repeat("x", 2*maxLinkPage)))
		case "/inside":
			http.Redirect(w, r, "https://192.168.0.1/", http.StatusFound)
		case "/clear":
			http.Redirect(w, r, "http://example.org/page", http.StatusFound)
		case "/loop":
			http.Redirect(w, r, "/loop", http.StatusFound)
		case "/empty":
			w.Header().Set("Content-Type", "text/html")
		default:
			w.Header().Set("Content-Type", "application/pdf")
			_, _ = w.Write([]byte("<title>no page</title>"))
		}
	})
	got, err := linkOf(t, site, "https://example.org/old#part")
	if err != nil {
		t.Fatal(err)
	}
	if got.Site != "example.org" || got.Title != "Tom & Jerry" || got.Text != "Two friends" {
		t.Fatalf("%+v", got)
	}
	if cfg, err := jpeg.DecodeConfig(bytes.NewReader(got.Picture)); err != nil || cfg.Width != 512 || cfg.Height != 256 {
		t.Fatalf("%+v %v", cfg, err)
	}
	if got, err := linkOf(t, site, "https://example.org/title"); err != nil || got.Title != "Only a title" || got.Picture != nil {
		t.Fatalf("%+v %v", got, err)
	}
	for _, path := range []string{"inside", "clear", "loop", "empty", "file.pdf"} {
		if got, err := linkOf(t, site, "https://example.org/"+path); !errors.Is(err, ErrLink) {
			t.Errorf("%s: %+v %v", path, got, err)
		}
	}
}

func TestLinkAddresses(t *testing.T) {
	for _, bad := range []string{"", "http://example.org", "https://localhost/", "https://router.lan", "https://a.local.", "https://user@example.org",
		"https://example.org:8443", "https://127.0.0.1", "https://[::1]/", "https://10.0.0.1", "https://[200:1::1]/", "https://2130706433/", "https://1.2.3.077x.1/",
		"https://x.onion/", "ftp://example.org", "https://example.org/" + strings.Repeat("a", maxLinkLength)} {
		if u, err := linkAddress(bad); err == nil {
			t.Errorf("took %q as %v", bad, u)
		}
	}
	for _, good := range []string{"https://example.org", "https://пример.рф/страница", "https://example.org:443/a?b=c#d", "https://1.1.1.1/"} {
		if _, err := linkAddress(good); err != nil {
			t.Errorf("refused %q", good)
		}
	}
	for ip, public := range map[string]bool{"8.8.8.8": true, "2a00:1450::1": true, "64:ff9b::808:808": true, "64:ff9b::a00:1": false, "::ffff:10.0.0.1": false,
		"100.64.0.1": false, "169.254.169.254": false, "0.0.0.0": false, "fd00::1": false, "fe80::1": false, "224.0.0.1": false, "255.255.255.255": false, "201::1": false} {
		if publicIP(netip.MustParseAddr(ip)) != public {
			t.Errorf("%s: want public %v", ip, public)
		}
	}
}

// A name of the internet must not lead into the local network, and without Tor
// nothing is asked if Tor is chosen.
func TestLinkPreviewFollowsTheRoutes(t *testing.T) {
	a := startNode(t, newSeed(t), t.TempDir())
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = l.Close() }()
	dial, err := a.internetDial(false, onlyPublic)
	if err != nil {
		t.Fatal(err)
	}
	if c, err := dial(context.Background(), "tcp", l.Addr().String()); err == nil {
		_ = c.Close()
		t.Fatal("connected to this device")
	}
	if _, err := a.LinkPreview("https://example.org", true); !errors.Is(err, ErrRoute) {
		t.Fatalf("hidden without Tor: %v", err)
	}
	if _, err := a.StartRoute(Onion, ""); err != nil {
		t.Fatal(err)
	}
	if _, err := a.LinkPreview("https://example.org", false); !errors.Is(err, ErrRoute) {
		t.Fatalf("Tor not ready: %v", err)
	}
}

func FuzzReadPage(f *testing.F) {
	f.Add([]byte(`<title>a</title><meta property="og:image" content="//x/y">`))
	f.Fuzz(func(t *testing.T, data []byte) {
		got, picture := readPage(data)
		if len([]rune(got.Title)) > 120 || len([]rune(got.Text)) > 200 {
			t.Fatal("too long")
		}
		if u, err := (&url.URL{Scheme: "https", Host: "example.org"}).Parse(picture); err == nil {
			_, _ = linkAddress(u.String())
		}
	})
}
