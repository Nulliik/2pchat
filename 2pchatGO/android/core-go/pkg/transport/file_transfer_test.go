package transport

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"twopchat/core/pkg/crypto"
)

func TestFileTransferManagerSendAndCancel(t *testing.T) {
	// Create a temporary 256KB test file
	tmpDir := t.TempDir()
	testFilePath := filepath.Join(tmpDir, "testfile.bin")
	testData := make([]byte, 256*1024)
	rand.Read(testData)

	if err := os.WriteFile(testFilePath, testData, 0600); err != nil {
		t.Fatalf("failed to write test file: %v", err)
	}

	var progressEvents int32
	var lastTransferred int64
	var lastTotal int64

	mgr := NewFileTransferManager(func(peerFP string, msgID string, transferred int64, total int64, speed float64) {
		atomic.AddInt32(&progressEvents, 1)
		atomic.StoreInt64(&lastTransferred, transferred)
		atomic.StoreInt64(&lastTotal, total)
	})

	var framesReceived [][]byte
	var decodedMeta *FileMetadata
	receivedChunks := make(map[int][]byte)

	err := mgr.SendFileStream(
		context.Background(),
		"peer_fp_123",
		"msg_id_456",
		testFilePath,
		"testfile.bin",
		"test caption",
		"🔥",
		func(payload []byte) error {
			if decodedMeta == nil {
				meta, err := DecodeMetadataJSON(payload)
				if err != nil {
					return err
				}
				decodedMeta = meta
			} else {
				idx := len(receivedChunks)
				receivedChunks[idx] = payload
			}
			framesReceived = append(framesReceived, payload)
			return nil
		},
	)

	if err != nil {
		t.Fatalf("SendFileStream failed: %v", err)
	}

	if decodedMeta == nil {
		t.Fatal("expected metadata frame to be received")
	}

	if decodedMeta.FileSize != int64(len(testData)) {
		t.Fatalf("expected file size %d, got %d", len(testData), decodedMeta.FileSize)
	}

	// Decrypt received chunks and verify full byte equality
	reassembled, err := DecryptFileChunks(decodedMeta, receivedChunks)
	if err != nil {
		t.Fatalf("DecryptFileChunks failed: %v", err)
	}

	if !bytes.Equal(reassembled, testData) {
		t.Fatal("reassembled file data does not match original plaintext")
	}

	if atomic.LoadInt32(&progressEvents) == 0 {
		t.Fatal("expected progress events to be emitted")
	}

	if atomic.LoadInt64(&lastTransferred) != int64(len(testData)) {
		t.Fatalf("expected final transferred %d, got %d", len(testData), lastTransferred)
	}
}

func TestFileTransferManagerCancellation(t *testing.T) {
	tmpDir := t.TempDir()
	testFilePath := filepath.Join(tmpDir, "largefile.bin")
	testData := make([]byte, 1024*1024) // 1 MB
	rand.Read(testData)

	if err := os.WriteFile(testFilePath, testData, 0600); err != nil {
		t.Fatalf("failed to write test file: %v", err)
	}

	mgr := NewFileTransferManager(nil)

	// Cancel from inside the first frame: the transfer has registered its
	// cancel token by then. A timer raced that registration on slow runners.
	var cancelOnce sync.Once
	err := mgr.SendFileStream(
		context.Background(),
		"peer_fp_123",
		"cancel_msg_id",
		testFilePath,
		"largefile.bin",
		"",
		"",
		func(payload []byte) error {
			cancelOnce.Do(func() { mgr.CancelTransfer("cancel_msg_id") })
			return nil
		},
	)

	if err == nil {
		t.Fatal("expected error due to transfer cancellation, got nil")
	}
}

