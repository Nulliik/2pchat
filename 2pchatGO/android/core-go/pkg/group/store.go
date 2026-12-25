package group

import (
	"bufio"
	"bytes"
	"crypto/rand"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"

	"twopchat/core/pkg/crypto"
)

// A store keeps one group in a file that only grows. Every record is one Tx: it
// is there whole or not at all. Records are sealed, and each is bound to its place
// and to the one before it, so that none can be moved, left out or replaced.

var (
	// ErrDamaged: a record inside the file cannot be read. What comes before it can
	// be seen, but nothing is written any more.
	ErrDamaged = errors.New("damaged")
	ErrStore   = errors.New("store")
)

const (
	journalFile  = "journal"
	counterFile  = "counter"
	journalMagic = "2PGROUP1"
	fileIDSize   = 16
	headerSize   = len(journalMagic) + fileIDSize
	maxRecord    = 8 << 20
	recordHead   = 16 // length, number, check
)

// Task is something to send until the other side has it.
type Task struct {
	To   string // device
	Type string // TaskEvent and so on
	ID   string // event, or epoch
	// Frame is kept only for what cannot be made again.
	Frame   Fields `json:",omitempty"`
	Created int64
}

const (
	TaskEvent  = "event"
	TaskKey    = "key"
	TaskRoster = "roster"
	TaskInvite = "invite"
	TaskAnswer = "answer"
)

// Key names a task among those of its group.
func (t Task) Key() string { return t.Type + "|" + t.ID + "|" + t.To }

// Intent is what the user wanted to say before the secret of the epoch came.
type Intent struct {
	ID      string
	Kind    Kind
	Content Fields
	Target  string
	Created int64
}

// Local are choices of this device about the group.
type Local struct {
	Muted bool
	// Tor: members who are no contacts may be reached over Tor. See the plan, В1.
	Tor bool
	// Read is the last message the user saw.
	Read string
	// Wanted are messages whose attachments are to be fetched.
	Wanted []string `json:",omitempty"`
	// Hidden: the user left and the owner has not confirmed it yet.
	Hidden bool
}

// Tx is what one record changes.
type Tx struct {
	Changes []Change `json:",omitempty"`
	Add     []Task   `json:",omitempty"`
	Done    []string `json:",omitempty"` // keys of tasks
	Intent  *Intent  `json:",omitempty"`
	Said    string   `json:",omitempty"` // intent
	Local   *Local   `json:",omitempty"`
}

func (tx Tx) empty() bool {
	return len(tx.Changes) == 0 && len(tx.Add) == 0 && len(tx.Done) == 0 && tx.Intent == nil && tx.Said == "" && tx.Local == nil
}

// Store is not safe for concurrent use.
type Store struct {
	S       *State
	Tasks   map[string]Task
	Intents []Intent
	Local   Local
	// Damaged is set when the file ends in what cannot be read.
	Damaged bool

	dir    string
	key    []byte
	file   *os.File
	fileID [fileIDSize]byte
	size   int64
	next   uint64   // number of the next record
	chain  [32]byte // hash of the record before
	dead   bool

	staged     []Tx
	stagedSize int
	counter    int64 // as saved
}

// record is what a record holds: one transaction, or several at once.
type record struct {
	Tx
	Batch []Tx `json:",omitempty"`
}

// GroupDir is where a group is kept. Its name comes from no frame.
func GroupDir(root, groupID string) string {
	return filepath.Join(root, sum("2pchat-group-dir\x00"+groupID))
}

// GroupKey derives the key of a store.
func GroupKey(root []byte, groupID string) ([]byte, error) {
	return crypto.HKDFSHA256(root, nil, []byte("2pchat-group-store-v1\x00"+groupID), 32)
}

