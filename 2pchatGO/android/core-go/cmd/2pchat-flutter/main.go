package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"encoding/json"
	"errors"
	"sync"
	"unsafe"

	"twopchat/core/pkg/crypto"
	"twopchat/core/pkg/preview"
)

type request struct {
	Command   string                    `json:"command"`
	Route     preview.Route             `json:"route"`
	Peer      string                    `json:"peer"`
	Endpoint  string                    `json:"endpoint"`
	Board     string                    `json:"board"`
	Tracker   string                    `json:"tracker"`
	Trackers  []string                  `json:"trackers"`
	SearchID  uint64                    `json:"searchId"`
	Bootstrap string                    `json:"bootstrap"`
	Name      string                    `json:"name"`
	Code      string                    `json:"code"`
	Proxy     string                    `json:"proxy"`
	UDPRelay  string                    `json:"udpRelay"`
	Text      string                    `json:"text"`
	ID        string                    `json:"id"`
	Receipt   bool                      `json:"receipt"`
	Scope     string                    `json:"scope"`
	Data      []byte                    `json:"data"`
	File      preview.AttachmentCommand `json:"file"`
	PID       uint32                    `json:"pid"`
	Token     uint64                    `json:"token"`
	Profile   string                    `json:"profile"`
}

type response struct {
	Error          string                  `json:"error,omitempty"`
	ID             string                  `json:"id,omitempty"`
	Fingerprint    string                  `json:"fingerprint,omitempty"`
	Port           int                     `json:"port,omitempty"`
	Status         *preview.Status         `json:"status,omitempty"`
	Token          uint64                  `json:"token,omitempty"`
	Data           []byte                  `json:"data,omitempty"`
	Peers          []string                `json:"peers,omitempty"`
	TrackerResults *preview.TrackerResults `json:"trackerResults,omitempty"`
	DHTResults     *preview.DHTResults     `json:"dhtResults,omitempty"`
}

// One preview workspace per process. Start/stop are serialized independently
// of operations on a live node, which may be cancelled by stop.
var (
	lifecycle    sync.Mutex
	nodeMu       sync.RWMutex
	current      *preview.Node
	currentToken uint64
)

func dispatch(req request) response {
	switch req.Command {
	case "open", "close":
		return replaceNode(req, nil)
	case "historySeal", "historyOpen":
		defer crypto.Zeroize(req.Data)
		data, err := preview.ProtectHistory(req.Command == "historySeal", req.Scope, req.Data)
		if err != nil {
			return response{Error: "history"}
		}
		return response{Data: data}
	}
	nodeMu.RLock()
	n, token := current, currentToken
	nodeMu.RUnlock()
	if n == nil || token != req.Token {
		return response{Error: "offline"}
	}
	var err error
	switch req.Command {
	case "pin":
		err = n.Pin(req.Peer)
	case "dial":
		err = n.Dial(req.Endpoint, req.Proxy)
	case "startPresence":
		err = n.StartPresence(req.Board, req.Endpoint, req.Proxy)
	case "stopPresence":
		n.StopPresence()
	case "findTracker":
		peers, err := n.FindTracker(req.Tracker, req.Name, req.Code, req.Endpoint, req.Proxy)
		if err != nil {
			return response{Error: err.Error()}
		}
		return response{Peers: peers}
	case "findTrackers":
		result, err := n.FindTrackers(req.Trackers, req.Name, req.Code, req.Endpoint,
			preview.TrackerProxies{TCP: req.Proxy, UDP: req.UDPRelay}, req.SearchID)
		if err != nil {
			return response{Error: err.Error()}
		}
		return response{TrackerResults: &result}
	case "findDht":
		result, err := n.FindDHT(req.Bootstrap, req.Name, req.Code, req.Endpoint, req.SearchID)
		if err != nil {
			return response{Error: err.Error()}
		}
		return response{DHTResults: &result}
	case "stopTracker":
		n.StopTracker(req.SearchID)
	case "send":
		err = n.Send(req.Text)
	case "deliver":
		err = n.SendDelivery(preview.DeliveryEvent{ID: req.ID, Text: req.Text, Receipt: req.Receipt})
	case "attachment":
		defer crypto.Zeroize(req.File.Data)
		id, data, fileErr := n.Attachment(req.File)
		if fileErr != nil {
			return response{Error: fileErr.Error()}
		}
		return response{ID: id, Data: data}
	case "superviseTor":
		err = n.SuperviseTor(req.PID)
	case "poll":
		status := n.Poll()
		return response{Status: &status}
	default:
		return response{Error: "request"}
	}
	if err != nil {
		return response{Error: err.Error()}
	}
	return response{}
}

func replaceNode(req request, seed []byte) response {
	lifecycle.Lock()
	defer lifecycle.Unlock()
	nodeMu.Lock()
	if req.Command == "close" && req.Token != currentToken {
		nodeMu.Unlock()
		return response{}
	}
	old := current
	current = nil
	nodeMu.Unlock()
	if old != nil {
		old.Close()
	}
	if req.Command == "close" {
		return response{}
	}
	var n *preview.Node
	var err error
	switch {
	case seed != nil:
		n, err = preview.OpenWithSeed(req.Route, seed)
	case req.Profile != "":
		n, err = preview.OpenStoredProfile(req.Route, req.Profile)
	default:
		n, err = preview.Open(req.Route)
	}
	if errors.Is(err, preview.ErrProfile) {
		return response{Error: "profile"}
	}
	if err != nil {
		return response{Error: "open"}
	}
	nodeMu.Lock()
	current = n
	currentToken++
	token := currentToken
	nodeMu.Unlock()
	return response{Fingerprint: n.Fingerprint, Port: n.Port, Token: token}
}

//export PreviewCall
func PreviewCall(data *C.char, size C.int) *C.char {
	out := response{Error: "request"}
	if data != nil && size > 0 && size <= 120000 {
		var req request
		if json.Unmarshal(C.GoBytes(unsafe.Pointer(data), size), &req) == nil {
			out = dispatch(req)
		}
	}
	return encodeResponse(out)
}

func encodeResponse(out response) *C.char {
	defer crypto.Zeroize(out.Data)
	encoded, _ := json.Marshal(out)
	return C.CString(string(encoded))
}

//export PreviewFree
func PreviewFree(data *C.char) { C.free(unsafe.Pointer(data)) }

func main() {}
