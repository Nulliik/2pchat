package engine

import (
	"bufio"
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"twopchat/core/pkg/crypto"
	"twopchat/core/pkg/preview"
	"twopchat/core/pkg/session"
	"twopchat/core/pkg/transport"
)

// Files use the file_meta and file_chunk frames of the Kotlin client. A file is
// encrypted once into a local store; the same records go over the wire and are
// kept by the receiver, so nothing is stored in the clear and no nonce is ever
// used for two contents. The key is part of the metadata, which the application
// keeps sealed.
//
// Between Flutter clients the metadata asks for consent: no chunk is sent until
// the receiver answers with file_accept, which also names the chunks it has.
// The Kotlin client knows neither, so its files are stored up to maxFileSize
// when they come from a saved contact.
const (
	typeFileAccept = "file_accept"
	typeFileCancel = "file_cancel"

	// maxFileSize is the Kotlin client's limit.
	maxFileSize    = 100 << 20
	maxInbound     = 4 // unfinished files per peer
	maxPushes      = 2 // files that go to a peer at once
	maxFileMeta    = 8192
	maxCaption     = 1000 // runes
	maxAlbum       = 100
	fileReportStep = 300 * time.Millisecond
	maskSaveEvery  = 16
	fileDirIn      = "in"
	fileDirOut     = "out"
)

// File events. State is "in" or "out".
const (
	KindFileOffer    = "fileOffer"    // ID, Text: metadata, State: "consent" or "auto"
	KindFileProgress = "fileProgress" // ID, State, Done, Total
	KindFileDone     = "fileDone"     // ID, State
	KindFileWanted   = "fileWanted"   // ID: the peer accepts a file that is not offered now
	KindFileEnded    = "fileEnded"    // ID, State: cancelled by the peer or failed
)

var ErrFile = errors.New("file")

type inboundFile struct {
	peer     string
	id       string
	meta     fileRef
	file     *os.File
	mask     *transport.TransferBitmask
	unsaved  int
	reported time.Time
	checking bool
}

type outboundFile struct {
	peer    string
	meta    fileRef
	session *session.Session
	cancel  context.CancelFunc
	running bool
}

type fileTable struct {
	// mu guards the maps and the open stores; never taken while e.mu is held.
	mu  sync.Mutex
	in  map[string]*inboundFile  // by inboundKey
	out map[string]*outboundFile // by message ID
	// slots limits the files that go to each peer at once: more would only
	// delay every chunk beyond its deadline.
	slots map[string]chan struct{}
}

func parseFile(raw string) (*transport.FileMetadata, error) {
	if len(raw) > maxFileMeta {
		return nil, ErrFile
	}
	meta, err := transport.DecodeMetadataJSON([]byte(raw))
	if err != nil || meta.FileSize < 1 || meta.FileSize > maxFileSize || meta.ChunkSize != transport.DefaultChunkSize ||
		meta.ChunkFormat != transport.FileChunkFormatV2 || !validID(meta.MessageID) {
		return nil, ErrFile
	}
	meta.FileName = safeFileName(meta.FileName)
	meta.Caption = profileText(meta.Caption, maxCaption, true)
	meta.Emoji = profileText(meta.Emoji, maxStickerEmoji, false)
	album := Album{meta.AlbumID, -1, meta.AlbumCount}
	if meta.AlbumIndex != nil {
		album.Index = *meta.AlbumIndex
	}
	if !album.valid() {
		meta.AlbumID, meta.AlbumIndex, meta.AlbumCount = "", nil, 0
	}
	return meta, nil
}

// FileLabel is what a file message says besides its content.
type FileLabel struct {
	Name    string
	Caption string
	Emoji   string // of a sticker
	Album   Album
	OneTime bool
}

// Album names the files that belong together.
type Album struct {
	ID    string `json:"id"`
	Index int    `json:"index"`
	Count int    `json:"count"`
}

func (a Album) valid() bool {
	return validID(a.ID) && a.Count >= 2 && a.Count <= maxAlbum && a.Index >= 0 && a.Index < a.Count
}

// safeFileName keeps the last path element and replaces a name that no
// platform would accept. It is only ever shown or suggested in a save dialog.
func safeFileName(name string) string {
	name = strings.TrimSpace(filepath.Base(strings.ReplaceAll(name, "\\", "/")))
	if !preview.ValidFileName(name) {
		return "file"
	}
	return name
}