// CreateStore begins a store with a first transaction.
func CreateStore(dir string, key []byte, tx Tx) (*Store, error) {
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, ErrStore
	}
	path := filepath.Join(dir, journalFile)
	if _, err := os.Stat(path); err == nil {
		return nil, ErrStore
	}
	// Until it holds the first record the file has another name.
	tmp := path + ".new"
	st := &Store{S: newState(), Tasks: map[string]Task{}, dir: dir, key: bytes.Clone(key)}
	if _, err := rand.Read(st.fileID[:]); err != nil {
		return nil, ErrStore
	}
	var err error
	if st.file, err = os.OpenFile(tmp, os.O_RDWR|os.O_CREATE|os.O_TRUNC, 0o600); err != nil {
		return nil, ErrStore
	}
	if _, err = st.file.Write(append([]byte(journalMagic), st.fileID[:]...)); err == nil {
		st.size = int64(headerSize)
		st.chain = sha256.Sum256(st.fileID[:])
		err = st.Commit(tx)
	}
	if err != nil {
		_ = st.file.Close()
		_ = os.Remove(tmp)
		return nil, err
	}
	if err = st.rename(tmp, path); err != nil {
		st.Close()
		return nil, ErrStore
	}
	return st, nil
}

// rename moves the open file. Windows cannot do that while it is open.
func (st *Store) rename(from, to string) error {
	if err := st.file.Close(); err != nil {
		return err
	}
	if err := os.Rename(from, to); err != nil {
		return err
	}
	var err error
	st.file, err = os.OpenFile(to, os.O_RDWR, 0o600)
	return err
}

// OpenStore reads a store.
func OpenStore(dir string, key []byte) (*Store, error) {
	path := filepath.Join(dir, journalFile)
	_ = os.Remove(path + ".new")
	file, err := os.OpenFile(path, os.O_RDWR, 0o600)
	if err != nil {
		return nil, ErrStore
	}
	st := &Store{S: newState(), Tasks: map[string]Task{}, dir: dir, key: bytes.Clone(key), file: file}
	if err := st.read(); err != nil {
		st.Close()
		return nil, err
	}
	st.checkCounter()
	return st, nil
}

func (st *Store) read() error {
	info, err := st.file.Stat()
	if err != nil {
		return ErrStore
	}
	head := make([]byte, headerSize)
	if _, err := io.ReadFull(st.file, head); err != nil || string(head[:len(journalMagic)]) != journalMagic {
		return ErrDamaged
	}
	copy(st.fileID[:], head[len(journalMagic):])
	st.chain = sha256.Sum256(st.fileID[:])
	st.size = int64(headerSize)
	buffered := bufio.NewReaderSize(st.file, 1<<20)
	for {
		var lead [recordHead]byte
		if _, err := io.ReadFull(buffered, lead[:]); err == io.EOF && st.next > 0 {
			return nil
		} else if err != nil {
			return st.cut()
		}
		length := int64(binary.BigEndian.Uint32(lead[:]))
		left := info.Size() - st.size - recordHead
		if lead != st.lead(int(length), st.next) || length > maxRecord {
			return st.damage()
		}
		if length > left {
			return st.cut()
		}
		sealed := make([]byte, length)
		if _, err := io.ReadFull(buffered, sealed); err != nil {
			return ErrStore
		}
		plain, err := crypto.XChaCha20Poly1305Decrypt(st.key, sealed, st.bind())
		if err != nil {
			return st.damage()
		}
		var rec record
		err = decodeTx(plain, &rec)
		crypto.Zeroize(plain)
		for _, tx := range append(rec.Batch, rec.Tx) {
			if err == nil {
				err = st.apply(tx)
			}
		}
		if err != nil {
			return ErrDamaged
		}
		st.advance(sealed)
	}
}

// lead begins a record. Without the check a changed length would look like a
// record that was interrupted, and all after it would be cut off.
func (st *Store) lead(length int, number uint64) (out [recordHead]byte) {
	binary.BigEndian.PutUint32(out[:], uint32(length))
	binary.BigEndian.PutUint64(out[4:], number)
	check := sha256.Sum256(append(st.fileID[:], out[:12]...))
	copy(out[12:], check[:])
	return out
}

