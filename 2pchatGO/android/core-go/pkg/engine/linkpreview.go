package engine

import (
	"bytes"
	"context"
	"errors"
	"image"
	"image/color"
	_ "image/gif"
	_ "image/png"
	"io"
	"mime"
	"net/http"
	"net/netip"
	"net/url"
	"strings"
	"syscall"
	"time"
	"unicode"
	"unicode/utf8"

	"golang.org/x/net/html"
	"golang.org/x/net/html/atom"
)

// A preview of a link is made from its page by this device, if the user turned
// that on: whoever sent the link chose the page, and its server learns that it
// was asked. Therefore
//   - pages and pictures come over HTTPS on its usual port only, also after a
//     redirect, without cookies or a referrer;
//   - they come over Tor whenever Tor is chosen or the address must stay hidden,
//     and then not at all until Tor is ready; else through the user's proxy;
//   - no address of this device, its network or an overlay is asked;
//   - the picture is decoded here, and only a small JPEG of it is passed on.

const (
	maxLinkLength    = 2048
	maxLinkPage      = 512 << 10
	maxLinkPicture   = 5 << 20
	maxLinkPixels    = 16 << 20
	linkPictureSide  = 512
	maxLinkRedirects = 4
	linkTimeout      = 20 * time.Second
	maxLinkFetches   = 3
)

// ErrLink: the page has no preview.
var ErrLink = errors.New("link")

// LinkPreview is what a page says about itself.
type LinkPreview struct {
	Site    string `json:"site"`
	Title   string `json:"title,omitempty"`
	Text    string `json:"text,omitempty"`
	Picture []byte `json:"picture,omitempty"` // JPEG
}

// LinkPreview asks the page at address about itself. With hidden only Tor is
// used.
func (e *Engine) LinkPreview(address string, hidden bool) (*LinkPreview, error) {
	page, err := linkAddress(address)
	if err != nil {
		return nil, err
	}
	e.mu.Lock()
	hidden = hidden || e.routes[Onion] != nil
	e.mu.Unlock()
	dial, err := e.internetDial(hidden, onlyPublic)
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithTimeout(e.ctx, linkTimeout)
	defer cancel()
	select {
	case e.linkSlots <- struct{}{}:
		defer func() { <-e.linkSlots }()
	case <-ctx.Done():
		return nil, ErrLink
	}
	return fetchLink(ctx, &http.Transport{DialContext: dial, DisableKeepAlives: true, MaxResponseHeaderBytes: 64 << 10}, page)
}

// linkAddress checks an address that someone else may have chosen.
func linkAddress(address string) (*url.URL, error) {
	if len(address) > maxLinkLength {
		return nil, ErrLink
	}
	u, err := url.Parse(address)
	if err != nil || u.Scheme != "https" || u.User != nil || u.Port() != "" && u.Port() != "443" {
		return nil, ErrLink
	}
	host := strings.ToLower(strings.TrimSuffix(u.Hostname(), "."))
	if ip, err := netip.ParseAddr(host); err == nil {
		if !publicIP(ip) {
			return nil, ErrLink
		}
	} else {
		// A proxy resolves names itself, so names of local networks end here.
		dot := strings.LastIndexByte(host, '.')
		if dot < 1 || strings.Trim(host[dot+1:], "0123456789") == "" {
			return nil, ErrLink
		}
		switch host[dot+1:] {
		case "local", "localhost", "internal", "lan", "home", "arpa", "onion", "i2p":
			return nil, ErrLink
		}
	}
	u.Fragment, u.RawFragment = "", ""
	return u, nil
}

// notPublic are ranges that netip has no name for.
var notPublic = []netip.Prefix{
	netip.MustParsePrefix("0.0.0.0/8"), netip.MustParsePrefix("100.64.0.0/10"), netip.MustParsePrefix("192.0.0.0/24"),
	netip.MustParsePrefix("198.18.0.0/15"), netip.MustParsePrefix("240.0.0.0/4"),
}

var globalIPv6, translatedIPv4 = netip.MustParsePrefix("2000::/3"), netip.MustParsePrefix("64:ff9b::/96")

// publicIP reports whether ip is an address of the internet.
func publicIP(ip netip.Addr) bool {
	ip = ip.Unmap()
	if translatedIPv4.Contains(ip) {
		b := ip.As16()
		ip = netip.AddrFrom4([4]byte(b[12:]))
	}
	if !ip.IsGlobalUnicast() || ip.IsPrivate() || ip.Zone() != "" || ip.Is6() && !globalIPv6.Contains(ip) {
		return false
	}
	for _, p := range notPublic {
		if p.Contains(ip) {
			return false
		}
	}
	return true
}

// onlyPublic refuses a connection after its name was resolved, so that no name
// can lead into the local network.
func onlyPublic(_, address string, _ syscall.RawConn) error {
	at, err := netip.ParseAddrPort(address)
	if err != nil || !publicIP(at.Addr()) {
		return ErrLink
	}
	return nil
}