func encodeFile(meta *transport.FileMetadata) (string, error) {
	raw, err := meta.EncodeMetadataJSON()
	return string(raw), err
}

// StoredFile names one file of the store. The sender chooses a file's ID, so a
// received file is also bound to its peer and message: a peer can never name a
// store of another peer, of another message, or of a file sent from here.
type StoredFile struct {
	Peer     string
	Outgoing bool
	Meta     string
}

type fileRef struct {
	*transport.FileMetadata
	name string
}

func refOf(f StoredFile) (fileRef, error) {
	meta, err := parseFile(f.Meta)
	if err != nil || !validFingerprint(f.Peer) {
		return fileRef{}, ErrFile
	}
	return newRef(meta, f.Peer, f.Outgoing), nil
}

func newRef(meta *transport.FileMetadata, peer string, outgoing bool) fileRef {
	if outgoing {
		return fileRef{meta, "out-" + hex.EncodeToString(meta.FileID)}
	}
	sum := sha256.Sum256([]byte(peer + "|" + meta.MessageID + "|" + hex.EncodeToString(meta.FileID)))
	return fileRef{meta, "in-" + hex.EncodeToString(sum[:16])}
}

func (e *Engine) filePath(ref fileRef, suffix string) string {
	return filepath.Join(e.cfg.StateDir, "files", ref.name+suffix)
}

// inboundKey finds the transfer a chunk of peer belongs to.
func inboundKey(peer string, fileID []byte) string { return peer + "|" + hex.EncodeToString(fileID) }

// Record idx is the nonce, the ciphertext and the tag of one chunk.
const recordOverhead = crypto.SecretBoxNonceSize + crypto.SecretBoxOverhead

func recordAt(meta fileRef, idx int) (offset int64, size int) {
	size = meta.ChunkSize
	if idx == meta.NumChunks-1 {
		size = int(meta.FileSize - int64(idx)*int64(meta.ChunkSize))
	}
	return int64(idx) * int64(meta.ChunkSize+recordOverhead), size + recordOverhead
}

func chunkNonce(meta fileRef, idx int) []byte {
	nonce := make([]byte, crypto.SecretBoxNonceSize)
	copy(nonce, meta.FileNoncePrefix)
	binary.BigEndian.PutUint64(nonce[transport.FileNoncePrefixSize:], uint64(idx))
	return nonce
}

func openRecord(meta fileRef, idx int, record []byte) ([]byte, error) {
	if _, size := recordAt(meta, idx); len(record) != size ||
		!bytes.Equal(record[:crypto.SecretBoxNonceSize], chunkNonce(meta, idx)) {
		return nil, ErrFile
	}
	return crypto.SecretBoxDecrypt(meta.FileKey, record)
}

// PrepareFile encrypts src into the store under a new key and returns the
// metadata for message id. src is not used afterwards.
func (e *Engine) PrepareFile(src, name, id string) (string, error) {
	return e.PrepareLabeledFile(src, FileLabel{Name: name}, id)
}

// PrepareLabeledFile is PrepareFile with a caption.
func (e *Engine) PrepareLabeledFile(src string, label FileLabel, id string) (string, error) {
	if e.cfg.StateDir == "" || !validID(id) {
		return "", ErrFile
	}
	in, err := os.Open(src)
	if err != nil {
		return "", ErrFile
	}
	defer func() { _ = in.Close() }()
	info, err := in.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Size() < 1 || info.Size() > maxFileSize {
		return "", ErrFile
	}
	return e.sealFile(in, info.Size(), label, id)
}

// ForwardFile prepares a copy of a complete stored file for another contact,
// with a key of its own. The content is never written in the clear.
func (e *Engine) ForwardFile(f StoredFile, name, id string) (string, error) {
	ref, err := refOf(f)
	if err != nil || ref.OneTime {
		return "", ErrFile
	}
	if e.cfg.StateDir == "" || !validID(id) {
		return "", ErrFile
	}
	pr, pw := io.Pipe()
	done := make(chan struct{})
	go func() {
		defer close(done)
		_ = pw.CloseWithError(e.decryptFile(ref, pw))
	}()
	raw, err := e.sealFile(pr, ref.FileSize, FileLabel{Name: name, Caption: ref.Caption, Emoji: ref.Emoji, OneTime: ref.OneTime}, id)
	_ = pr.Close()
	<-done
	if err == nil {
		if preview, loadErr := e.loadPreview(ref); loadErr == nil {
			if copied, refErr := outgoingRef(raw); refErr == nil {
				_ = e.storePreview(copied, preview)
			}
		}
	}
	return raw, err
}

