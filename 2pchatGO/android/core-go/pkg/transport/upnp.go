package transport

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"
)

const (
	ssdpMulticastAddr = "239.255.255.250:1900"
	ssdpDiscoverMsg   = "M-SEARCH * HTTP/1.1\r\n" +
		"HOST: 239.255.255.250:1900\r\n" +
		"MAN: \"ssdp:discover\"\r\n" +
		"MX: 2\r\n" +
		"ST: urn:schemas-upnp-org:device:InternetGatewayDevice:1\r\n\r\n"

	upnpURNIPConnection  = "urn:schemas-upnp-org:service:WANIPConnection:1"
	upnpURNPPPConnection = "urn:schemas-upnp-org:service:WANPPPConnection:1"
)

var (
	ErrUPnPTorBlocked    = errors.New("UPnP discovery is disabled when Tor mode is active")
	ErrUPnPNoGateway     = errors.New("no UPnP InternetGatewayDevice found on local network")
	ErrUPnPMappingFailed = errors.New("UPnP port mapping request failed")
)

// UPnPMapper manages automatic UPnP IGD port mappings.
type UPnPMapper struct {
	mu          sync.Mutex
	controlURL  string
	serviceType string
	externalIP  string
	mappedPort  int
	localPort   int // internal port; NAT-PMP may give another external one
	localIP     string
	gateway     string // NAT-PMP gateway, host:port
	stopRenewCh chan struct{}
	torEnabled  bool
	active      bool
}

// NewUPnPMapper creates a new UPnP manager instance.
func NewUPnPMapper(torEnabled bool) *UPnPMapper {
	return &UPnPMapper{
		torEnabled:  torEnabled,
		stopRenewCh: make(chan struct{}),
	}
}

// BuildSSDPDiscoverPacket returns the raw SSDP discovery payload.
func BuildSSDPDiscoverPacket() []byte {
	return []byte(ssdpDiscoverMsg)
}

// BuildAddPortMappingSOAP creates the SOAP envelope for AddPortMapping.
func BuildAddPortMappingSOAP(serviceType, localIP string, port int, desc string, leaseSeconds int) string {
	return fmt.Sprintf(`<?xml version="1.0"?>
<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
  <s:Body>
    <u:AddPortMapping xmlns:u="%s">
      <NewRemoteHost></NewRemoteHost>
      <NewExternalPort>%d</NewExternalPort>
      <NewProtocol>TCP</NewProtocol>
      <NewInternalPort>%d</NewInternalPort>
      <NewInternalClient>%s</NewInternalClient>
      <NewEnabled>1</NewEnabled>
      <NewPortMappingDescription>%s</NewPortMappingDescription>
      <NewLeaseDuration>%d</NewLeaseDuration>
    </u:AddPortMapping>
  </s:Body>
</s:Envelope>`, serviceType, port, port, localIP, desc, leaseSeconds)
}

// BuildDeletePortMappingSOAP creates the SOAP envelope for DeletePortMapping.
func BuildDeletePortMappingSOAP(serviceType string, port int) string {
	return fmt.Sprintf(`<?xml version="1.0"?>
<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
  <s:Body>
    <u:DeletePortMapping xmlns:u="%s">
      <NewRemoteHost></NewRemoteHost>
      <NewExternalPort>%d</NewExternalPort>
      <NewProtocol>TCP</NewProtocol>
    </u:DeletePortMapping>
  </s:Body>
</s:Envelope>`, serviceType, port)
}

// DiscoverAndMapPort attempts SSDP discovery and forwards the given TCP port.
func (u *UPnPMapper) DiscoverAndMapPort(ctx context.Context, port int) error {
	u.mu.Lock()
	defer u.mu.Unlock()

	if u.torEnabled {
		return ErrUPnPTorBlocked
	}

	loc, err := discoverSSDPLocation(ctx)
	if err != nil {
		// Fallback to NAT-PMP on the gateway
		return u.tryNATPMP(ctx, port)
	}

	controlURL, sType, err := parseRootDeviceXML(ctx, loc)
	if err != nil {
		return err
	}

	localIP, err := getOutboundLocalIP(controlURL)
	if err != nil {
		return err
	}

	// Request Port Mapping via SOAP
	soapReq := BuildAddPortMappingSOAP(sType, localIP, port, "2PChat P2P Relay", 3600)
	req, err := http.NewRequestWithContext(ctx, "POST", controlURL, strings.NewReader(soapReq))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "text/xml; charset=\"utf-8\"")
	req.Header.Set("SOAPAction", fmt.Sprintf("\"%s#AddPortMapping\"", sType))

	client := &http.Client{Timeout: 5 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		return fmt.Errorf("SOAP AddPortMapping error: %w", err)
	}
	defer resp.Body.Close()

	answer, _ := io.ReadAll(io.LimitReader(resp.Body, maxUPnPBody))
	if resp.StatusCode >= 400 || !ParsePortMappingResponse(answer) {
		return fmt.Errorf("%w: status %d", ErrUPnPMappingFailed, resp.StatusCode)
	}

	u.stopRenewLocked()
	u.controlURL = controlURL
	u.serviceType = sType
	u.mappedPort = port
	u.localPort = port
	u.localIP = localIP
	u.gateway = ""
	u.active = true

	// Query External IP
	u.externalIP = u.queryExternalIP(ctx)

	// Start periodic renewal with fresh channel
	u.stopRenewCh = make(chan struct{})
	go u.renewLoop()

	return nil
}

