// Command engine-bot runs the engine of the Flutter client without a window, for
// tests: the other side of a conversation or of a group. It reads a command per
// line and writes replies and events, one JSON object per line.
//
// It is a test tool. Its identity lies unsealed in the folder it is given.
package main

import (
	"bufio"
	"context"
	"crypto/rand"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"time"

	"twopchat/core/pkg/engine"
	"twopchat/core/pkg/group"
)

type request struct {
	N        int                  `json:"n"`
	Cmd      string               `json:"cmd"`
	Contacts []engine.Contact     `json:"contacts"`
	Peer     string               `json:"peer"`
	Route    engine.Route         `json:"route"`
	Endpoint string               `json:"endpoint"`
	Group    string               `json:"group"`
	ID       string               `json:"id"`
	Title    string               `json:"title"`
	Name     string               `json:"name"`
	Path     string               `json:"path"`
	Index    int                  `json:"index"`
	Tor      bool                 `json:"tor"`
	People   []engine.GroupPerson `json:"people"`
	Do       engine.GroupCommand  `json:"do"`
}

func key(dir, name string) ([]byte, error) {
	file := filepath.Join(dir, name)
	if b, err := os.ReadFile(file); err == nil && len(b) == 32 {
		return b, nil
	}
	b := make([]byte, 32)
	if _, err := rand.Read(b); err != nil {
		return nil, err
	}
	return b, os.WriteFile(file, b, 0o600)
}

func run() error {
	if len(os.Args) < 2 {
		return fmt.Errorf("usage: engine-bot <folder>")
	}
	dir := os.Args[1]
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	seed, err := key(dir, "bot-seed")
	if err != nil {
		return err
	}
	root, err := key(dir, "bot-groups")
	if err != nil {
		return err
	}
	e, err := engine.Open(seed, engine.Config{StateDir: dir})
	if err != nil {
		return err
	}
	defer e.Close()
	if err := e.OpenGroups(root); err != nil {
		return err
	}
	port, err := e.StartRoute(engine.Direct, "")
	if err != nil {
		return err
	}
	var mu sync.Mutex
	out := json.NewEncoder(os.Stdout)
	say := func(v any) {
		mu.Lock()
		defer mu.Unlock()
		_ = out.Encode(v)
	}
	say(map[string]any{"fingerprint": e.Fingerprint, "port": port})
	go func() {
		for cursor := uint64(0); ; {
			for _, event := range e.Wait(context.Background(), cursor, time.Minute, 0) {
				cursor = event.Seq
				say(map[string]any{"event": event})
			}
		}
	}()
	in := bufio.NewScanner(os.Stdin)
	in.Buffer(nil, 8<<20)
	for in.Scan() {
		var req request
		if err := json.Unmarshal(in.Bytes(), &req); err != nil {
			say(map[string]any{"error": err.Error()})
			continue
		}
		result, err := handle(e, req)
		reply := map[string]any{"n": req.N, "result": result}
		if err != nil {
			reply["error"] = err.Error()
		}
		say(reply)
	}
	return in.Err()
}

func handle(e *engine.Engine, req request) (any, error) {
	switch req.Cmd {
	case "contacts":
		return nil, e.SetContacts(req.Contacts)
	case "pair":
		return nil, e.AllowPairing(req.Peer)
	case "route":
		port, err := e.StartRoute(req.Route, req.Endpoint)
		return port, err
	case "connect":
		ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
		defer cancel()
		return nil, e.Connect(ctx, req.Peer, req.Route, req.Endpoint)
	case "peers":
		peers, _ := e.Snapshot()
		return peers, nil
	case "groups":
		return e.GroupList(), nil
	case "group":
		return e.GroupInfo(req.Group)
	case "posts":
		posts, _, err := e.GroupMessages(req.Group, "", 100)
		return posts, err
	case "log":
		return e.GroupLog(req.Group)
	case "create":
		return e.GroupCreate(req.Title, req.Name, group.Info{}, req.Tor, req.People)
	case "accept":
		return e.GroupAccept(req.ID, req.Name, req.Tor)
	case "decline":
		return nil, e.GroupDecline(req.ID, req.Name)
	case "do":
		return e.GroupDo(req.Group, req.Do)
	case "export":
		return nil, e.ExportGroupFile(req.Group, req.ID, req.Index, req.Path)
	case "local":
		return nil, e.SetLocalEndpoints([]string{req.Endpoint})
	}
	return nil, fmt.Errorf("unknown command %q", req.Cmd)
}

func main() {
	if err := run(); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
