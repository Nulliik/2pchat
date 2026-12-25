package engine

import (
	"math/rand/v2"
	"os"
	"path/filepath"
	"strings"

	"twopchat/core/pkg/backup"
	"twopchat/core/pkg/crypto"
	"twopchat/core/pkg/group"
)

// StatePrefix begins the names of the entries that hold files of the engine.
const StatePrefix = "state/"

// restoredFile marks a state that came from a backup, until the groups are opened.
const restoredFile = "engine-restored"

// inBackup reports whether a file of the state belongs in a backup: the files of
// messages, the groups, and what was sent and learned. The ports are of this device.
func inBackup(name string) bool {
	last := name[strings.LastIndex(name, "/")+1:]
	if strings.HasPrefix(last, ".") || strings.HasSuffix(last, ".new") || strings.HasSuffix(last, ".tmp") {
		return false
	}
	switch name {
	case signingFile, signingBefore, profilesFile:
		return true
	}
	return strings.HasPrefix(name, "files/") || strings.HasPrefix(name, groupsDir+"/")
}

// StartBackup begins a backup of this profile at path, with the identity.
func (e *Engine) StartBackup(path, password string) (*backup.Writer, error) {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.closed {
		return nil, ErrClosed
	}
	// Not of the exchange key, whose bits are adjusted.
	seed := e.identity.Signing.Seed()
	defer crypto.Zeroize(seed)
	return backup.Create(path, password, seed)
}

// BackupState adds the files of the engine. The engine may go on: files of messages
// do not change, and a journal of a group may end in half a record.
func (e *Engine) BackupState(w *backup.Writer) error {
	if e.cfg.StateDir == "" {
		return nil
	}
	return w.AddTree(StatePrefix, e.cfg.StateDir, inBackup)
}

// RestoreState writes an entry with StatePrefix below stateDir.
func RestoreState(r *backup.Reader, stateDir, name string) error {
	name = strings.TrimPrefix(name, StatePrefix)
	if !inBackup(name) {
		return backup.ErrBackup
	}
	return r.Extract(stateDir, name)
}

// MarkRestored is called when all of a backup was restored to stateDir.
func MarkRestored(stateDir string) error {
	return os.WriteFile(filepath.Join(stateDir, restoredFile), nil, 0o600)
}

// afterRestore leaves out some numbers of own events. The profile may have written
// to groups after the backup was made, and others refuse a second event with a
// number they know. How many are left out differs from one restore to another.
func (g *groups) afterRestore(st *group.Store) error {
	return st.SkipOwn(512 + rand.Int64N(1024))
}