func (u *UPnPMapper) queryExternalIP(ctx context.Context) string {
	if u.controlURL == "" || u.serviceType == "" {
		return ""
	}
	soapReq := fmt.Sprintf(`<?xml version="1.0"?>
<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
  <s:Body>
    <u:GetExternalIPAddress xmlns:u="%s"/>
  </s:Body>
</s:Envelope>`, u.serviceType)

	req, err := http.NewRequestWithContext(ctx, "POST", u.controlURL, strings.NewReader(soapReq))
	if err != nil {
		return ""
	}
	req.Header.Set("Content-Type", "text/xml; charset=\"utf-8\"")
	req.Header.Set("SOAPAction", fmt.Sprintf("\"%s#GetExternalIPAddress\"", u.serviceType))

	client := &http.Client{Timeout: 4 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		return ""
	}
	defer resp.Body.Close()

	body, _ := io.ReadAll(io.LimitReader(resp.Body, maxUPnPBody))
	// Parse <NewExternalIPAddress>x.x.x.x</NewExternalIPAddress>
	startTag := "<NewExternalIPAddress>"
	endTag := "</NewExternalIPAddress>"
	sIdx := strings.Index(string(body), startTag)
	eIdx := strings.Index(string(body), endTag)
	if sIdx != -1 && eIdx != -1 && eIdx > sIdx+len(startTag) {
		return string(body[sIdx+len(startTag) : eIdx])
	}
	return ""
}

// stopRenewLocked ends the renewal of an earlier mapping, so that mapping
// again does not leave one loop behind for every call.
func (u *UPnPMapper) stopRenewLocked() {
	select {
	case <-u.stopRenewCh:
	default:
		close(u.stopRenewCh)
	}
}

// Unmap cleans up active port mappings.
func (u *UPnPMapper) Unmap() {
	u.mu.Lock()
	defer u.mu.Unlock()

	if !u.active {
		return
	}
	u.stopRenewLocked()
	if u.serviceType == natPMPService {
		if u.gateway != "" {
			_, _ = natPMPRequest(context.Background(), u.gateway, BuildNATPMPPacket(u.localPort, 0, 0), 16)
		}
		u.active = false
		return
	}
	if u.controlURL == "" {
		u.active = false
		return
	}

	soapReq := BuildDeletePortMappingSOAP(u.serviceType, u.mappedPort)
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()

	req, err := http.NewRequestWithContext(ctx, "POST", u.controlURL, strings.NewReader(soapReq))
	if err == nil {
		req.Header.Set("Content-Type", "text/xml; charset=\"utf-8\"")
		req.Header.Set("SOAPAction", fmt.Sprintf("\"%s#DeletePortMapping\"", u.serviceType))
		client := &http.Client{Timeout: 3 * time.Second}
		_, _ = client.Do(req)
	}

	u.active = false
}

func (u *UPnPMapper) renewLoop() {
	ticker := time.NewTicker(30 * time.Minute)
	defer ticker.Stop()

	for {
		select {
		case <-u.stopRenewCh:
			return
		case <-ticker.C:
			u.mu.Lock()
			if !u.active {
				u.mu.Unlock()
				return
			}
			soapReq := BuildAddPortMappingSOAP(u.serviceType, u.localIP, u.mappedPort, "2PChat P2P Relay", 3600)
			ctrl := u.controlURL
			sType := u.serviceType
			u.mu.Unlock()

			ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			req, err := http.NewRequestWithContext(ctx, "POST", ctrl, strings.NewReader(soapReq))
			if err == nil {
				req.Header.Set("Content-Type", "text/xml; charset=\"utf-8\"")
				req.Header.Set("SOAPAction", fmt.Sprintf("\"%s#AddPortMapping\"", sType))
				client := &http.Client{Timeout: 5 * time.Second}
				_, _ = client.Do(req)
			}
			cancel()
		}
	}
}

// GetStatus returns current UPnP diagnostics.
func (u *UPnPMapper) GetStatus() (mapped bool, extIP string, port int, service string) {
	u.mu.Lock()
	defer u.mu.Unlock()
	return u.active, u.externalIP, u.mappedPort, u.serviceType
}

