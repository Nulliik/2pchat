package main

import (
	"bufio"
	"bytes"
	"crypto/ed25519"
	"encoding/hex"
	"io"
	"strings"
	"testing"

	"github.com/yggdrasil-network/yggdrasil-go/src/config"
	"github.com/yggdrasil-network/yggdrasil-go/src/core"
)

func TestStoredKeyKeepsTheAddress(t *testing.T) {
	want := ed25519.NewKeyFromSeed(bytes.Repeat([]byte{7}, 32))
	line := hex.EncodeToString(want)
	for _, end := range []string{"\n", "\r\n"} {
		in := bufio.NewReaderSize(strings.NewReader(line+end+"rest"), 256)
		key, err := readKey(in)
		if err != nil || !key.Equal(want) {
			t.Fatalf("read key: %v", err)
		}
		if rest, _ := io.ReadAll(in); string(rest) != "rest" {
			t.Fatalf("lifeline lost: %q", rest)
		}
	}
	address := func() string {
		cfg := config.GenerateConfig()
		cfg.PrivateKey = config.KeyBytes(want)
		if err := cfg.GenerateSelfSignedCertificate(); err != nil {
			t.Fatal(err)
		}
		node, err := core.New(cfg.Certificate, nil)
		if err != nil {
			t.Fatal(err)
		}
		defer node.Stop()
		return node.Address().String()
	}
	if first, second := address(), address(); first != second {
		t.Fatalf("address changed: %s, %s", first, second)
	}
}

func TestInvalidKeysAreRefused(t *testing.T) {
	good := hex.EncodeToString(ed25519.NewKeyFromSeed(bytes.Repeat([]byte{7}, 32)))
	for _, line := range []string{"", "\n", good, good[:126] + "\n", good + "00\n", strings.Repeat("z", 128) + "\n",
		strings.Repeat("0", 128) + "\n", strings.Repeat("a", 5000) + "\n"} {
		if _, err := readKey(bufio.NewReaderSize(strings.NewReader(line), 256)); err == nil {
			t.Fatalf("accepted %.20q", line)
		}
	}
}