// sealFile encrypts a file to send. in must end after exactly size bytes.
func (e *Engine) sealFile(in io.Reader, size int64, label FileLabel, id string) (string, error) {
	content, size, err := sendable(in, size)
	if err != nil {
		return "", ErrFile
	}
	meta := &transport.FileMetadata{
		Type: string(session.TypeFileMeta), ID: id, MessageID: id,
		FileID: make([]byte, transport.FileIDSize), FileKey: make([]byte, crypto.SecretBoxKeySize),
		FileNoncePrefix: make([]byte, transport.FileNoncePrefixSize),
		Caption:         profileText(label.Caption, maxCaption, true),
		Emoji:           profileText(label.Emoji, maxStickerEmoji, false),
		FileSize:        size, FileName: safeFileName(label.Name), ChunkSize: transport.DefaultChunkSize,
		ChunkFormat: transport.FileChunkFormatV2, AckWindow: transport.DefaultFileChunkAckWindow, Timestamp: time.Now().Unix(),
	}
	if label.Album.valid() {
		meta.AlbumID, meta.AlbumIndex, meta.AlbumCount = label.Album.ID, &label.Album.Index, label.Album.Count
	}
	meta.OneTime = label.OneTime
	meta.NumChunks = int((meta.FileSize + int64(meta.ChunkSize) - 1) / int64(meta.ChunkSize))
	for _, secret := range [][]byte{meta.FileID, meta.FileKey, meta.FileNoncePrefix} {
		if _, err := rand.Read(secret); err != nil {
			return "", ErrFile
		}
	}
	ref := newRef(meta, "", true)
	path := e.filePath(ref, ".enc")
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return "", ErrFile
	}
	out, err := os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o600)
	if err != nil {
		return "", ErrFile
	}
	hash := sha256.New()
	err = func() error {
		chunk := make([]byte, meta.ChunkSize)
		defer crypto.Zeroize(chunk)
		for idx := range meta.NumChunks {
			_, size := recordAt(ref, idx)
			plain := chunk[:size-recordOverhead]
			if _, err := io.ReadFull(content, plain); err != nil {
				return err
			}
			hash.Write(plain)
			record, err := crypto.SecretBoxEncryptWithNonce(meta.FileKey, chunkNonce(ref, idx), plain)
			if err != nil {
				return err
			}
			if _, err := out.Write(record); err != nil {
				return err
			}
			if e.ctx.Err() != nil {
				return ErrClosed
			}
		}
		// The end also reports a damaged source.
		if n, err := content.Read(make([]byte, 1)); n != 0 || err != io.EOF {
			return errors.Join(ErrFile, err)
		}
		return out.Sync()
	}()
	if closeErr := out.Close(); err == nil {
		err = closeErr
	}
	meta.FileHash = hash.Sum(nil)
	raw, encodeErr := encodeFile(meta)
	if err != nil || encodeErr != nil {
		_ = os.Remove(path)
		return "", ErrFile
	}
	return raw, nil
}

// sendable returns what is sent of a file: pictures and videos without their
// metadata, everything else as it is.
func sendable(source io.Reader, size int64) (io.Reader, int64, error) {
	in := bufio.NewReader(source)
	head, err := in.Peek(18)
	if err != nil && !errors.Is(err, io.EOF) {
		return nil, 0, err
	}
	if needsPhotoDecoder(head) {
		return nil, 0, errImage
	}
	if isMP4(head) || isQuickTime(head, size) {
		return newMP4Cleaner(in), size, nil
	}
	if len(head) >= 12 && string(head[:4]) == "RIFF" && string(head[8:12]) == "AVI " {
		return &videoCleaner{in: in, next: nextAVI, remaining: []int64{size}}, size, nil
	}
	if len(head) >= 4 && string(head[:4]) == "\x1a\x45\xdf\xa3" {
		return &videoCleaner{in: in, next: nextEBML, remaining: []int64{size}}, size, nil
	}
	if !isPicture(head) {
		return in, size, nil
	}
	data, err := io.ReadAll(io.LimitReader(in, maxFileSize+1))
	if err != nil || int64(len(data)) != size {
		return nil, 0, errImage
	}
	clean, _, err := withoutMetadata(data)
	if err != nil {
		return nil, 0, err
	}
	return bytes.NewReader(clean), int64(len(clean)), nil
}