// isLead reports whether a record of this file begins here.
func (st *Store) isLead(b []byte) (number uint64, ok bool) {
	number = binary.BigEndian.Uint64(b[4:])
	return number, [recordHead]byte(b) == st.lead(int(binary.BigEndian.Uint32(b)), number)
}

// cut removes a record whose writing was interrupted: it was never confirmed.
func (st *Store) cut() error {
	if st.next == 0 {
		return ErrDamaged
	}
	if err := st.file.Truncate(st.size); err != nil {
		return ErrStore
	}
	return nil
}

// damage ends reading. If no other record follows, the last one was interrupted.
func (st *Store) damage() error {
	if st.next == 0 {
		return ErrDamaged
	}
	rest, err := io.ReadAll(io.NewSectionReader(st.file, st.size, maxRecord+2*recordHead))
	if err != nil {
		return ErrStore
	}
	follows := len(rest) > maxRecord+recordHead
	for at := 0; !follows && at+recordHead <= len(rest); at++ {
		number, ok := st.isLead(rest[at : at+recordHead])
		follows = ok && (at > 0 || number != st.next)
	}
	if !follows {
		return st.cut()
	}
	st.Damaged, st.dead = true, true
	return nil
}

// bind returns what a record is sealed with: its place and the one before it.
func (st *Store) bind() []byte {
	out := make([]byte, 0, fileIDSize+8+len(st.chain))
	out = append(out, st.fileID[:]...)
	out = binary.BigEndian.AppendUint64(out, st.next)
	return append(out, st.chain[:]...)
}

func (st *Store) advance(sealed []byte) {
	st.chain = sha256.Sum256(sealed)
	st.next++
	st.size += recordHead + int64(len(sealed))
}

// decodeTx keeps numbers in frames as they are.
func decodeTx(raw []byte, tx any) error {
	d := json.NewDecoder(bytes.NewReader(raw))
	d.UseNumber()
	return d.Decode(tx)
}

// Commit writes a transaction and then makes it. If it returns an error nothing
// was changed.
func (st *Store) Commit(tx Tx) error {
	if err := st.Flush(); err != nil {
		return err
	}
	return st.write(tx, true)
}

// Stage makes a transaction that Flush will write together with others. Nothing
// of it may be told to others before that.
func (st *Store) Stage(tx Tx) error {
	if st.dead {
		return ErrStore
	}
	if tx.empty() {
		return nil
	}
	raw, err := json.Marshal(tx)
	if err != nil {
		return ErrStore
	}
	defer crypto.Zeroize(raw)
	var again Tx
	if err := decodeTx(raw, &again); err != nil {
		return ErrStore
	}
	if err := st.apply(again); err != nil {
		st.dead = true
		return ErrStore
	}
	st.staged = append(st.staged, again)
	if st.stagedSize += len(raw); st.stagedSize > maxRecord/4 {
		return st.Flush()
	}
	return nil
}

// Flush writes what was staged. If it fails the state is ahead of the file, and
// the store cannot be used any more.
func (st *Store) Flush() error {
	if st.dead {
		return ErrStore
	}
	if len(st.staged) == 0 {
		return nil
	}
	raw, err := json.Marshal(record{Batch: st.staged})
	if err == nil {
		err = st.seal(raw, true)
	}
	st.staged, st.stagedSize = nil, 0
	if err != nil {
		st.dead = true
		return ErrStore
	}
	st.saveCounter()
	return nil
}

func (st *Store) write(tx Tx, sync bool) error {
	if st.dead {
		return ErrStore
	}
	if tx.empty() {
		return nil
	}
	raw, err := json.Marshal(tx)
	if err != nil {
		return ErrStore
	}
	// What is applied is what will be read again.
	var again Tx
	if err := decodeTx(raw, &again); err != nil {
		crypto.Zeroize(raw)
		return ErrStore
	}
	if err := st.seal(raw, sync); err != nil {
		return err
	}
	if err := st.apply(again); err != nil {
		// A record that cannot be applied must not stay.
		st.dead = true
		return ErrStore
	}
	if sync {
		st.saveCounter()
	}
	return nil
}

