package main

import "C"

import (
	"encoding/json"
	"strconv"
	"sync"
	"time"
	"unsafe"
)

// Commands of one lane run in order; lanes do not wait for each other. A
// command may wait for a peer for minutes, and must hold up nobody else.
const (
	laneState  = "state" // quick changes, whose order matters
	laneDisk   = "disk"
	laneGroups = "groups"
	laneBackup = "backup"
	laneFree   = "" // in no order
)

// laneOf names the lane of a command.
func laneOf(req *engineRequest) string {
	switch req.Command {
	case "send", "control", "typing", "verification", "stickerAsk":
		return "peer:" + req.Peer
	case "fileSend", "fileAccept", "attachment", "wallpaperSend":
		return "files:" + req.Peer
	case "connect", "findTrackers", "findDht", "findAddress", "stopFind", "stopRoute",
		"traffic", "mediaOpen", "mediaOpenOneTime", "mediaClose", "fileRefuse", "fileCancel", "portMapping", "attempts", "filePreview",
		"linkPreview", "updateCheck", "speechDownload", "speechProgress", "speechCancel", "updateDownload", "updateProgress", "updateCancel":
		return laneFree
	case "encodePicture", "animationStart", "animationFrame", "animationEnd", "muxVoice", "hashCode",
		"filePrepare", "filePrepareData", "filePrepareDraft", "fileForward", "fileRead", "fileReadOneTime", "fileExport", "fileDelete", "filePreviewSet",
		"stickerRead", "stickerStore", "stickerPrepare", "stickerImport", "stickerExport",
		"updateUnpack":
		return laneDisk
	case "backupStart", "backupState", "backupBegin", "backupData", "backupEnd", "backupCancel",
		"restoreOpen", "restoreNext", "restoreRead", "restoreState", "restoreDone", "restoreClose":
		return laneBackup
	case "groups", "groupsOpen", "groupCreate", "groupAccept", "groupDecline":
		return laneGroups
	case "group", "groupPosts", "groupPostsAround", "groupSearch", "groupLog", "groupPicture":
		return "group:" + req.Group
	case "groupFileRead", "groupFileExport":
		return laneDisk
	case "groupFileOpen":
		return laneFree
	case "groupDo":
		if req.Do.Do == "media" {
			return laneDisk
		}
		return "group:" + req.Group
	}
	return laneState
}

type lanes struct {
	mu   sync.Mutex
	work map[string][]func() // present while the lane runs
}

func (l *lanes) run(name string, work func()) {
	if name == laneFree {
		go work()
		return
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	if queue, running := l.work[name]; running {
		l.work[name] = append(queue, work)
		return
	}
	if l.work == nil {
		l.work = map[string][]func(){}
	}
	l.work[name] = nil
	go func() {
		for {
			work()
			l.mu.Lock()
			queue := l.work[name]
			if len(queue) == 0 {
				delete(l.work, name)
				l.mu.Unlock()
				return
			}
			work, l.work[name] = queue[0], queue[1:]
			l.mu.Unlock()
		}
	}()
}

// client collects the replies to one isolate's commands.
type client struct {
	mu      sync.Mutex
	replies []string
	wake    chan struct{}
	closed  bool
}

var (
	commandLanes lanes
	clientsMu    sync.Mutex
	clientLast   int64
	clients      = map[int64]*client{}
)

func clientOf(id int64) *client {
	clientsMu.Lock()
	defer clientsMu.Unlock()
	return clients[id]
}

func (c *client) reply(text string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.closed {
		return
	}
	c.replies = append(c.replies, text)
	select {
	case c.wake <- struct{}{}:
	default:
	}
}

func (c *client) take(timeout time.Duration) (string, bool) {
	timer := time.NewTimer(timeout)
	defer timer.Stop()
	for {
		c.mu.Lock()
		if len(c.replies) > 0 {
			text := c.replies[0]
			c.replies = c.replies[1:]
			c.mu.Unlock()
			return text, true
		}
		closed := c.closed
		c.mu.Unlock()
		if closed {
			return "", false
		}
		select {
		case <-c.wake:
		case <-timer.C:
			return "", true
		}
	}
}

func (c *client) close() {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.closed, c.replies = true, nil
	select {
	case c.wake <- struct{}{}:
	default:
	}
}

// EngineClient returns a client for EngineSubmit and EngineReplies.
//
//export EngineClient
func EngineClient() C.longlong {
	clientsMu.Lock()
	defer clientsMu.Unlock()
	clientLast++
	clients[clientLast] = &client{wake: make(chan struct{}, 1)}
	return C.longlong(clientLast)
}

// EngineClientClose forgets a client; replies on their way are dropped.
//
//export EngineClientClose
func EngineClientClose(id C.longlong) {
	clientsMu.Lock()
	c := clients[int64(id)]
	delete(clients, int64(id))
	clientsMu.Unlock()
	if c != nil {
		c.close()
	}
}

// EngineSubmit starts a command and returns at once; its reply comes from
// EngineReplies as "number\n" and JSON. It returns 0, or -1 for no client.
//
//export EngineSubmit
func EngineSubmit(id, number C.longlong, data *C.char, size C.int) C.int {
	c := clientOf(int64(id))
	if c == nil {
		return -1
	}
	answer := func(out engineResponse) {
		encoded, _ := json.Marshal(out)
		c.reply(strconv.FormatInt(int64(number), 10) + "\n" + string(encoded))
	}
	var req engineRequest
	if data == nil || size <= 0 || size > maxEngineRequest ||
		json.Unmarshal(C.GoBytes(unsafe.Pointer(data), size), &req) != nil {
		answer(engineResponse{Error: "request"})
		return 0
	}
	commandLanes.run(laneOf(&req), func() { answer(engineDispatch(req)) })
	return 0
}

// EngineReplies waits for the next reply. It returns nil once the client is
// closed, and an empty text after timeoutMs. Free the result with PreviewFree.
//
//export EngineReplies
func EngineReplies(id C.longlong, timeoutMs C.int) *C.char {
	c := clientOf(int64(id))
	if c == nil {
		return nil
	}
	text, open := c.take(time.Duration(max(0, min(int(timeoutMs), 30000))) * time.Millisecond)
	if !open {
		return nil
	}
	return C.CString(text)
}
