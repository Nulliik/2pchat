package main

import "C"

import (
	"io"
	"sync"
	"unsafe"

	"twopchat/core/pkg/engine"
)

type openFile interface {
	io.ReaderAt
	Size() int64
	Close()
}

// Files that a player reads or an encoder writes. A handle is never used twice, so a late read gets
// nothing instead of another file.
var (
	mediaMu   sync.RWMutex
	mediaLast int64
	mediaOpen = map[int64]openFile{}
)

const maxOpenMedia = 32

func keepMedia(m openFile) int64 {
	mediaMu.Lock()
	defer mediaMu.Unlock()
	// A player that never closed its file loses it to the newer ones.
	for handle, old := range mediaOpen {
		if len(mediaOpen) < maxOpenMedia {
			break
		}
		if handle <= mediaLast-maxOpenMedia {
			old.Close()
			delete(mediaOpen, handle)
		}
	}
	mediaLast++
	mediaOpen[mediaLast] = m
	return mediaLast
}

func dropMedia(handle int64) {
	mediaMu.Lock()
	m := mediaOpen[handle]
	delete(mediaOpen, handle)
	mediaMu.Unlock()
	if m != nil {
		m.Close()
	}
}

func media(handle int64) openFile {
	mediaMu.RLock()
	defer mediaMu.RUnlock()
	return mediaOpen[handle]
}

// EngineMediaSize returns the size of an open file, or -1.
//
//export EngineMediaSize
func EngineMediaSize(handle C.longlong) C.longlong {
	m := media(int64(handle))
	if m == nil {
		return -1
	}
	return C.longlong(m.Size())
}

// EngineMediaRead fills buffer from offset on. It returns the number of bytes,
// 0 at the end, or -1. It may be called from any thread.
//
//export EngineMediaRead
func EngineMediaRead(handle, offset C.longlong, buffer *C.uchar, size C.int) C.int {
	m := media(int64(handle))
	if m == nil || buffer == nil || size < 0 {
		return -1
	}
	n, err := m.ReadAt(unsafe.Slice((*byte)(unsafe.Pointer(buffer)), int(size)), int64(offset))
	if n == 0 && err != nil && int64(offset) < m.Size() {
		return -1
	}
	return C.int(n)
}

func draft(handle int64) *engine.Draft {
	d, _ := media(handle).(*engine.Draft)
	return d
}

// EngineMediaCreate returns the handle of an empty file in memory.
//
//export EngineMediaCreate
func EngineMediaCreate() C.longlong {
	return C.longlong(keepMedia(&engine.Draft{}))
}

// EngineMediaWrite writes to a file made by EngineMediaCreate. It returns size,
// or -1.
//
//export EngineMediaWrite
func EngineMediaWrite(handle, offset C.longlong, buffer *C.uchar, size C.int) C.int {
	d := draft(int64(handle))
	if d == nil || buffer == nil || size < 0 {
		return -1
	}
	if _, err := d.WriteAt(unsafe.Slice((*byte)(unsafe.Pointer(buffer)), int(size)), int64(offset)); err != nil {
		return -1
	}
	return size
}

// EngineMediaClose closes a file of this process. Dart uses a command.
//
//export EngineMediaClose
func EngineMediaClose(handle C.longlong) {
	dropMedia(int64(handle))
}