// ExportFile checks a complete file and writes it in the clear to dest.
func (e *Engine) ExportFile(f StoredFile, dest string) error {
	ref, err := refOf(f)
	if err != nil || ref.OneTime {
		return ErrFile
	}
	tmp, err := os.CreateTemp(filepath.Dir(dest), ".2pchat-*")
	if err != nil {
		return ErrFile
	}
	name := tmp.Name()
	err = e.decryptFile(ref, tmp)
	if closeErr := tmp.Close(); err == nil {
		err = closeErr
	}
	if err == nil {
		err = os.Rename(name, dest)
	}
	if err != nil {
		_ = os.Remove(name)
		return ErrFile
	}
	return nil
}

// maxInMemory bounds files that are read for display.
const maxInMemory = 8 << 20

// ReadFile checks a small complete file and returns its content.
func (e *Engine) ReadFile(f StoredFile) ([]byte, error) {
	return e.readFile(f, false)
}

// ReadOneTimeFile reads sealed content for the viewer after its history
// record has atomically moved to viewed.
func (e *Engine) ReadOneTimeFile(f StoredFile) ([]byte, error) {
	return e.readFile(f, true)
}

func (e *Engine) readFile(f StoredFile, allowOneTime bool) ([]byte, error) {
	ref, err := refOf(f)
	if err != nil || ref.OneTime && !allowOneTime {
		return nil, ErrFile
	}
	if ref.FileSize > maxInMemory {
		return nil, ErrFile
	}
	var out bytes.Buffer
	out.Grow(int(ref.FileSize))
	if err := e.decryptFile(ref, &out); err != nil {
		return nil, ErrFile
	}
	return out.Bytes(), nil
}

// decryptFile writes the content to w and verifies its hash.
func (e *Engine) decryptFile(meta fileRef, w io.Writer) error {
	in, err := os.Open(e.filePath(meta, ".enc"))
	if err != nil {
		return err
	}
	defer func() { _ = in.Close() }()
	hash := sha256.New()
	record := make([]byte, meta.ChunkSize+recordOverhead)
	for idx := range meta.NumChunks {
		offset, size := recordAt(meta, idx)
		if _, err := in.ReadAt(record[:size], offset); err != nil && !errors.Is(err, io.EOF) {
			return err
		}
		plain, err := openRecord(meta, idx, record[:size])
		if err != nil {
			return err
		}
		hash.Write(plain)
		_, err = w.Write(plain)
		crypto.Zeroize(plain)
		if err != nil {
			return err
		}
		if e.ctx.Err() != nil {
			return ErrClosed
		}
	}
	if !bytes.Equal(hash.Sum(nil), meta.FileHash) {
		return ErrFile
	}
	return nil
}

// DeleteFile stops a transfer and removes its store.
func (e *Engine) DeleteFile(f StoredFile) error {
	meta, err := refOf(f)
	if err != nil {
		return err
	}
	e.files.mu.Lock()
	defer e.files.mu.Unlock()
	if key := inboundKey(f.Peer, meta.FileID); !f.Outgoing {
		if in := e.files.in[key]; in != nil && in.id == meta.MessageID {
			e.dropInboundLocked(key)
		}
	} else if out := e.files.out[meta.MessageID]; out != nil {
		out.cancel()
		delete(e.files.out, meta.MessageID)
	}
	e.removeStore(meta)
	return nil
}

func (e *Engine) removeStore(meta fileRef) {
	_ = os.Remove(e.filePath(meta, ".enc"))
	_ = os.Remove(e.filePath(meta, ".mask"))
	_ = os.Remove(e.filePath(meta, previewSuffix))
}

func (e *Engine) dropInboundLocked(key string) {
	if in := e.files.in[key]; in != nil {
		_ = in.file.Close()
		delete(e.files.in, key)
	}
}

// onlineSession returns the peer's session and whether it is a Kotlin client.
func (e *Engine) onlineSession(fingerprint string) (*peer, *session.Session, bool) {
	e.mu.Lock()
	defer e.mu.Unlock()
	p := e.peers[fingerprint]
	if e.closed || p == nil || !p.online() {
		return nil, nil, false
	}
	return p, p.session, p.kotlin
}