func fetchLink(ctx context.Context, transport http.RoundTripper, page *url.URL) (*LinkPreview, error) {
	client := &http.Client{Transport: transport, CheckRedirect: func(r *http.Request, via []*http.Request) error {
		if len(via) > maxLinkRedirects {
			return ErrLink
		}
		r.Header.Del("Referer")
		_, err := linkAddress(r.URL.String())
		return err
	}}
	get := func(at *url.URL, accept string, most int64) ([]byte, *http.Response, error) {
		r, err := http.NewRequestWithContext(ctx, http.MethodGet, at.String(), nil)
		if err != nil {
			return nil, nil, ErrLink
		}
		// Nothing about this device or its user.
		r.Header.Set("User-Agent", "Mozilla/5.0")
		r.Header.Set("Accept", accept)
		reply, err := client.Do(r)
		if errors.Is(err, ErrLink) {
			return nil, nil, ErrLink
		} else if err != nil {
			return nil, nil, ErrOffline
		}
		defer func() { _ = reply.Body.Close() }()
		if reply.StatusCode != http.StatusOK {
			return nil, nil, ErrLink
		}
		data, err := io.ReadAll(io.LimitReader(reply.Body, most))
		if err != nil && len(data) == 0 {
			return nil, nil, ErrLink
		}
		return data, reply, nil
	}
	data, reply, err := get(page, "text/html", maxLinkPage)
	if err != nil {
		return nil, err
	}
	if kind, _, _ := mime.ParseMediaType(reply.Header.Get("Content-Type")); kind != "text/html" && kind != "application/xhtml+xml" {
		return nil, ErrLink
	}
	out, picture := readPage(data)
	if out.Title == "" && out.Text == "" {
		return nil, ErrLink
	}
	// The name of the server, not what the page calls itself.
	out.Site = strings.TrimPrefix(strings.ToLower(reply.Request.URL.Hostname()), "www.")
	if picture == "" {
		return out, nil
	}
	if at, err := reply.Request.URL.Parse(picture); err == nil {
		if at, err = linkAddress(at.String()); err == nil {
			if data, _, err := get(at, "image/jpeg,image/png,image/gif", maxLinkPicture+1); err == nil {
				out.Picture = linkPicture(data)
			}
		}
	}
	return out, nil
}

// readPage finds the title, the description and the picture that a page names.
func readPage(data []byte) (*LinkPreview, string) {
	found := map[string]string{}
	z := html.NewTokenizer(bytes.NewReader(data))
	for z.Next() != html.ErrorToken {
		t := z.Token()
		if t.Type != html.StartTagToken && t.Type != html.SelfClosingTagToken {
			continue
		}
		switch t.DataAtom {
		case atom.Title:
			if z.Next() == html.TextToken && found["title"] == "" {
				found["title"] = z.Token().Data
			}
		case atom.Meta:
			var name, content string
			for _, a := range t.Attr {
				switch a.Key {
				case "name", "property":
					name = strings.ToLower(strings.TrimSpace(a.Val))
				case "content":
					content = a.Val
				}
			}
			if name != "title" && found[name] == "" {
				found[name] = content
			}
		}
	}
	first := func(most int, names ...string) string {
		for _, name := range names {
			if text := plainLine(found[name], most); text != "" {
				return text
			}
		}
		return ""
	}
	picture := strings.TrimSpace(found["og:image"])
	if picture == "" {
		picture = strings.TrimSpace(found["twitter:image"])
	}
	return &LinkPreview{Title: first(120, "og:title", "twitter:title", "title"),
		Text: first(200, "og:description", "twitter:description", "description")}, picture
}

// plainLine makes one line of a text, without what could disguise it. A text of
// another encoding is dropped.
func plainLine(text string, most int) string {
	if !utf8.ValidString(text) {
		return ""
	}
	text = strings.Map(func(r rune) rune {
		if unicode.IsSpace(r) {
			return ' '
		}
		if unicode.IsControl(r) || unicode.Is(unicode.Cf, r) && r != 0x200d {
			return -1
		}
		return r
	}, text)
	runes := []rune(strings.Join(strings.Fields(text), " "))
	if len(runes) > most {
		return string(runes[:most-1]) + "…"
	}
	return string(runes)
}

// linkPicture makes a small JPEG of a picture, or nil.
func linkPicture(data []byte) []byte {
	if len(data) > maxLinkPicture {
		return nil
	}
	cfg, _, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil || cfg.Width < 1 || cfg.Height < 1 || cfg.Width > maxLinkPixels/cfg.Height {
		return nil
	}
	img, _, err := image.Decode(bytes.NewReader(data))
	if err != nil {
		return nil
	}
	out, err := encodeJPEG(shrink(img, linkPictureSide), 80)
	if err != nil {
		return nil
	}
	return out
}

// shrink returns img with no side longer than side, each pixel the mean of those
// it stands for.
func shrink(img image.Image, side int) image.Image {
	b := img.Bounds()
	w, h := b.Dx(), b.Dy()
	if w <= side && h <= side {
		return img
	}
	longest := max(w, h)
	nw, nh := max(1, w*side/longest), max(1, h*side/longest)
	out := image.NewRGBA64(image.Rect(0, 0, nw, nh))
	for y := range nh {
		y0, y1 := b.Min.Y+y*h/nh, b.Min.Y+max((y+1)*h/nh, y*h/nh+1)
		for x := range nw {
			x0, x1 := b.Min.X+x*w/nw, b.Min.X+max((x+1)*w/nw, x*w/nw+1)
			var r, g, bl, a, n uint64
			for sy := y0; sy < y1; sy++ {
				for sx := x0; sx < x1; sx++ {
					pr, pg, pb, pa := img.At(sx, sy).RGBA()
					r, g, bl, a, n = r+uint64(pr), g+uint64(pg), bl+uint64(pb), a+uint64(pa), n+1
				}
			}
			out.SetRGBA64(x, y, color.RGBA64{R: uint16(r / n), G: uint16(g / n), B: uint16(bl / n), A: uint16(a / n)})
		}
	}
	return out
}