func TestReceiveChunkOutOfOrderAndDuplicate(t *testing.T) {
	tmpDir := t.TempDir()
	testFilePath := filepath.Join(tmpDir, "sample.bin")
	testData := make([]byte, 1024*1024) // 4 chunks of 256 KiB
	rand.Read(testData)

	if err := os.WriteFile(testFilePath, testData, 0600); err != nil {
		t.Fatalf("failed to write test file: %v", err)
	}

	mgr := NewFileTransferManager(nil)

	var metaPayload string
	var chunkPayloads []string

	err := mgr.SendFileStream(
		context.Background(),
		"peer_fp_abc",
		"msg_scramble",
		testFilePath,
		"sample.bin",
		"scrambled caption",
		"🚀",
		func(payload []byte) error {
			if metaPayload == "" {
				metaPayload = EncodeMetadataB64(payload)
			} else {
				chunkPayloads = append(chunkPayloads, EncodeMetadataB64(payload))
			}
			return nil
		},
	)
	if err != nil {
		t.Fatalf("SendFileStream failed: %v", err)
	}

	downloadsDir := filepath.Join(tmpDir, "downloads")
	receiver := NewFileTransferManager(nil)

	// Deliver metadata first
	res, err := receiver.ReceiveChunk("peer_fp_abc", "msg_scramble", metaPayload, downloadsDir)
	if err != nil || res != nil {
		t.Fatalf("unexpected metadata result: res=%v, err=%v", res, err)
	}

	// Deliver chunks scrambled: [2, 0, 1, 1 (duplicate), 3]
	scrambledIndices := []int{2, 0, 1, 1, 3}
	var assembled *AssembledFile

	for _, idx := range scrambledIndices {
		payloadB64 := chunkPayloads[idx]
		res, err := receiver.ReceiveChunk("peer_fp_abc", "msg_scramble", payloadB64, downloadsDir)
		if err != nil {
			t.Fatalf("ReceiveChunk failed on chunk %d: %v", idx, err)
		}
		if res != nil {
			assembled = res
		}
	}

	if assembled == nil {
		t.Fatal("expected file to be fully assembled and decrypted")
	}

	savedBytes, err := os.ReadFile(assembled.FilePath)
	if err != nil {
		t.Fatalf("failed to read assembled file: %v", err)
	}

	if !bytes.Equal(savedBytes, testData) {
		t.Fatal("assembled file plaintext does not match original data")
	}
}

func TestReceiveChunkBytesAssemblesFile(t *testing.T) {
	tmpDir := t.TempDir()
	testFilePath := filepath.Join(tmpDir, "bytes.bin")
	testData := bytes.Repeat([]byte("chunk"), DefaultChunkSize/5+1)
	if err := os.WriteFile(testFilePath, testData, 0600); err != nil {
		t.Fatal(err)
	}
	sender := NewFileTransferManager(nil)
	var frames [][]byte
	if err := sender.SendFileStream(context.Background(), "peer", "bytes-transfer", testFilePath, "bytes.bin", "", "", func(payload []byte) error {
		frames = append(frames, append([]byte(nil), payload...))
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	receiver := NewFileTransferManager(nil)
	downloads := filepath.Join(tmpDir, "downloads")
	for i, frame := range frames {
		assembled, err := receiver.ReceiveChunkBytes("peer", "bytes-transfer", frame, downloads)
		if err != nil {
			t.Fatalf("frame %d: %v", i, err)
		}
		if i == len(frames)-1 {
			if assembled == nil {
				t.Fatal("final frame did not assemble")
			}
			got, err := os.ReadFile(assembled.FilePath)
			if err != nil || !bytes.Equal(got, testData) {
				t.Fatalf("assembled bytes differ: %v", err)
			}
		} else if assembled != nil {
			t.Fatalf("frame %d assembled too early", i)
		}
	}
}

// Concurrent duplicate metadata must initialize one transfer exactly once.
func TestReceiveChunkConcurrentMetadataInitializesOnce(t *testing.T) {
	tmpDir := t.TempDir()
	testFilePath := filepath.Join(tmpDir, "metadata-race.bin")
	if err := os.WriteFile(testFilePath, []byte("payload"), 0600); err != nil {
		t.Fatal(err)
	}
	sender := NewFileTransferManager(nil)
	var metaPayload string
	if err := sender.SendFileStream(context.Background(), "peer", "metadata-race", testFilePath, "metadata-race.bin", "", "", func(payload []byte) error {
		if metaPayload == "" {
			metaPayload = EncodeMetadataB64(payload)
		}
		return nil
	}); err != nil {
		t.Fatal(err)
	}

	receiver := NewFileTransferManager(nil)
	const callers = 32
	start := make(chan struct{})
	var wg sync.WaitGroup
	errs := make(chan error, callers)
	for i := 0; i < callers; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			<-start
			_, err := receiver.ReceiveChunk("peer", "metadata-race", metaPayload, filepath.Join(tmpDir, "downloads"))
			errs <- err
		}()
	}
	close(start)
	wg.Wait()
	close(errs)
	// Once the first caller publishes metadata, later duplicate frames may be
	// interpreted as chunks and rejected; the invariant is one initialized state.
	for range errs {
	}

	receiver.mu.RLock()
	transfer := receiver.inbound["metadata-race"]
	receiver.mu.RUnlock()
	if transfer == nil || transfer.Meta == nil || transfer.PartFile == nil || transfer.Bitmask == nil {
		t.Fatalf("metadata transfer not initialized: %+v", transfer)
	}
	if !receiver.CancelTransfer("metadata-race") {
		t.Fatal("expected transfer cleanup")
	}
}

