package main

import "C"

import (
	"errors"
	"io"
	"strings"
	"unsafe"

	"twopchat/core/pkg/backup"
	"twopchat/core/pkg/crypto"
	"twopchat/core/pkg/engine"
	"twopchat/core/pkg/preview"
)

// The backup that is written and the one that is read. Their commands run in one
// lane, one after another.
var (
	backupOut *backup.Writer
	backupIn  *backup.Reader
)

const backupPart = 256 << 10

func startBackup(e *engine.Engine, path, password string) error {
	if backupOut != nil {
		backupOut.Abort()
		backupOut = nil
	}
	w, err := e.StartBackup(path, password)
	backupOut = w
	return err
}

func backupState(e *engine.Engine) error {
	if backupOut == nil {
		return backup.ErrBackup
	}
	return e.BackupState(backupOut)
}

func writeBackup(req engineRequest) engineResponse {
	defer crypto.Zeroize(req.Data)
	if backupOut == nil {
		return engineResponse{Error: backup.ErrBackup.Error()}
	}
	var err error
	switch req.Command {
	case "backupBegin":
		err = backupOut.Begin(req.Name)
	case "backupData":
		_, err = backupOut.Write(req.Data)
	case "backupEnd":
		err = backupOut.Close()
		backupOut = nil
	case "backupCancel":
		backupOut.Abort()
		backupOut = nil
	}
	if err != nil {
		return engineResponse{Error: errorCode(err)}
	}
	return engineResponse{}
}

func readBackup(req engineRequest) engineResponse {
	fail := func(err error) engineResponse { return engineResponse{Error: errorCode(err)} }
	if req.Command == "restoreOpen" || req.Command == "restoreClose" {
		if backupIn != nil {
			backupIn.Close()
			backupIn = nil
		}
		if req.Command == "restoreClose" {
			return engineResponse{}
		}
		in, err := backup.Open(req.Path, req.Text)
		if err != nil {
			return fail(err)
		}
		id, err := crypto.IdentityKeyPairFromSeed(in.Seed)
		if err != nil {
			in.Close()
			return fail(err)
		}
		defer id.Zeroize()
		backupIn = in
		return engineResponse{Fingerprint: id.Fingerprint()}
	}
	if backupIn == nil {
		return fail(backup.ErrBackup)
	}
	switch req.Command {
	case "restoreNext":
		// More is false after the last entry; then the backup was whole.
		name, err := backupIn.Next()
		if errors.Is(err, io.EOF) {
			return engineResponse{}
		}
		if err != nil {
			return fail(err)
		}
		return engineResponse{Meta: name, More: true}
	case "restoreRead":
		data := make([]byte, backupPart)
		n, err := io.ReadFull(backupIn, data)
		if err != nil && !errors.Is(err, io.EOF) && !errors.Is(err, io.ErrUnexpectedEOF) {
			return fail(err)
		}
		return engineResponse{Data: data[:n], More: err == nil}
	case "restoreState":
		if !strings.HasPrefix(req.Name, engine.StatePrefix) {
			return fail(backup.ErrBackup)
		}
		if err := engine.RestoreState(backupIn, req.Path, req.Name); err != nil {
			return fail(err)
		}
	case "restoreDone":
		if err := engine.MarkRestored(req.Path); err != nil {
			return fail(err)
		}
		// Elsewhere the key store of the platform takes the seed; see EngineRestoredSeed.
		if req.Profile != "" {
			if err := preview.StoreSeed(req.Profile, backupIn.Seed); err != nil {
				return fail(err)
			}
		}
	}
	return engineResponse{}
}

// EngineRestoredSeed copies the seed of the backup that is open to buffer, for the
// key store of the platform. It returns 0, or -1 if there is none. The caller
// clears buffer afterwards.
//
//export EngineRestoredSeed
func EngineRestoredSeed(buffer *C.uchar, size C.int) C.int {
	if buffer == nil || size != crypto.KeySize {
		return -1
	}
	result := make(chan C.int, 1)
	commandLanes.run(laneBackup, func() {
		if backupIn == nil {
			result <- -1
			return
		}
		copy(unsafe.Slice((*byte)(unsafe.Pointer(buffer)), int(size)), backupIn.Seed)
		result <- 0
	})
	return <-result
}