// SendFile offers a prepared file to an online peer, or continues it. Calling
// it again during the same session does nothing.
func (e *Engine) SendFile(fingerprint, raw string) error {
	meta, err := refOf(StoredFile{fingerprint, true, raw})
	if err != nil {
		return err
	}
	_, s, kotlin := e.onlineSession(fingerprint)
	if s == nil {
		return ErrOffline
	}
	e.files.mu.Lock()
	if out := e.files.out[meta.MessageID]; out != nil && out.session == s {
		// A Kotlin client that announced itself after the offer never answers.
		start := kotlin && !out.running
		e.files.mu.Unlock()
		if start {
			e.startPush(out, nil)
		}
		return nil
	}
	if old := e.files.out[meta.MessageID]; old != nil {
		old.cancel()
	}
	out := &outboundFile{peer: fingerprint, meta: meta, session: s, cancel: func() {}}
	e.files.out[meta.MessageID] = out
	e.files.mu.Unlock()

	var fields map[string]any
	if err := json.Unmarshal([]byte(raw), &fields); err != nil {
		return ErrFile
	}
	fields["type"], fields["consent"] = string(session.TypeFileMeta), !kotlin
	// The Kotlin client shows no preview.
	if preview := e.encodedPreview(meta); preview != "" && !kotlin {
		fields[previewField] = preview
	}
	if err := e.sendOn(fingerprint, s, fields); err != nil {
		e.endOutbound(out)
		return err
	}
	if kotlin {
		e.startPush(out, nil)
	}
	return nil
}

// sendOn sends one frame on s only, never on a later session.
func (e *Engine) sendOn(fingerprint string, s *session.Session, fields map[string]any) error {
	e.mu.Lock()
	p := e.peers[fingerprint]
	if e.closed || p == nil || p.session != s || !p.online() || !p.personalLocked() {
		e.mu.Unlock()
		return ErrOffline
	}
	e.wg.Add(1)
	e.mu.Unlock()
	defer e.wg.Done()
	p.sendMu.Lock()
	defer p.sendMu.Unlock()
	if _, err := s.SendReliable(fields); err != nil {
		return ErrSend
	}
	return nil
}

func (e *Engine) endOutbound(out *outboundFile) {
	e.files.mu.Lock()
	out.cancel()
	if e.files.out[out.meta.MessageID] == out {
		delete(e.files.out, out.meta.MessageID)
	}
	e.files.mu.Unlock()
}

// startPush sends the chunks the peer lacks. Failures end the attempt; the
// application offers the file again after a reconnect.
func (e *Engine) startPush(out *outboundFile, have *transport.TransferBitmask) {
	e.mu.Lock()
	if e.closed {
		e.mu.Unlock()
		return
	}
	e.wg.Add(1)
	e.mu.Unlock()
	e.files.mu.Lock()
	if out.running || e.files.out[out.meta.MessageID] != out {
		e.files.mu.Unlock()
		e.wg.Done()
		return
	}
	ctx, cancel := context.WithCancel(e.ctx)
	out.running, out.cancel = true, cancel
	slots := e.files.slots[out.peer]
	if slots == nil {
		slots = make(chan struct{}, maxPushes)
		e.files.slots[out.peer] = slots
	}
	e.files.mu.Unlock()
	go func() {
		defer e.wg.Done()
		defer cancel()
		ok := false
		select {
		case slots <- struct{}{}:
			ok = e.push(ctx, out, have)
			<-slots
		case <-ctx.Done():
		}
		cancelled := ctx.Err() != nil
		e.endOutbound(out)
		// A Flutter receiver confirms with a receipt after checking the hash.
		if ok && have == nil && !cancelled {
			e.bus.publish(Event{Kind: KindFileDone, Peer: out.peer, ID: out.meta.MessageID, State: fileDirOut})
		}
	}()
}

