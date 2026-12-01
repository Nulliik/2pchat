// Command 2pchat-release makes the key that signs versions, and signs them.
//
//	2pchat-release key <key file>
//	2pchat-release sign <key file> <version> <notes file> <folder of the packages>
package main

import (
	"bytes"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strings"

	"twopchat/core/pkg/update"
)

var packageName = regexp.MustCompile(`^2PChat-Preview-([0-9.]+)-(windows-x64|android-[a-z0-9_-]+)\.(zip|apk)$`)

func makeKey(path string) error {
	public, private, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		return err
	}
	// A key that is there is never replaced: without it nobody gets updates.
	out, err := os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o600)
	if err != nil {
		return err
	}
	_, err = out.WriteString(base64.StdEncoding.EncodeToString(private.Seed()) + "\n")
	if closeErr := out.Close(); err == nil {
		err = closeErr
	}
	if err == nil {
		fmt.Println("Put this into pkg/update/key.go:")
		fmt.Printf("const publicKey = %q\n", base64.StdEncoding.EncodeToString(public))
	}
	return err
}

func sign(keyFile, version, notesFile, dir string) error {
	text, err := os.ReadFile(keyFile)
	if err != nil {
		return err
	}
	seed, err := base64.StdEncoding.DecodeString(strings.TrimSpace(string(text)))
	if err != nil || len(seed) != ed25519.SeedSize {
		return errors.New("not a key")
	}
	private := ed25519.NewKeyFromSeed(seed)
	public := private.Public().(ed25519.PublicKey)
	if !bytes.Equal(public, update.Key()) {
		return errors.New("the application expects another key")
	}
	notes, err := os.ReadFile(notesFile)
	if err != nil {
		return err
	}
	m := update.Manifest{Version: version, Notes: strings.TrimSpace(string(notes))}
	items, err := os.ReadDir(dir)
	if err != nil {
		return err
	}
	for _, item := range items {
		name := packageName.FindStringSubmatch(item.Name())
		if name == nil {
			continue
		}
		if name[1] != version {
			return fmt.Errorf("%s is of another version", item.Name())
		}
		f := update.File{Platform: name[2], Name: item.Name()}
		if f.Size, f.SHA256, err = measure(filepath.Join(dir, item.Name())); err != nil {
			return err
		}
		m.Files = append(m.Files, f)
	}
	data, err := json.MarshalIndent(m, "", " ")
	if err != nil {
		return err
	}
	signature := update.Sign(private, data)
	if _, err := update.ParseManifest(public, data, signature); err != nil {
		return fmt.Errorf("the application would not take it: %w", err)
	}
	if err := os.WriteFile(filepath.Join(dir, update.ManifestName), data, 0o644); err != nil {
		return err
	}
	return os.WriteFile(filepath.Join(dir, update.SignatureName), signature, 0o644)
}

func measure(path string) (int64, string, error) {
	in, err := os.Open(path)
	if err != nil {
		return 0, "", err
	}
	defer in.Close()
	hash := sha256.New()
	n, err := io.Copy(hash, in)
	return n, hex.EncodeToString(hash.Sum(nil)), err
}

func main() {
	err := errors.New("usage: key <key file> | sign <key file> <version> <notes file> <folder>")
	switch {
	case len(os.Args) == 3 && os.Args[1] == "key":
		err = makeKey(os.Args[2])
	case len(os.Args) == 6 && os.Args[1] == "sign":
		err = sign(os.Args[2], os.Args[3], os.Args[4], os.Args[5])
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