func discoverSSDPLocation(ctx context.Context) (string, error) {
	rAddr, err := net.ResolveUDPAddr("udp4", ssdpMulticastAddr)
	if err != nil {
		return "", err
	}

	conn, err := net.ListenUDP("udp4", nil)
	if err != nil {
		return "", err
	}
	defer conn.Close()

	if _, err := conn.WriteToUDP(BuildSSDPDiscoverPacket(), rAddr); err != nil {
		return "", err
	}

	buf := make([]byte, 2048)
	_ = conn.SetReadDeadline(time.Now().Add(2500 * time.Millisecond))

	for {
		select {
		case <-ctx.Done():
			return "", ctx.Err()
		default:
		}

		n, from, err := conn.ReadFromUDP(buf)
		if err != nil {
			return "", ErrUPnPNoGateway
		}

		respStr := string(buf[:n])
		lines := strings.Split(respStr, "\r\n")
		for _, l := range lines {
			lower := strings.ToLower(l)
			if strings.HasPrefix(lower, "location:") {
				loc := strings.TrimSpace(l[9:])
				if deviceURL(loc, from.IP) {
					return loc, nil
				}
			}
		}
	}
}

// maxUPnPBody bounds what a device on the local network may answer.
const maxUPnPBody = 256 << 10

// deviceURL reports whether a device names itself. Anything on the local network
// answers a search, and must not make this one request other addresses.
func deviceURL(text string, device net.IP) bool {
	u, err := url.Parse(text)
	if err != nil || u.Scheme != "http" || u.User != nil || len(text) > 512 {
		return false
	}
	ip := net.ParseIP(u.Hostname())
	return ip != nil && ip.Equal(device) && (ip.IsPrivate() || ip.IsLinkLocalUnicast() || ip.IsLoopback())
}

func parseRootDeviceXML(ctx context.Context, locationURL string) (controlURL, serviceType string, err error) {
	client := &http.Client{Timeout: 4 * time.Second}
	req, err := http.NewRequestWithContext(ctx, "GET", locationURL, nil)
	if err != nil {
		return "", "", err
	}

	resp, err := client.Do(req)
	if err != nil {
		return "", "", err
	}
	defer resp.Body.Close()

	body, err := io.ReadAll(io.LimitReader(resp.Body, maxUPnPBody))
	if err != nil {
		return "", "", err
	}

	// Parse XML to locate WANIPConnection or WANPPPConnection service
	type Service struct {
		ServiceType string `xml:"serviceType"`
		ControlURL  string `xml:"controlURL"`
	}
	type Device struct {
		XMLName     xml.Name  `xml:"root"`
		ServiceList []Service `xml:"device>serviceList>service"`
	}

	var root Device
	decoder := xml.NewDecoder(bytes.NewReader(body))
	_ = decoder.Decode(&root)

	// Direct text fallback search
	for _, target := range []string{upnpURNIPConnection, upnpURNPPPConnection} {
		if strings.Contains(string(body), target) {
			sIdx := strings.Index(string(body), target)
			sub := string(body[sIdx:])
			cIdx := strings.Index(sub, "<controlURL>")
			ceIdx := strings.Index(sub, "</controlURL>")
			if cIdx != -1 && ceIdx != -1 && ceIdx > cIdx+12 {
				relURL := sub[cIdx+12 : ceIdx]
				parsedLoc, err := url.Parse(locationURL)
				if err != nil {
					return "", "", err
				}
				parsedCtrl, err := url.Parse(relURL)
				if err != nil {
					return "", "", err
				}
				control := parsedLoc.ResolveReference(parsedCtrl)
				if control.Hostname() != parsedLoc.Hostname() {
					return "", "", errors.New("the device names another one")
				}
				return control.String(), target, nil
			}
		}
	}

	return "", "", errors.New("no compatible WAN IP/PPP connection service found in device XML")
}

const (
	natPMPService = "NAT-PMP"
	natPMPPort    = "5351"
	natPMPLease   = 3600
)

// natPMPFallbacks are tried after the gateways guessed from this device's own
// networks.
var natPMPFallbacks = []string{"192.168.1.1", "192.168.0.1", "10.0.0.1"}

// NAT-PMP (RFC 6886) fallback
func (u *UPnPMapper) tryNATPMP(ctx context.Context, port int) error {
	for _, host := range natPMPGateways() {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		gw := net.JoinHostPort(host, natPMPPort)
		resp, err := natPMPRequest(ctx, gw, BuildNATPMPPacket(port, port, natPMPLease), 16)
		if err != nil || resp[1] != 130 || binary.BigEndian.Uint16(resp[2:4]) != 0 ||
			int(binary.BigEndian.Uint16(resp[8:10])) != port {
			continue
		}
		extPort := int(binary.BigEndian.Uint16(resp[10:12]))
		if extPort == 0 {
			continue
		}
		u.stopRenewLocked()
		u.controlURL = ""
		u.gateway = gw
		u.mappedPort = extPort
		u.localPort = port
		u.localIP = ""
		u.serviceType = natPMPService
		u.externalIP = natPMPExternalIP(ctx, gw)
		u.active = true
		return nil
	}
	return ErrUPnPNoGateway
}