func (e *Engine) push(ctx context.Context, out *outboundFile, have *transport.TransferBitmask) bool {
	meta := out.meta
	in, err := os.Open(e.filePath(meta, ".enc"))
	if err != nil {
		e.bus.publish(Event{Kind: KindFileEnded, Peer: out.peer, ID: meta.MessageID, State: fileDirOut})
		return false
	}
	defer func() { _ = in.Close() }()
	window := newPushWindow(out.session.IsTorTransport(), out.session.RTT)
	var (
		wg       sync.WaitGroup
		mu       sync.Mutex
		failed   bool
		done     int64
		reported time.Time
	)
	route, kind := sessionRoute(out.session), trafficKind(meta)
	for idx := range meta.NumChunks {
		_, size := recordAt(meta, idx)
		plain := int64(size - recordOverhead)
		if have != nil && have.IsSet(idx) {
			mu.Lock()
			done += plain
			mu.Unlock()
			continue
		}
		acquired := window.acquire(ctx)
		mu.Lock()
		stop := failed || ctx.Err() != nil
		mu.Unlock()
		if stop {
			if acquired {
				window.release(0, false)
			}
			break
		}
		offset, size := recordAt(meta, idx)
		record := make([]byte, size)
		if _, err := in.ReadAt(record, offset); err != nil && !errors.Is(err, io.EOF) {
			window.release(0, false)
			mu.Lock()
			failed = true
			mu.Unlock()
			break
		}
		wg.Add(1)
		go func() {
			defer wg.Done()
			_, err := out.session.SendReliableFileChunk(meta.FileID, uint32(idx), record)
			// The place is freed only after failed is set: a waiting sender
			// must not start another chunk after this one failed.
			defer window.release(len(record), err == nil)
			mu.Lock()
			defer mu.Unlock()
			if err != nil {
				failed = true
				return
			}
			e.traffic.add(route, kind, int64(len(record)), 0, 0, 0)
			done += plain
			if now := time.Now(); now.Sub(reported) >= fileReportStep || done == meta.FileSize {
				reported = now
				e.bus.publish(Event{Kind: KindFileProgress, Peer: out.peer, ID: meta.MessageID, State: fileDirOut, Done: done, Total: meta.FileSize})
			}
		}()
	}
	wg.Wait()
	if failed || ctx.Err() != nil {
		return false
	}
	e.traffic.add(route, kind, 0, 0, 1, 0)
	return true
}

// AcceptFile lets the peer send a file it offered, or continues it: the answer
// names the chunks that are already stored.
func (e *Engine) AcceptFile(fingerprint, raw string) error {
	meta, err := refOf(StoredFile{fingerprint, false, raw})
	if err != nil {
		return err
	}
	_, s, _ := e.onlineSession(fingerprint)
	if s == nil {
		return ErrOffline
	}
	// It may have been completed while the application was asking.
	if e.complete(fingerprint, meta) && e.decryptFile(meta, io.Discard) == nil {
		e.bus.publish(Event{Kind: KindFileDone, Peer: fingerprint, ID: meta.MessageID, State: fileDirIn})
		return nil
	}
	in, err := e.openInbound(fingerprint, meta)
	if err != nil {
		return err
	}
	if e.finishInbound(in) {
		return nil
	}
	return e.sendOn(fingerprint, s, map[string]any{
		"type": typeFileAccept, "message_id": meta.MessageID,
		"have": base64.StdEncoding.EncodeToString(in.mask.ToBytes()),
	})
}

// CancelFile ends a transfer for both sides.
func (e *Engine) CancelFile(f StoredFile) error {
	meta, err := refOf(f)
	if err != nil {
		return err
	}
	if err := e.DeleteFile(f); err != nil {
		return err
	}
	_, s, _ := e.onlineSession(f.Peer)
	if s == nil {
		return ErrOffline
	}
	return e.sendOn(f.Peer, s, map[string]any{"type": typeFileCancel, "message_id": meta.MessageID})
}

// RefuseFile tells the peer that this device no longer sends file id.
func (e *Engine) RefuseFile(fingerprint, id string) error {
	_, s, _ := e.onlineSession(fingerprint)
	if s == nil || !validID(id) {
		return ErrOffline
	}
	return e.sendOn(fingerprint, s, map[string]any{"type": typeFileCancel, "message_id": id})
}

func (e *Engine) openInbound(fingerprint string, meta fileRef) (*inboundFile, error) {
	if e.cfg.StateDir == "" {
		return nil, ErrFile
	}
	key := inboundKey(fingerprint, meta.FileID)
	e.files.mu.Lock()
	defer e.files.mu.Unlock()
	if in := e.files.in[key]; in != nil {
		if in.peer != fingerprint || in.id != meta.MessageID || !bytes.Equal(in.meta.FileKey, meta.FileKey) ||
			in.meta.FileSize != meta.FileSize {
			return nil, ErrFile
		}
		return in, nil
	}
	count := 0
	for _, in := range e.files.in {
		if in.peer == fingerprint {
			count++
		}
	}
	if count >= maxInbound {
		return nil, preview.ErrBusy
	}
	path := e.filePath(meta, ".enc")
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return nil, ErrFile
	}
	file, err := os.OpenFile(path, os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return nil, ErrFile
	}
	in := &inboundFile{peer: fingerprint, id: meta.MessageID, meta: meta, file: file}
	// A mask that claims too much only costs the final check.
	if mask, err := transport.LoadBitmaskFromFile(e.filePath(meta, ".mask")); err == nil && mask.NumChunks() == meta.NumChunks {
		in.mask = mask
	} else {
		in.mask = transport.NewTransferBitmask(meta.NumChunks)
	}
	e.files.in[key] = in
	return in, nil
}