// Regression for graph-guided finding Ф1 (CWE-770): a peer holding FileKey
// (sender-generated) could forge a chunk with out-of-range chunkIdx in the
// nonce; Bitmask.IsSet returns false for out-of-range so the old guard let
// it decrypt and WriteAt at an unbounded offset of the .part file.
func TestReceiveChunkRejectsOutOfRangeChunkIndex(t *testing.T) {
	tmpDir := t.TempDir()
	testFilePath := filepath.Join(tmpDir, "sample.bin")
	testData := make([]byte, 1024*1024) // 4 chunks of 256 KiB
	rand.Read(testData)
	if err := os.WriteFile(testFilePath, testData, 0600); err != nil {
		t.Fatalf("failed to write test file: %v", err)
	}

	mgr := NewFileTransferManager(nil)
	var metaPayload string
	var legitChunk string
	err := mgr.SendFileStream(
		context.Background(), "peer_fp_abc", "msg_oor", testFilePath,
		"sample.bin", "caption", "🚀",
		func(payload []byte) error {
			if metaPayload == "" {
				metaPayload = EncodeMetadataB64(payload)
			} else if legitChunk == "" {
				legitChunk = EncodeMetadataB64(payload)
			}
			return nil
		},
	)
	if err != nil {
		t.Fatalf("SendFileStream failed: %v", err)
	}

	metaBytes, err := base64.StdEncoding.DecodeString(metaPayload)
	if err != nil {
		t.Fatalf("meta b64: %v", err)
	}
	meta, err := DecodeMetadataJSON(metaBytes)
	if err != nil || meta == nil {
		t.Fatalf("DecodeMetadataJSON failed: %v", err)
	}

	// Forge chunk for chunkIdx == NumChunks (just past the last legitimate chunk)
	forgeIdx := uint64(meta.NumChunks)
	var nonce [crypto.SecretBoxNonceSize]byte
	copy(nonce[:FileNoncePrefixSize], meta.FileNoncePrefix)
	binary.BigEndian.PutUint64(nonce[FileNoncePrefixSize:], forgeIdx)
	forged, err := crypto.SecretBoxEncryptWithNonce(meta.FileKey, nonce[:], bytes.Repeat([]byte{0x41}, DefaultChunkSize))
	if err != nil {
		t.Fatalf("forged encrypt: %v", err)
	}

	downloadsDir := filepath.Join(tmpDir, "downloads")
	receiver := NewFileTransferManager(nil)
	if res, err := receiver.ReceiveChunk("peer_fp_abc", "msg_oor", metaPayload, downloadsDir); err != nil || res != nil {
		t.Fatalf("metadata delivery failed: res=%v err=%v", res, err)
	}

	res, err := receiver.ReceiveChunk("peer_fp_abc", "msg_oor", EncodeMetadataB64(forged), downloadsDir)
	if err == nil {
		t.Fatalf("out-of-range chunk index %d accepted (res=%v): unbounded WriteAt possible", forgeIdx, res)
	}

	// Negative index (high bit of the uint64 set) must also be rejected.
	binary.BigEndian.PutUint64(nonce[FileNoncePrefixSize:], 1<<63)
	forgedNeg, err := crypto.SecretBoxEncryptWithNonce(meta.FileKey, nonce[:], bytes.Repeat([]byte{0x42}, DefaultChunkSize))
	if err != nil {
		t.Fatalf("forged encrypt (neg): %v", err)
	}
	if res, err := receiver.ReceiveChunk("peer_fp_abc", "msg_oor", EncodeMetadataB64(forgedNeg), downloadsDir); err == nil {
		t.Fatalf("negative chunk index accepted (res=%v)", res)
	}

	// A legitimate chunk (chunk 0, same FileKey) must still be accepted.
	if legitChunk == "" {
		t.Fatal("sender stream produced no chunks")
	}
	if _, err := receiver.ReceiveChunk("peer_fp_abc", "msg_oor", legitChunk, downloadsDir); err != nil {
		t.Fatalf("legitimate chunk rejected after guard: %v", err)
	}

	// Rejected chunks leave the inbound transfer open; release the .part
	// handle so TempDir cleanup succeeds on Windows.
	if tr, ok := receiver.inbound["msg_oor"]; ok && tr.PartFile != nil {
		_ = tr.PartFile.Close()
	}
}

