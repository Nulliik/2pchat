package main

import (
	"bufio"
	"bytes"
	"crypto/ed25519"
	"crypto/rand"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"net"
	"net/netip"
	"net/url"
	"os"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/yggdrasil-network/yggdrasil-go/src/config"
	"github.com/yggdrasil-network/yggdrasil-go/src/core"
	"github.com/yggdrasil-network/yggdrasil-go/src/ipv6rwc"
	"golang.zx2c4.com/wireguard/tun"
	"golang.zx2c4.com/wireguard/tun/netstack"
)

const packetMTU = 1280

// routeInfo tells the application where the node is. The proxy and the relay
// carry the secret of this run: "user:secret@host:port" and "token@host:port".
type routeInfo struct {
	Endpoint string `json:"endpoint"`
	Proxy    string `json:"proxy"`
	UDPRelay string `json:"udpRelay,omitempty"`
}

func main() {
	port := flag.Int("port", 0, "loopback port of the 2PChat listener")
	rawPeers := flag.String("peer", "", "tcp:// or tls:// Yggdrasil peers, separated by commas")
	keyed := flag.Bool("key-stdin", false, "read a hex private key from the first line of stdin")
	proxy := flag.String("proxy", "", "SOCKS5 proxy that the peers are reached through")
	flag.Parse()
	peers, err := parsePeers(*rawPeers)
	if err == nil && *proxy != "" {
		for i := range peers {
			if peers[i], err = throughProxy(peers[i], *proxy); err != nil {
				break
			}
		}
	}
	if err != nil || *port < 1 || *port > 65535 || flag.NArg() != 0 {
		fmt.Fprintln(os.Stderr, "invalidConfiguration")
		os.Exit(2)
	}
	var key ed25519.PrivateKey
	stdin := bufio.NewReaderSize(os.Stdin, 256)
	if *keyed {
		if key, err = readKey(stdin); err != nil {
			fmt.Fprintln(os.Stderr, "invalidKey")
			os.Exit(2)
		}
	}
	if err := run(uint16(*port), peers, key, stdin); err != nil {
		fmt.Fprintln(os.Stderr, "meshFailed")
		os.Exit(1)
	}
}

const maxPeers = 16

func parsePeers(raw string) (peers []*url.URL, err error) {
	if raw == "" {
		return nil, nil
	}
	parts := strings.Split(raw, ",")
	if len(parts) > maxPeers {
		return nil, errors.New("too many peers")
	}
	for _, part := range parts {
		peer, err := parsePeer(part)
		if err != nil {
			return nil, err
		}
		peers = append(peers, peer)
	}
	return peers, nil
}

// throughProxy makes a peer be dialed by a SOCKS5 proxy, which also resolves
// its name.
func throughProxy(peer *url.URL, proxy string) (*url.URL, error) {
	host, port, err := net.SplitHostPort(proxy)
	if number, portErr := strconv.ParseUint(port, 10, 16); err != nil || portErr != nil || host == "" || number == 0 {
		return nil, errors.New("invalid proxy")
	}
	out := &url.URL{Scheme: "socks", Host: proxy, Path: "/" + peer.Host, RawQuery: peer.RawQuery}
	if peer.Scheme == "tls" {
		out.Scheme = "sockstls"
		// Otherwise the name of the proxy would be asked for.
		if net.ParseIP(peer.Hostname()) == nil {
			query := out.Query()
			query.Set("sni", peer.Hostname())
			out.RawQuery = query.Encode()
		}
	}
	return out, nil
}

// peerKey pins the key of a peer.
var peerKey = regexp.MustCompile("^key=[0-9a-f]{64}$")

func parsePeer(raw string) (*url.URL, error) {
	peer, err := url.Parse(raw)
	if err != nil || len(raw) > 320 || peer.Scheme != "tcp" && peer.Scheme != "tls" ||
		peer.Hostname() == "" || peer.User != nil || peer.Path != "" || peer.ForceQuery ||
		peer.RawQuery != "" && !peerKey.MatchString(peer.RawQuery) || peer.Fragment != "" {
		return nil, errors.New("invalid bootstrap peer")
	}
	port, err := strconv.ParseUint(peer.Port(), 10, 16)
	if err != nil || port == 0 {
		return nil, errors.New("invalid bootstrap port")
	}
	return peer, nil
}

// readKey reads one hex line. The public half must belong to the seed, so a
// damaged key never yields an address nobody can verify.
func readKey(in *bufio.Reader) (ed25519.PrivateKey, error) {
	line, err := in.ReadSlice('\n')
	if err != nil {
		return nil, errors.New("missing key")
	}
	defer clear(line)
	line = line[:len(line)-1]
	if n := len(line); n > 0 && line[n-1] == '\r' {
		line = line[:n-1]
	}
	key := make(ed25519.PrivateKey, ed25519.PrivateKeySize)
	if len(line) != hex.EncodedLen(len(key)) {
		return nil, errors.New("invalid key size")
	}
	if _, err := hex.Decode(key, line); err != nil ||
		!key.Equal(ed25519.NewKeyFromSeed(key.Seed())) {
		return nil, errors.New("invalid key")
	}
	return key, nil
}

