package transport

import (
	"bufio"
	"context"
	"io"
	"net"
	"strings"
	"testing"
	"time"
)

func TestSplitProxyAuth(t *testing.T) {
	for _, c := range []struct{ in, host, user, password string }{
		{"127.0.0.1:9050", "127.0.0.1:9050", "", ""},
		{"2pchat:s3cret@127.0.0.1:9050", "127.0.0.1:9050", "2pchat", "s3cret"},
		{"a:b:c@127.0.0.1:1", "127.0.0.1:1", "a", "b:c"},
		{":nouser@127.0.0.1:1", "127.0.0.1:1", "", ""},
		{"nopassword@127.0.0.1:1", "127.0.0.1:1", "", ""},
	} {
		host, auth := SplitProxyAuth(c.in)
		user, password := "", ""
		if auth != nil {
			user, password = auth.User, auth.Password
		}
		if host != c.host || user != c.user || password != c.password {
			t.Fatalf("%q: %q %q %q", c.in, host, user, password)
		}
	}
	if got := RedactProxy("2pchat:s3cret@127.0.0.1:9050"); strings.Contains(got, "s3cret") {
		t.Fatalf("secret in %q", got)
	}
}

// socksWithPassword accepts only user/password authentication with the given
// pair, then connects every CONNECT to target.
func socksWithPassword(t *testing.T, user, password, target string) string {
	t.Helper()
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = l.Close() })
	go func() {
		for {
			conn, err := l.Accept()
			if err != nil {
				return
			}
			go func() {
				defer conn.Close()
				r := bufio.NewReader(conn)
				head := make([]byte, 2)
				if _, err := io.ReadFull(r, head); err != nil {
					return
				}
				methods := make([]byte, head[1])
				if _, err := io.ReadFull(r, methods); err != nil || !strings.ContainsRune(string(methods), 2) {
					_, _ = conn.Write([]byte{5, 255})
					return
				}
				_, _ = conn.Write([]byte{5, 2})
				version, _ := r.ReadByte()
				ulen, _ := r.ReadByte()
				u := make([]byte, ulen)
				_, _ = io.ReadFull(r, u)
				plen, _ := r.ReadByte()
				p := make([]byte, plen)
				_, _ = io.ReadFull(r, p)
				if version != 1 || string(u) != user || string(p) != password {
					_, _ = conn.Write([]byte{1, 1})
					return
				}
				_, _ = conn.Write([]byte{1, 0})
				request := make([]byte, 4+16+2)
				if _, err := io.ReadFull(r, request); err != nil {
					return
				}
				upstream, err := net.Dial("tcp", target)
				if err != nil {
					return
				}
				defer upstream.Close()
				_, _ = conn.Write([]byte{5, 0, 0, 1, 127, 0, 0, 1, 0, 0})
				go func() { _, _ = io.Copy(upstream, r) }()
				_, _ = io.Copy(conn, upstream)
			}()
		}
	}()
	return l.Addr().String()
}

func TestYggdrasilProxyWithPassword(t *testing.T) {
	echo, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer echo.Close()
	go func() {
		for {
			conn, err := echo.Accept()
			if err != nil {
				return
			}
			go func() { defer conn.Close(); _, _ = io.Copy(conn, conn) }()
		}
	}()
	socks := socksWithPassword(t, "2pchat", "s3cret", echo.Addr().String())
	dial := func(proxy string) error {
		d := NewAdaptiveDialer("", false, 3*time.Second)
		d.SetPolicy(NetworkPolicy{AllowYggdrasil: true})
		d.SetYggdrasilConfig(YggdrasilModeProxy, proxy)
		ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		defer cancel()
		conn, err := d.DialContext(ctx, "tcp", "[200::1]:5000")
		if err != nil {
			return err
		}
		defer conn.Close()
		_ = conn.SetDeadline(time.Now().Add(3 * time.Second))
		if _, err := conn.Write([]byte("ping")); err != nil {
			return err
		}
		reply := make([]byte, 4)
		_, err = io.ReadFull(conn, reply)
		return err
	}
	if err := dial("2pchat:s3cret@" + socks); err != nil {
		t.Fatalf("with the secret: %v", err)
	}
	if err := dial("2pchat:wrong@" + socks); err == nil {
		t.Fatal("a wrong secret was let through")
	}
	if err := dial(socks); err == nil {
		t.Fatal("no secret was let through")
	}
}