func TestReapIncompleteTransfers(t *testing.T) {
	mgr := NewFileTransferManager(nil)

	mgr.inbound["stale_1"] = &InboundFileTransfer{
		MessageID: "stale_1",
		StartTime: time.Now().Add(-20 * time.Minute),
	}
	mgr.inbound["fresh_1"] = &InboundFileTransfer{
		MessageID: "fresh_1",
		StartTime: time.Now().Add(-2 * time.Minute),
	}

	reaped := mgr.ReapIncompleteTransfers(15 * time.Minute)
	if reaped != 1 {
		t.Fatalf("expected 1 reaped transfer, got %d", reaped)
	}

	if _, exists := mgr.inbound["stale_1"]; exists {
		t.Fatal("expected stale_1 to be reaped")
	}
	if _, exists := mgr.inbound["fresh_1"]; !exists {
		t.Fatal("expected fresh_1 to remain")
	}
}

func TestResumableFileTransfer(t *testing.T) {
	tmpDir := t.TempDir()
	testFilePath := filepath.Join(tmpDir, "resume_video.mp4")
	testData := make([]byte, 2*1024*1024) // 8 chunks of 256 KiB
	rand.Read(testData)

	if err := os.WriteFile(testFilePath, testData, 0600); err != nil {
		t.Fatalf("failed to write test file: %v", err)
	}

	downloadsDir := filepath.Join(tmpDir, "downloads")
	receiver := NewFileTransferManager(nil)

	// Step 1: Sender sends first half [0, 1, 2, 3]
	sender1 := NewFileTransferManager(nil)
	var metaB64 string
	var firstHalfChunks []string

	_ = sender1.SendFileStream(
		context.Background(),
		"peer_sender",
		"msg_resume_1",
		testFilePath,
		"resume_video.mp4",
		"video caption",
		"🎥",
		func(payload []byte) error {
			if metaB64 == "" {
				metaB64 = EncodeMetadataB64(payload)
			} else if len(firstHalfChunks) < 4 {
				firstHalfChunks = append(firstHalfChunks, EncodeMetadataB64(payload))
			}
			return nil
		},
	)

	// Deliver metadata to receiver
	res1, err := receiver.ReceiveChunk("peer_sender", "msg_resume_1", metaB64, downloadsDir)
	if err != nil || res1 != nil {
		t.Fatalf("unexpected meta receive result: %v", err)
	}

	// Deliver first 4 chunks
	for idx, chunkB64 := range firstHalfChunks {
		res, err := receiver.ReceiveChunk("peer_sender", "msg_resume_1", chunkB64, downloadsDir)
		if err != nil || res != nil {
			t.Fatalf("unexpected chunk %d receive result: %v", idx, err)
		}
	}

	// Step 2: Resume sender from chunk 4
	var secondHalfChunks []string

	err = sender1.SendFileStreamWithResume(
		context.Background(),
		"peer_sender",
		"msg_resume_1",
		testFilePath,
		"resume_video.mp4",
		"video caption",
		"🎥",
		4, // resume from chunk 4
		func(payload []byte) error {
			// Skip metadata frame on second half collection
			if meta, _ := DecodeMetadataJSON(payload); meta == nil {
				secondHalfChunks = append(secondHalfChunks, EncodeMetadataB64(payload))
			}
			return nil
		},
	)
	if err != nil {
		t.Fatalf("SendFileStreamWithResume failed: %v", err)
	}

	if len(secondHalfChunks) != 4 {
		t.Fatalf("expected 4 resumed chunks, got %d", len(secondHalfChunks))
	}

	// Deliver remaining 4 chunks to the receiver
	var finalAssembled *AssembledFile
	for idx, chunkB64 := range secondHalfChunks {
		res, err := receiver.ReceiveChunk("peer_sender", "msg_resume_1", chunkB64, downloadsDir)
		if err != nil {
			t.Fatalf("ReceiveChunk error on chunk %d: %v", idx+4, err)
		}
		if res != nil {
			finalAssembled = res
		}
	}

	if finalAssembled == nil {
		t.Fatal("expected file to be completely assembled after resume")
	}

	savedBytes, err := os.ReadFile(finalAssembled.FilePath)
	if err != nil {
		t.Fatalf("failed to read saved file: %v", err)
	}

	if !bytes.Equal(savedBytes, testData) {
		t.Fatal("resumed file plaintext does not match original data")
	}
}