func (st *Store) seal(raw []byte, sync bool) error {
	sealed, err := crypto.XChaCha20Poly1305Encrypt(st.key, raw, st.bind())
	crypto.Zeroize(raw)
	if err != nil || len(sealed) > maxRecord {
		return ErrStore
	}
	return st.append(sealed, sync)
}

func (st *Store) append(sealed []byte, sync bool) error {
	lead := st.lead(len(sealed), st.next)
	record := append(lead[:], sealed...)
	_, err := st.file.WriteAt(record, st.size)
	if err == nil && sync {
		err = st.file.Sync()
	}
	if err != nil {
		// Nothing may follow half a record.
		if st.file.Truncate(st.size) != nil {
			st.dead = true
		}
		return ErrStore
	}
	st.advance(sealed)
	return nil
}

func (st *Store) apply(tx Tx) error {
	for _, c := range tx.Changes {
		if err := st.S.Apply(c); err != nil {
			return err
		}
	}
	for _, t := range tx.Add {
		if _, ok := st.Tasks[t.Key()]; !ok {
			st.Tasks[t.Key()] = t
		}
	}
	for _, k := range tx.Done {
		delete(st.Tasks, k)
	}
	if tx.Intent != nil {
		st.Intents = append(st.Intents, *tx.Intent)
	}
	for i, in := range st.Intents {
		if tx.Said != "" && in.ID == tx.Said {
			st.Intents = append(st.Intents[:i:i], st.Intents[i+1:]...)
			break
		}
	}
	if tx.Local != nil {
		st.Local = *tx.Local
	}
	return nil
}

// The counter of this device is written a second time. Were the end of the file
// lost, places that others know would be filled anew with other events.
func (st *Store) saveCounter() {
	if st.counter == st.S.NextOwn {
		return
	}
	st.counter = st.S.NextOwn
	raw := binary.BigEndian.AppendUint64(nil, uint64(st.S.NextOwn))
	sealed, err := crypto.XChaCha20Poly1305Encrypt(st.key, raw, append([]byte(counterFile), st.S.ID...))
	if err == nil {
		_ = replaceFile(filepath.Join(st.dir, counterFile), sealed)
	}
}

func (st *Store) checkCounter() {
	sealed, err := os.ReadFile(filepath.Join(st.dir, counterFile))
	if err != nil {
		return
	}
	raw, err := crypto.XChaCha20Poly1305Decrypt(st.key, sealed, append([]byte(counterFile), st.S.ID...))
	if err != nil || len(raw) != 8 {
		return
	}
	if n := int64(binary.BigEndian.Uint64(raw)); n > st.S.NextOwn {
		st.S.NextOwn = n + 1
		st.S.LastOwn = sum("lost\x00" + st.S.ID)
	}
}

// SkipOwn leaves out the next n numbers of this device's events, for a store that
// may be older than what others have of it.
func (st *Store) SkipOwn(n int64) error {
	if st.dead || n < 1 {
		return ErrStore
	}
	st.S.NextOwn += n
	st.S.LastOwn = sum("lost\x00" + st.S.ID)
	raw := binary.BigEndian.AppendUint64(nil, uint64(st.S.NextOwn))
	sealed, err := crypto.XChaCha20Poly1305Encrypt(st.key, raw, append([]byte(counterFile), st.S.ID...))
	if err == nil {
		err = replaceFile(filepath.Join(st.dir, counterFile), sealed)
	}
	if err != nil {
		return ErrStore
	}
	st.counter = st.S.NextOwn
	return nil
}