// natPMPExternalIP asks the gateway for its public address (opcode 0).
func natPMPExternalIP(ctx context.Context, gw string) string {
	resp, err := natPMPRequest(ctx, gw, []byte{0, 0}, 12)
	if err != nil || resp[1] != 128 || binary.BigEndian.Uint16(resp[2:4]) != 0 {
		return ""
	}
	return net.IP(resp[8:12]).String()
}

// natPMPRequest sends one request and reads an answer of at least size bytes
// from the gateway itself.
func natPMPRequest(ctx context.Context, gw string, req []byte, size int) ([]byte, error) {
	rAddr, err := net.ResolveUDPAddr("udp4", gw)
	if err != nil {
		return nil, err
	}
	conn, err := net.DialUDP("udp4", nil, rAddr)
	if err != nil {
		return nil, err
	}
	defer conn.Close()
	deadline := time.Now().Add(800 * time.Millisecond)
	if d, ok := ctx.Deadline(); ok && d.Before(deadline) {
		deadline = d
	}
	_ = conn.SetDeadline(deadline)
	if _, err := conn.Write(req); err != nil {
		return nil, err
	}
	resp := make([]byte, 16)
	n, err := conn.Read(resp)
	if err != nil {
		return nil, err
	}
	if n < size || resp[0] != 0 {
		return nil, ErrUPnPMappingFailed
	}
	return resp[:n], nil
}

// natPMPGateways guesses the gateway from each private IPv4 network of this
// device: the first and the last address of it, as routers usually take.
// Go has no portable way to read the default route.
func natPMPGateways() []string {
	var hosts []string
	seen := map[string]bool{}
	add := func(ip net.IP) {
		if s := ip.String(); !seen[s] {
			seen[s] = true
			hosts = append(hosts, s)
		}
	}
	addrs, _ := net.InterfaceAddrs()
	for _, a := range addrs {
		n, ok := a.(*net.IPNet)
		if !ok {
			continue
		}
		for _, gw := range subnetGateways(n) {
			add(gw)
		}
	}
	for _, h := range natPMPFallbacks {
		add(net.ParseIP(h))
	}
	return hosts
}

// subnetGateways returns the usual router addresses of a private IPv4 network
// that is not the address itself.
func subnetGateways(n *net.IPNet) []net.IP {
	ip := n.IP.To4()
	if ip == nil || !ip.IsPrivate() {
		return nil
	}
	ones, bits := n.Mask.Size()
	if bits != 32 || ones < 16 || ones > 30 {
		return nil
	}
	base := binary.BigEndian.Uint32(ip) & binary.BigEndian.Uint32(net.IP(n.Mask).To4())
	size := uint32(1) << (32 - ones)
	var out []net.IP
	for _, v := range []uint32{base + 1, base + size - 2} {
		gw := make(net.IP, 4)
		binary.BigEndian.PutUint32(gw, v)
		if !gw.Equal(ip) {
			out = append(out, gw)
		}
	}
	return out
}

// getOutboundLocalIP returns the address that this device has on the network of
// the router; with a VPN the default route is another one. Nothing is sent.
func getOutboundLocalIP(controlURL string) (string, error) {
	u, err := url.Parse(controlURL)
	if err != nil {
		return "", err
	}
	conn, err := net.Dial("udp", net.JoinHostPort(u.Hostname(), "9"))
	if err != nil {
		return "", err
	}
	defer conn.Close()
	localAddr := conn.LocalAddr().(*net.UDPAddr)
	return localAddr.IP.String(), nil
}

// ParsePortMappingResponse parses the status code from an XML SOAP response.
func ParsePortMappingResponse(body []byte) bool {
	return !strings.Contains(string(body), "errorCode") && !strings.Contains(string(body), "Fault")
}

// BuildNATPMPPacket creates an RFC 6886 UDP request packet.
func BuildNATPMPPacket(internalPort, externalPort, lifetimeSec int) []byte {
	packet := make([]byte, 12)
	packet[0] = 0 // Version
	packet[1] = 2 // Opcode: TCP
	binary.BigEndian.PutUint16(packet[4:6], uint16(internalPort))
	binary.BigEndian.PutUint16(packet[6:8], uint16(externalPort))
	binary.BigEndian.PutUint32(packet[8:12], uint32(lifetimeSec))
	return packet
}
