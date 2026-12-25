package transport

import (
	"context"
	"encoding/binary"
	"net"
	"strings"
	"testing"
	"time"
)

func TestBuildSSDPDiscoverPacket(t *testing.T) {
	pkt := BuildSSDPDiscoverPacket()
	str := string(pkt)

	if !strings.Contains(str, "M-SEARCH * HTTP/1.1") {
		t.Errorf("Missing M-SEARCH line")
	}
	if !strings.Contains(str, "urn:schemas-upnp-org:device:InternetGatewayDevice:1") {
		t.Errorf("Missing IGD URN")
	}
}

func TestBuildAddPortMappingSOAP(t *testing.T) {
	soap := BuildAddPortMappingSOAP("urn:schemas-upnp-org:service:WANIPConnection:1", "192.168.1.100", 50001, "2PChat Relay", 3600)

	if !strings.Contains(soap, "<NewExternalPort>50001</NewExternalPort>") {
		t.Errorf("Missing NewExternalPort in SOAP")
	}
	if !strings.Contains(soap, "<NewInternalClient>192.168.1.100</NewInternalClient>") {
		t.Errorf("Missing NewInternalClient in SOAP")
	}
	if !strings.Contains(soap, "<NewProtocol>TCP</NewProtocol>") {
		t.Errorf("Missing NewProtocol in SOAP")
	}
}

func TestBuildDeletePortMappingSOAP(t *testing.T) {
	soap := BuildDeletePortMappingSOAP("urn:schemas-upnp-org:service:WANIPConnection:1", 50001)

	if !strings.Contains(soap, "<u:DeletePortMapping") {
		t.Errorf("Missing DeletePortMapping element in SOAP")
	}
	if !strings.Contains(soap, "<NewExternalPort>50001</NewExternalPort>") {
		t.Errorf("Missing NewExternalPort in SOAP")
	}
}

func TestBuildNATPMPPacket(t *testing.T) {
	pkt := BuildNATPMPPacket(50001, 50001, 3600)
	if len(pkt) != 12 {
		t.Fatalf("Expected 12 bytes, got %d", len(pkt))
	}
	if pkt[0] != 0 || pkt[1] != 2 {
		t.Errorf("Invalid version/opcode: %d/%d", pkt[0], pkt[1])
	}
}

func TestUPnPTorBlockedGuard(t *testing.T) {
	mapper := NewUPnPMapper(true)
	err := mapper.DiscoverAndMapPort(context.Background(), 50001)
	if err != ErrUPnPTorBlocked {
		t.Errorf("Expected ErrUPnPTorBlocked when Tor enabled, got %v", err)
	}
}

func TestUPnPDeviceNamesOnlyItself(t *testing.T) {
	router := net.ParseIP("192.168.7.1")
	for text, want := range map[string]bool{
		"http://192.168.7.1:5000/desc.xml":  true,
		"http://192.168.7.2:5000/desc.xml":  false,
		"http://127.0.0.1:8080/admin":       false,
		"https://192.168.7.1/desc.xml":      false,
		"http://router.example/desc.xml":    false,
		"http://user@192.168.7.1/desc.xml":  false,
		"file:///etc/passwd":                false,
		"http://[::ffff:192.168.7.1]/desc":  true,
		"http://192.168.7.1.evil.example/x": false,
		"":                                  false,
	} {
		if got := deviceURL(text, router); got != want {
			t.Errorf("%q: %v", text, got)
		}
	}
	if deviceURL("http://8.8.8.8/desc.xml", net.ParseIP("8.8.8.8")) {
		t.Error("a router outside the local network")
	}
}

func TestSubnetGateways(t *testing.T) {
	for _, c := range []struct {
		cidr string
		want []string
	}{
		{"192.168.31.20/24", []string{"192.168.31.1", "192.168.31.254"}},
		{"10.1.2.3/16", []string{"10.1.0.1", "10.1.255.254"}},
		{"192.168.0.1/24", []string{"192.168.0.254"}},
		{"203.0.113.5/24", nil},
		{"10.0.0.5/8", nil},
	} {
		ip, n, err := net.ParseCIDR(c.cidr)
		if err != nil {
			t.Fatal(err)
		}
		n.IP = ip
		var got []string
		for _, gw := range subnetGateways(n) {
			got = append(got, gw.String())
		}
		if strings.Join(got, ",") != strings.Join(c.want, ",") {
			t.Fatalf("%s: %v", c.cidr, got)
		}
	}
}

// A NAT-PMP gateway answers the mapping and its public address.
func TestNATPMPRequestAndExternalIP(t *testing.T) {
	conn, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	go func() {
		buf := make([]byte, 64)
		for {
			n, from, err := conn.ReadFromUDP(buf)
			if err != nil {
				return
			}
			var resp []byte
			switch {
			case n == 2 && buf[1] == 0:
				resp = []byte{0, 128, 0, 0, 0, 0, 0, 1, 198, 51, 100, 9}
			case n == 12 && buf[1] == 2:
				resp = make([]byte, 16)
				resp[1] = 130
				copy(resp[8:10], buf[4:6])
				binary.BigEndian.PutUint16(resp[10:12], 40001)
				binary.BigEndian.PutUint32(resp[12:16], 3600)
			default:
				continue
			}
			_, _ = conn.WriteToUDP(resp, from)
		}
	}()
	gw := conn.LocalAddr().String()
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	resp, err := natPMPRequest(ctx, gw, BuildNATPMPPacket(50001, 50001, 3600), 16)
	if err != nil || resp[1] != 130 || binary.BigEndian.Uint16(resp[10:12]) != 40001 {
		t.Fatal(resp, err)
	}
	if ip := natPMPExternalIP(ctx, gw); ip != "198.51.100.9" {
		t.Fatal(ip)
	}
}