// receiveFileFrame handles one frame of the Kotlin file format and reports
// whether it was one.
func (e *Engine) receiveFileFrame(p *peer, s *session.Session, msg map[string]any) bool {
	id, _ := msg["message_id"].(string)
	switch msg["type"] {
	case string(session.TypeFileMeta):
		e.receiveFileMeta(p, msg)
	case string(session.TypeFileChunk):
		e.receiveFileChunk(p, msg)
	case typeFileAccept:
		e.files.mu.Lock()
		out := e.files.out[id]
		e.files.mu.Unlock()
		if out == nil || out.peer != p.fingerprint || out.session != s {
			// The application offers it again, or refuses it.
			if validID(id) {
				e.bus.publish(Event{Kind: KindFileWanted, Peer: p.fingerprint, ID: id})
			}
			return true
		}
		have := transport.NewTransferBitmask(out.meta.NumChunks)
		if text, ok := msg["have"].(string); ok && len(text) < 4096 {
			if raw, err := base64.StdEncoding.DecodeString(text); err == nil {
				if mask, err := transport.FromBytes(raw); err == nil && mask.NumChunks() == out.meta.NumChunks {
					have = mask
				}
			}
		}
		e.startPush(out, have)
	case typeFileCancel:
		e.receiveFileCancel(p, id)
	default:
		return false
	}
	return true
}

func (e *Engine) receiveFileMeta(p *peer, msg map[string]any) {
	e.mu.Lock()
	contact := p.contact
	e.mu.Unlock()
	if !contact {
		return
	}
	consent, _ := msg["consent"].(bool)
	// The preview is no part of the metadata, which it would make too long.
	fields := make(map[string]any, len(msg))
	for key, value := range msg {
		if key != previewField {
			fields[key] = value
		}
	}
	encoded, err := json.Marshal(fields)
	if err != nil {
		return
	}
	meta, err := parseFile(string(encoded))
	if err != nil {
		return
	}
	// Keep the known fields only, not whatever else the peer sent.
	raw, err := encodeFile(meta)
	if err != nil {
		return
	}
	e.receivePreview(newRef(meta, p.fingerprint, false), msg)
	state := "consent"
	if !consent {
		state = "auto"
		// A store without a mask is complete already.
		ref := newRef(meta, p.fingerprint, false)
		_, enc := os.Stat(e.filePath(ref, ".enc"))
		_, mask := os.Stat(e.filePath(ref, ".mask"))
		if enc != nil || mask == nil || e.receiving(p.fingerprint, ref) {
			if _, err := e.openInbound(p.fingerprint, ref); err != nil {
				return
			}
		}
	}
	e.bus.publish(Event{Kind: KindFileOffer, Peer: p.fingerprint, ID: meta.MessageID, Text: raw, State: state})
}

func (e *Engine) receiving(peer string, ref fileRef) bool {
	e.files.mu.Lock()
	defer e.files.mu.Unlock()
	return e.files.in[inboundKey(peer, ref.FileID)] != nil
}

// complete reports whether a received file seems whole: its mask is removed
// together with the transfer.
func (e *Engine) complete(peer string, ref fileRef) bool {
	e.files.mu.Lock()
	defer e.files.mu.Unlock()
	_, enc := os.Stat(e.filePath(ref, ".enc"))
	_, mask := os.Stat(e.filePath(ref, ".mask"))
	return enc == nil && mask != nil && e.files.in[inboundKey(peer, ref.FileID)] == nil
}