func TestDiskBackedLowMemoryStreaming(t *testing.T) {
	tmpDir := t.TempDir()
	testFilePath := filepath.Join(tmpDir, "stream_audio.ogg")
	testData := make([]byte, 1024*1024) // 4 chunks of 256 KiB
	rand.Read(testData)

	if err := os.WriteFile(testFilePath, testData, 0600); err != nil {
		t.Fatalf("failed to write test file: %v", err)
	}

	downloadsDir := filepath.Join(tmpDir, "downloads")
	sender := NewFileTransferManager(nil)
	receiver := NewFileTransferManager(nil)

	var metaB64 string
	var chunkB64s []string

	err := sender.SendFileStream(
		context.Background(),
		"peer_sender",
		"msg_stream_1",
		testFilePath,
		"stream_audio.ogg",
		"voice note",
		"🎤",
		func(payload []byte) error {
			if metaB64 == "" {
				metaB64 = EncodeMetadataB64(payload)
			} else {
				chunkB64s = append(chunkB64s, EncodeMetadataB64(payload))
			}
			return nil
		},
	)
	if err != nil {
		t.Fatalf("SendFileStream failed: %v", err)
	}

	// Deliver metadata
	_, err = receiver.ReceiveChunk("peer_sender", "msg_stream_1", metaB64, downloadsDir)
	if err != nil {
		t.Fatalf("ReceiveChunk metadata failed: %v", err)
	}

	// Verify that .part file was created on disk immediately
	partPath := filepath.Join(downloadsDir, ".part_msg_stream_1")
	if _, err := os.Stat(partPath); err != nil {
		t.Fatalf("expected .part file to exist on disk during streaming, got: %v", err)
	}

	// Stream all chunks
	var finalAssembled *AssembledFile
	for idx, chunk := range chunkB64s {
		res, err := receiver.ReceiveChunk("peer_sender", "msg_stream_1", chunk, downloadsDir)
		if err != nil {
			t.Fatalf("ReceiveChunk chunk %d failed: %v", idx, err)
		}
		if res != nil {
			finalAssembled = res
		}
	}

	if finalAssembled == nil {
		t.Fatal("expected file to be assembled")
	}

	// Verify that .part file was atomically renamed (no longer exists under .part name)
	if _, err := os.Stat(partPath); !os.IsNotExist(err) {
		t.Fatal("expected .part file to be removed after assembly")
	}

	// Verify final file on disk matches original
	saved, err := os.ReadFile(finalAssembled.FilePath)
	if err != nil {
		t.Fatalf("failed to read saved file: %v", err)
	}
	if !bytes.Equal(saved, testData) {
		t.Fatal("saved file does not match original data")
	}
}

