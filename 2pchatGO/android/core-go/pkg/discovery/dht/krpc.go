// Package dht implements the Mainline DHT client used for contact discovery.
package dht

import (
	"context"
	"crypto/rand"
	"net"
	"net/netip"
	"time"

	"github.com/trim21/go-bencode"
)

const maxDatagram = 2048

type nodeID [20]byte

type arguments struct {
	ID       string `bencode:"id"`
	InfoHash string `bencode:"info_hash"`
	Port     int    `bencode:"port,omitempty"`
	Token    string `bencode:"token,omitempty"`
}

type queryMessage struct {
	Args        arguments `bencode:"a"`
	Method      string    `bencode:"q"`
	Passive     int       `bencode:"ro"`
	Transaction string    `bencode:"t"`
	Type        string    `bencode:"y"`
}

type responseMessage struct {
	Response    reply  `bencode:"r"`
	Transaction string `bencode:"t"`
	Type        string `bencode:"y"`
}

type reply struct {
	ID     string   `bencode:"id"`
	Nodes  string   `bencode:"nodes,omitempty"`
	Token  string   `bencode:"token,omitempty"`
	Values []string `bencode:"values,omitempty"`
}

func query(ctx context.Context, endpoint netip.AddrPort, method string, args arguments) (reply, bool) {
	ctx, cancel := context.WithTimeout(ctx, time.Second)
	defer cancel()
	var transaction [4]byte
	if _, err := rand.Read(transaction[:]); err != nil {
		return reply{}, false
	}
	request, err := bencode.Marshal(queryMessage{
		Args: args, Method: method, Passive: 1, Transaction: string(transaction[:]), Type: "q",
	})
	if err != nil {
		return reply{}, false
	}
	conn, err := (&net.Dialer{}).DialContext(ctx, "udp4", endpoint.String())
	if err != nil {
		return reply{}, false
	}
	defer conn.Close()
	stop := context.AfterFunc(ctx, func() { _ = conn.Close() })
	defer stop()
	deadline, _ := ctx.Deadline()
	_ = conn.SetDeadline(deadline)
	if _, err := conn.Write(request); err != nil {
		return reply{}, false
	}
	return readReply(conn, string(transaction[:]))
}

func readReply(conn net.Conn, transaction string) (reply, bool) {
	var datagram [maxDatagram + 1]byte
	for range 3 {
		n, err := conn.Read(datagram[:])
		if err != nil {
			break
		}
		if n > maxDatagram {
			continue
		}
		var message responseMessage
		if bencode.Unmarshal(datagram[:n], &message) == nil && message.Transaction == transaction &&
			message.Type == "r" && len(message.Response.ID) == len(nodeID{}) {
			return message.Response, true
		}
	}
	return reply{}, false
}
