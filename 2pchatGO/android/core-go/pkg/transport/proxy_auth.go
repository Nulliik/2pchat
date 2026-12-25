package transport

import (
	"strings"

	"golang.org/x/net/proxy"
)

// A loopback proxy of this application asks for a secret: other programs on
// the device reach loopback ports too, and must not use the user's Yggdrasil
// address. Its address is then "user:secret@127.0.0.1:port".

// SplitProxyAuth separates the credentials from a proxy address. The
// address comes back alone, and auth is nil when there are none or they are
// malformed, as SOCKS5 user/password authentication (RFC 1929) limits them.
func SplitProxyAuth(address string) (string, *proxy.Auth) {
	at := strings.LastIndexByte(address, '@')
	if at < 0 {
		return address, nil
	}
	user, password, ok := strings.Cut(address[:at], ":")
	host := address[at+1:]
	if !ok || user == "" || password == "" || len(user) > 255 || len(password) > 255 {
		return host, nil
	}
	return host, &proxy.Auth{User: user, Password: password}
}

// RedactProxy is a proxy address fit for an error message: without its secret.
func RedactProxy(address string) string {
	host, auth := SplitProxyAuth(address)
	if auth == nil && host == address {
		return address
	}
	return "…@" + host
}