func replaceFile(path string, data []byte) error {
	tmp, err := os.CreateTemp(filepath.Dir(path), ".new-*")
	if err != nil {
		return err
	}
	_, err = tmp.Write(data)
	if err == nil {
		err = tmp.Sync()
	}
	if closeErr := tmp.Close(); err == nil {
		err = closeErr
	}
	if err == nil {
		err = os.Rename(tmp.Name(), path)
	}
	if err != nil {
		_ = os.Remove(tmp.Name())
	}
	return err
}

// Forget clears the messages and the secrets of past epochs, also from the disk.
// The chain of control events and the counter stay.
func (st *Store) Forget() error {
	if err := st.Commit(Tx{Changes: []Change{{Forget: &ForgetText{}}}}); err != nil {
		return err
	}
	return st.compact()
}

// Leave keeps only what is needed should this device come back.
func (st *Store) Leave() error {
	tx := Tx{Changes: []Change{{Left: true}}, Local: &Local{}}
	for k := range st.Tasks {
		tx.Done = append(tx.Done, k)
	}
	if err := st.Commit(tx); err != nil {
		return err
	}
	for len(st.Intents) > 0 {
		if err := st.Commit(Tx{Said: st.Intents[0].ID}); err != nil {
			return err
		}
	}
	return st.compact()
}

// compact writes the file anew without what was cleared.
func (st *Store) compact() error {
	if err := st.Flush(); err != nil {
		return err
	}
	path := filepath.Join(st.dir, journalFile)
	tmp := path + ".new"
	fresh := &Store{S: newState(), Tasks: map[string]Task{}, dir: st.dir, key: st.key}
	if _, err := rand.Read(fresh.fileID[:]); err != nil {
		return ErrStore
	}
	var err error
	if fresh.file, err = os.OpenFile(tmp, os.O_RDWR|os.O_CREATE|os.O_TRUNC, 0o600); err != nil {
		return ErrStore
	}
	_, err = fresh.file.Write(append([]byte(journalMagic), fresh.fileID[:]...))
	fresh.size, fresh.chain = int64(headerSize), sha256.Sum256(fresh.fileID[:])
	if err == nil {
		err = fresh.write(Tx{Changes: []Change{{Restore: st.S.snapshot()}}, Local: &st.Local}, false)
	}
	for changes := range st.S.contents() {
		if err == nil {
			err = fresh.write(Tx{Changes: changes}, false)
		}
	}
	for _, t := range st.Tasks {
		if err == nil {
			err = fresh.write(Tx{Add: []Task{t}}, false)
		}
	}
	for _, in := range st.Intents {
		if err == nil {
			err = fresh.write(Tx{Intent: &in}, false)
		}
	}
	if err == nil {
		err = fresh.file.Sync()
	}
	if closeErr := fresh.file.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		_ = os.Remove(tmp)
		return ErrStore
	}
	if err := st.file.Close(); err != nil {
		st.dead = true
		return ErrStore
	}
	if err = os.Rename(tmp, path); err == nil {
		st.file, err = os.OpenFile(path, os.O_RDWR, 0o600)
	}
	if err != nil {
		// The old file is still there.
		st.dead = true
		return ErrStore
	}
	st.S, st.Tasks, st.Intents, st.Local = fresh.S, fresh.Tasks, fresh.Intents, fresh.Local
	st.fileID, st.size, st.next, st.chain = fresh.fileID, fresh.size, fresh.next, fresh.chain
	return nil
}

// Close ends the use of the store.
func (st *Store) Close() {
	st.dead = true
	if st.file != nil {
		_ = st.file.Close()
	}
	crypto.Zeroize(st.key)
	for _, k := range st.S.Keys {
		crypto.Zeroize(k.Secret)
	}
}

// GroupDirs returns the directories of all groups.
func GroupDirs(root string) []string {
	items, err := os.ReadDir(root)
	if err != nil {
		return nil
	}
	var out []string
	for _, item := range items {
		name := item.Name()
		if _, err := hex.DecodeString(name); err == nil && len(name) == 2*sha256.Size && item.IsDir() {
			out = append(out, filepath.Join(root, name))
		}
	}
	return out
}
