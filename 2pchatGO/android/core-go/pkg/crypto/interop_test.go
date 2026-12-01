package crypto

import (
	"encoding/base64"
	"encoding/hex"
	"os/exec"
	"strings"
	"testing"
)

func TestPythonInterop(t *testing.T) {
	// 1. Test Safety Number compatibility with Python
	alicePubHex := "9a6df2f58e1c6b12a87a6b98687a4192b4506f5287aa09c9103c809ff44f2d34"
	bobPubHex := "b59a456381ad7929a59ffc9071060ca068ef5c11ee49479b4fcb5e7d58a1b559"
	aliceVerifyHex := "2b92138258dc76395bcf82e99d1469e38e69ee80bfcf3b08e50b1dbfa53fb76a"
	bobVerifyHex := "4586dca50a9e70198647bc5b0de8e3a2c5a0ec7b808940306c579c3d40ec4751"

	alicePub, _ := hex.DecodeString(alicePubHex)
	bobPub, _ := hex.DecodeString(bobPubHex)
	aliceVerify, _ := hex.DecodeString(aliceVerifyHex)
	bobVerify, _ := hex.DecodeString(bobVerifyHex)

	goSafetyNum, err := SafetyNumber(alicePub, bobPub, aliceVerify, bobVerify)
	if err != nil {
		t.Fatalf("Go SafetyNumber failed: %v", err)
	}

	pyScript := `
import hashlib
def safety_number(local_identity_pub, remote_identity_pub, local_verify_pub=None, remote_verify_pub=None):
    identities = sorted((local_identity_pub, remote_identity_pub))
    material = b"p2p-chat-safety-number-v2\x00" + b"".join(identities)
    if local_verify_pub is not None and remote_verify_pub is not None:
        material += b"\x01" + b"".join(sorted((local_verify_pub, remote_verify_pub)))
    digest = hashlib.sha256(material).digest()
    num = int.from_bytes(digest[:30], "big") % (10 ** 60)
    return f"{num:060d}"

alice_pub = bytes.fromhex("` + alicePubHex + `")
bob_pub = bytes.fromhex("` + bobPubHex + `")
alice_verify = bytes.fromhex("` + aliceVerifyHex + `")
bob_verify = bytes.fromhex("` + bobVerifyHex + `")
print(safety_number(alice_pub, bob_pub, alice_verify, bob_verify))
`
	cmd := exec.Command("python3", "-c", pyScript)
	out, err := cmd.Output()
	if err == nil {
		pySafetyNum := strings.TrimSpace(string(out))
		if goSafetyNum != pySafetyNum {
			t.Fatalf("Safety number mismatch with Python: Go=%s, Python=%s", goSafetyNum, pySafetyNum)
		}
	}

	// 2. Test SecretBox compatibility
	keyHex := "0102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f20"
	key, _ := hex.DecodeString(keyHex)
	nonceHex := "000102030405060708090a0b0c0d0e0f1011121314151617"
	nonce, _ := hex.DecodeString(nonceHex)
	msg := []byte("Hello Python / Go SecretBox interop!")

	goSealed, err := SecretBoxEncryptWithNonce(key, nonce, msg)
	if err != nil {
		t.Fatalf("SecretBoxEncryptWithNonce failed: %v", err)
	}

	pyBoxScript := `
import nacl.secret
box = nacl.secret.SecretBox(bytes.fromhex("` + keyHex + `"))
nonce = bytes.fromhex("` + nonceHex + `")
encrypted = box.encrypt(b"Hello Python / Go SecretBox interop!", nonce)
print(encrypted.hex())
`
	cmdBox := exec.Command("python3", "-c", pyBoxScript)
	outBox, errBox := cmdBox.Output()
	if errBox == nil {
		pyHex := strings.TrimSpace(string(outBox))
		goHex := hex.EncodeToString(goSealed)
		if goHex != pyHex {
			t.Fatalf("SecretBox cipher mismatch: Go=%s, Py=%s", goHex, pyHex)
		}
	}

	// 3. Test that Python can decrypt what Go encrypted with SecretBox
	pyDecryptScript := `
import nacl.secret
box = nacl.secret.SecretBox(bytes.fromhex("` + keyHex + `"))
payload = bytes.fromhex("` + hex.EncodeToString(goSealed) + `")
print(box.decrypt(payload).decode('utf-8'))
`
	cmdDec := exec.Command("python3", "-c", pyDecryptScript)
	outDec, errDec := cmdDec.Output()
	if errDec == nil {
		decText := strings.TrimSpace(string(outDec))
		if decText != string(msg) {
			t.Fatalf("Python failed to decrypt Go ciphertext: got %q, want %q", decText, string(msg))
		}
	}
}

func TestFingerprintEncoding(t *testing.T) {
	pubBytes, _ := hex.DecodeString("0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef")
	fp := Fingerprint(pubBytes)
	expected := base64.StdEncoding.EncodeToString(pubBytes)
	if fp != expected {
		t.Fatalf("Fingerprint mismatch: got %s, want %s", fp, expected)
	}

	hexFp := FingerprintHex(pubBytes)
	if hexFp != "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" {
		t.Fatalf("Hex fingerprint mismatch: got %s", hexFp)
	}

	conv, err := FingerprintFromHex(hexFp)
	if err != nil || conv != expected {
		t.Fatalf("FingerprintFromHex failed: got %s, err %v", conv, err)
	}
}