func TestFileTransfer_PathTraversalHardening(t *testing.T) {
	tmpDir := t.TempDir()
	downloadsDir := filepath.Join(tmpDir, "downloads")

	receiver := NewFileTransferManager(nil)

	// Test malicious filenames and messageIDs
	maliciousCases := []struct {
		name      string
		msgID     string
		fileName  string
		expectEsc bool
	}{
		{name: "dotdot_root", msgID: "msg_1", fileName: "..", expectEsc: false},
		{name: "dot", msgID: "msg_2", fileName: ".", expectEsc: false},
		{name: "traversal_unix", msgID: "msg_3", fileName: "../../../../etc/passwd", expectEsc: false},
		{name: "traversal_win", msgID: "msg_4", fileName: "..\\..\\evil.txt", expectEsc: false},
		{name: "msgid_traversal", msgID: "../../../evil_id", fileName: "legit.txt", expectEsc: false},
		{name: "null_byte", msgID: "msg_5", fileName: "innocent.txt\x00.exe", expectEsc: false},
	}

	testData := []byte("confidential content")
	fileSize := int64(len(testData))

	for _, tc := range maliciousCases {
		t.Run(tc.name, func(t *testing.T) {
			meta, chunkChan, err := EncryptFileStream(bytes.NewReader(testData), fileSize, tc.fileName, "", "", DefaultChunkSize)
			if err != nil {
				t.Fatalf("EncryptFileStream failed: %v", err)
			}
			meta.FileName = tc.fileName // ensure test case filename is passed directly

			metaJSON, err := meta.EncodeMetadataJSON()
			if err != nil {
				t.Fatalf("EncodeMetadataJSON failed: %v", err)
			}

			// Deliver metadata
			res, err := receiver.ReceiveChunk("peer_attacker", tc.msgID, base64.StdEncoding.EncodeToString(metaJSON), downloadsDir)
			if err != nil {
				t.Fatalf("ReceiveChunk metadata failed: %v", err)
			}
			if res != nil {
				t.Fatal("expected nil result on metadata delivery")
			}

			// Deliver chunk
			chunk := <-chunkChan
			res, err = receiver.ReceiveChunk("peer_attacker", tc.msgID, base64.StdEncoding.EncodeToString(chunk.Payload), downloadsDir)
			if err != nil {
				t.Fatalf("ReceiveChunk payload failed: %v", err)
			}
			if res == nil {
				t.Fatal("expected assembled file on final chunk delivery")
			}

			// Verify that the assembled file is strictly inside downloadsDir
			rel, err := filepath.Rel(downloadsDir, res.FilePath)
			if err != nil {
				t.Fatalf("filepath.Rel failed: %v", err)
			}
			if strings.HasPrefix(rel, "..") || rel == "." {
				t.Fatalf("SECURITY VIOLATION: Assembled file escaped downloads directory! Path=%s, Rel=%s", res.FilePath, rel)
			}

			// Verify file content is intact
			savedData, err := os.ReadFile(res.FilePath)
			if err != nil {
				t.Fatalf("failed to read saved file %s: %v", res.FilePath, err)
			}
			if !bytes.Equal(savedData, testData) {
				t.Fatalf("file content mismatch")
			}
		})
	}
}

func TestFileTransferWithAlbumMetadata(t *testing.T) {
	tmpDir := t.TempDir()
	testFilePath := filepath.Join(tmpDir, "album_photo.jpg")
	testData := []byte("fake image data for album test")
	if err := os.WriteFile(testFilePath, testData, 0600); err != nil {
		t.Fatalf("failed to write test file: %v", err)
	}

	downloadsDir := filepath.Join(tmpDir, "downloads")
	receiver := NewFileTransferManager(nil)

	r := bytes.NewReader(testData)
	meta, chunkChan, err := EncryptFileStream(r, int64(len(testData)), "album_photo.jpg", "Album caption", "", 64*1024)
	if err != nil {
		t.Fatalf("EncryptFileStream failed: %v", err)
	}

	h := sha256.Sum256(testData)
	meta.FileHash = h[:]
	meta.AlbumID = "album_999"
	idx := 1
	meta.AlbumIndex = &idx
	meta.AlbumCount = 3

	metaJSON, err := meta.EncodeMetadataJSON()
	if err != nil {
		t.Fatalf("EncodeMetadataJSON failed: %v", err)
	}

	msgID := "msg_album_1"
	// Deliver metadata
	res, err := receiver.ReceiveChunk("peer_sender", msgID, base64.StdEncoding.EncodeToString(metaJSON), downloadsDir)
	if err != nil {
		t.Fatalf("ReceiveChunk metadata failed: %v", err)
	}
	if res != nil {
		t.Fatal("expected nil result on metadata delivery")
	}

	// Deliver chunk
	chunk := <-chunkChan
	res, err = receiver.ReceiveChunk("peer_sender", msgID, base64.StdEncoding.EncodeToString(chunk.Payload), downloadsDir)
	if err != nil {
		t.Fatalf("ReceiveChunk payload failed: %v", err)
	}
	if res == nil {
		t.Fatal("expected assembled file")
	}

	if res.AlbumID != "album_999" {
		t.Fatalf("expected AlbumID 'album_999', got '%s'", res.AlbumID)
	}
	if res.AlbumIndex != 1 {
		t.Fatalf("expected AlbumIndex 1, got %d", res.AlbumIndex)
	}
	if res.AlbumCount != 3 {
		t.Fatalf("expected AlbumCount 3, got %d", res.AlbumCount)
	}
}