func (e *Engine) receiveFileChunk(p *peer, msg map[string]any) {
	encoded, _ := msg["file_id"].(string)
	record, _ := msg["payload"].([]byte)
	idx, ok := msg["chunk_index"].(int)
	fileID, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil || !ok {
		return
	}
	key := inboundKey(p.fingerprint, fileID)
	e.files.mu.Lock()
	in := e.files.in[key]
	if in == nil || in.peer != p.fingerprint || idx < 0 || idx >= in.meta.NumChunks || in.mask.IsSet(idx) {
		e.files.mu.Unlock()
		return
	}
	plain, err := openRecord(in.meta, idx, record)
	if err != nil {
		e.files.mu.Unlock()
		return
	}
	crypto.Zeroize(plain)
	offset, _ := recordAt(in.meta, idx)
	if _, err := in.file.WriteAt(record, offset); err != nil {
		e.dropInboundLocked(key)
		e.files.mu.Unlock()
		e.bus.publish(Event{Kind: KindFileEnded, Peer: in.peer, ID: in.id, State: fileDirIn})
		return
	}
	in.mask.Set(idx)
	items := int64(0)
	if in.mask.IsComplete() {
		items = 1
	}
	e.traffic.add(e.routeNow(p), trafficKind(in.meta), 0, int64(len(record)), 0, items)
	if in.unsaved++; in.unsaved >= maskSaveEvery || in.mask.IsComplete() {
		e.saveMaskLocked(in)
	}
	done := min(int64(in.mask.Count())*int64(in.meta.ChunkSize), in.meta.FileSize)
	report := time.Since(in.reported) >= fileReportStep
	if report {
		in.reported = time.Now()
	}
	e.files.mu.Unlock()
	if report {
		e.bus.publish(Event{Kind: KindFileProgress, Peer: in.peer, ID: in.id, State: fileDirIn, Done: done, Total: in.meta.FileSize})
	}
	e.finishInbound(in)
}

// saveMaskLocked records stored chunks after their data reached the disk, so a
// mask never names a chunk that a power loss took away.
func (e *Engine) saveMaskLocked(in *inboundFile) {
	in.unsaved = 0
	if in.file.Sync() == nil {
		_ = in.mask.SaveToFile(e.filePath(in.meta, ".mask"))
	}
}

// finishInbound checks a complete file in the background and reports whether
// it was complete.
func (e *Engine) finishInbound(in *inboundFile) bool {
	e.mu.Lock()
	if e.closed {
		e.mu.Unlock()
		return false
	}
	e.wg.Add(1)
	e.mu.Unlock()
	key := inboundKey(in.peer, in.meta.FileID)
	e.files.mu.Lock()
	if !in.mask.IsComplete() || in.checking || e.files.in[key] != in {
		complete := in.mask.IsComplete()
		e.files.mu.Unlock()
		e.wg.Done()
		return complete
	}
	in.checking = true
	e.files.mu.Unlock()
	go func() {
		defer e.wg.Done()
		err := e.decryptFile(in.meta, io.Discard)
		if errors.Is(err, ErrClosed) {
			return
		}
		e.files.mu.Lock()
		e.dropInboundLocked(key)
		kind := KindFileDone
		if err != nil {
			kind = KindFileEnded
			e.removeStore(in.meta)
		} else {
			_ = os.Remove(e.filePath(in.meta, ".mask"))
		}
		e.files.mu.Unlock()
		e.bus.publish(Event{Kind: kind, Peer: in.peer, ID: in.id, State: fileDirIn})
	}()
	return true
}

func (e *Engine) receiveFileCancel(p *peer, id string) {
	if !validID(id) {
		return
	}
	e.files.mu.Lock()
	state := ""
	if out := e.files.out[id]; out != nil && out.peer == p.fingerprint {
		out.cancel()
		delete(e.files.out, id)
		state = fileDirOut
	}
	for key, in := range e.files.in {
		if in.id == id && in.peer == p.fingerprint {
			e.dropInboundLocked(key)
			e.removeStore(in.meta)
			state = fileDirIn
		}
	}
	e.files.mu.Unlock()
	// Also for an offer that was not accepted yet.
	e.bus.publish(Event{Kind: KindFileEnded, Peer: p.fingerprint, ID: id, State: state})
}

// closeFiles keeps unfinished files for the next run. Called after all
// transfer goroutines ended.
func (e *Engine) closeFiles() {
	e.files.mu.Lock()
	defer e.files.mu.Unlock()
	for key, in := range e.files.in {
		e.saveMaskLocked(in)
		e.dropInboundLocked(key)
	}
}

// filePeers returns who a file is on its way to or from.
func (e *Engine) filePeers() map[string]bool {
	e.files.mu.Lock()
	defer e.files.mu.Unlock()
	peers := map[string]bool{}
	for _, in := range e.files.in {
		peers[in.peer] = true
	}
	for _, out := range e.files.out {
		if out.running {
			peers[out.peer] = true
		}
	}
	return peers
}