// The process owns a single userspace node and exits when its parent closes stdin.
// Without a key the mesh identity is ephemeral and ends with the process.
func run(port uint16, peers []*url.URL, key ed25519.PrivateKey, stdin io.Reader) error {
	configuration := config.GenerateConfig()
	if key != nil {
		configuration.PrivateKey = config.KeyBytes(key)
		if err := configuration.GenerateSelfSignedCertificate(); err != nil {
			return err
		}
	}
	node, err := core.New(configuration.Certificate, nil, core.NodeInfoPrivacy(true))
	if err != nil {
		return err
	}
	// No listener for other nodes: on loopback any program could peer with it.
	for _, peer := range peers {
		if err := node.AddPeer(peer, ""); err != nil {
			return err
		}
	}
	address, ok := netip.AddrFromSlice(node.Address())
	if !ok || !meshRange.Contains(address) {
		return errors.New("invalid mesh address")
	}
	packets := ipv6rwc.NewReadWriteCloser(node)
	packets.SetMTU(packetMTU)
	device, stack, err := netstack.CreateNetTUN([]netip.Addr{address}, nil, packetMTU)
	if err != nil {
		return err
	}
	if err := tuneStack(stack); err != nil {
		return err
	}
	meshAddress := netip.AddrPortFrom(address, port)
	incoming, err := stack.ListenTCPAddrPort(meshAddress)
	if err != nil {
		return err
	}
	socks, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return err
	}
	token := make([]byte, tokenSize)
	if _, err := rand.Read(token); err != nil {
		return err
	}
	secret := hex.EncodeToString(token)
	var udpRelay string
	if udp, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)}); err == nil {
		defer udp.Close()
		udpRelay = secret + "@" + udp.LocalAddr().String()
		go func() {
			_ = serveUDPRelay(udp, token, func(target netip.AddrPort) (net.Conn, error) {
				return stack.DialUDPAddrPort(netip.AddrPortFrom(address, 0), target)
			})
		}()
	}

	done := make(chan error, 5)
	go func() {
		_, _ = io.Copy(io.Discard, stdin)
		done <- nil
	}()
	go func() { done <- readPackets(packets, device, port) }()
	go func() { done <- writePackets(packets, device) }()
	go func() { done <- serve(socks, func(conn net.Conn) { serveSocks(conn, stack, secret) }) }()
	go func() {
		dialer := net.Dialer{Timeout: 3 * time.Second}
		target := net.JoinHostPort("127.0.0.1", strconv.Itoa(int(port)))
		done <- serve(incoming, func(conn net.Conn) {
			if local, err := dialer.Dial("tcp4", target); err == nil {
				relay(conn, local)
			}
		})
	}()
	if err := json.NewEncoder(os.Stdout).Encode(routeInfo{
		Endpoint: meshAddress.String(), Proxy: socksUser + ":" + secret + "@" + socks.Addr().String(), UDPRelay: udpRelay,
	}); err != nil {
		return err
	}
	go reportLinks(os.Stdout, func() (up int) {
		for _, peer := range node.GetPeers() {
			if peer.Up {
				up++
			}
		}
		return up
	}, time.Second)
	return <-done
}

// reportLinks writes to how many nodes this one is connected, when that changes. A
// node without any reaches nobody, although it runs.
func reportLinks(out io.Writer, links func() int, every time.Duration) {
	last := -1
	for {
		if now := links(); now != last {
			last = now
			if _, err := fmt.Fprintf(out, "{\"links\":%d}\n", now); err != nil {
				return
			}
		}
		time.Sleep(every)
	}
}

func readPackets(packets io.Reader, device tun.Device, port uint16) error {
	buffer := make([]byte, packetMTU)
	for {
		n, err := packets.Read(buffer)
		if err != nil {
			return err
		}
		if wanted(buffer[:n], port) {
			if _, err := device.Write([][]byte{buffer[:n]}, 0); err != nil {
				return err
			}
		}
	}
}

// wanted leaves out connections to other ports: everyone on the mesh may knock
// there, and the stack would answer each of them.
func wanted(packet []byte, port uint16) bool {
	const header, tcp, syn, ack = 40, 6, 2, 16
	if len(packet) < header || packet[0]>>4 != 6 {
		return false
	}
	if packet[6] != tcp {
		return true
	}
	if len(packet) < header+20 {
		return false
	}
	return packet[header+13]&(syn|ack) != syn || binary.BigEndian.Uint16(packet[header+2:]) == port
}

// maxQueued packets wait to leave; more are dropped, as on any network.
const maxQueued = 1024

// writePackets never makes the stack wait for the node. A write to the node may
// wait until received packets are taken, and taking one may make the stack send
// an answer: the two would wait for each other for ever.
func writePackets(packets io.Writer, device tun.Device) error {
	queue := make(chan []byte, maxQueued)
	defer close(queue)
	go func() {
		for packet := range queue {
			// An address outside the mesh is refused; that concerns the packet only.
			_, _ = packets.Write(packet)
		}
	}()
	buffer := [][]byte{make([]byte, packetMTU)}
	sizes := make([]int, 1)
	for {
		n, err := device.Read(buffer, sizes, 0)
		if err != nil {
			return err
		}
		if n == 0 {
			continue
		}
		select {
		case queue <- bytes.Clone(buffer[0][:sizes[0]]):
		default:
		}
	}
}
