//go:build linux && integration

package preview

import (
	"bufio"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"testing"
	"time"

	"twopchat/core/pkg/crypto"
)

func TestDirectAcrossNAT(t *testing.T) {
	if os.Getenv("2PCHAT_TEST_DIRECT_NAT") != "1" {
		t.Skip("requires isolated Linux network namespaces; set 2PCHAT_TEST_DIRECT_NAT=1")
	}
	lab := newDirectNATLab(t)
	sender, recipient := newNATIdentity(t), newNATIdentity(t)
	firstPort := lab.startRecipient(t, recipient, sender)
	firstAddress := lab.recipientAddress()

	t.Run("closed_port", func(t *testing.T) {
		lab.runSender(t, sender, recipient, firstAddress, false)
	})
	t.Run("mapped_port", func(t *testing.T) {
		lab.exposeRecipient(t, firstPort)
		lab.runSender(t, sender, recipient, firstAddress, true)
	})
	t.Run("changed_address", func(t *testing.T) {
		lab.rotateRecipient(t, firstPort)
		nextPort := lab.startRecipient(t, recipient, sender)
		lab.exposeRecipient(t, nextPort)
		lab.runSender(t, sender, recipient, firstAddress, false)
		lab.runSender(t, sender, recipient, lab.recipientAddress(), true)
	})
}

type natIdentity struct {
	seed, fingerprint string
}

func newNATIdentity(t *testing.T) natIdentity {
	t.Helper()
	var seed [32]byte
	if _, err := rand.Read(seed[:]); err != nil {
		t.Fatal(err)
	}
	identity, err := crypto.IdentityKeyPairFromSeed(seed[:])
	if err != nil {
		t.Fatal(err)
	}
	defer identity.Zeroize()
	return natIdentity{hex.EncodeToString(seed[:]), identity.Fingerprint()}
}

func natPeerCommand(t *testing.T, namespace string, own, other natIdentity, env ...string) *exec.Cmd {
	t.Helper()
	binary, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	cmd := exec.CommandContext(t.Context(), "ip", "netns", "exec", namespace,
		binary, "-test.run=^TestDirectNATPeer$", "-test.timeout=35s")
	cmd.Env = append(os.Environ(), "2PCHAT_NAT_SEED="+own.seed, "2PCHAT_NAT_PEER="+other.fingerprint)
	cmd.Env = append(cmd.Env, env...)
	return cmd
}

func (lab *directNATLab) startRecipient(t *testing.T, own, other natIdentity) string {
	t.Helper()
	cmd := natPeerCommand(t, lab.recipient, own, other, "2PCHAT_NAT_ENDPOINT=", "2PCHAT_NAT_WANT=delivery")
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	cmd.Stderr = os.Stderr
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		_ = cmd.Process.Kill()
		_ = cmd.Wait()
	})
	scanner := bufio.NewScanner(stdout)
	if !scanner.Scan() {
		t.Fatalf("recipient did not start: %v", scanner.Err())
	}
	port, ok := strings.CutPrefix(scanner.Text(), "port=")
	if !ok || !validPort(port) {
		t.Fatalf("recipient returned an invalid port: %q", scanner.Text())
	}
	return port
}

func (lab *directNATLab) runSender(t *testing.T, own, other natIdentity, endpoint string, reachable bool) {
	t.Helper()
	want := "blocked"
	if reachable {
		want = "delivery"
	}
	cmd := natPeerCommand(t, lab.sender, own, other, "2PCHAT_NAT_ENDPOINT="+endpoint, "2PCHAT_NAT_WANT="+want)
	if output, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("%s at %s: %v\n%s", want, endpoint, err, output)
	}
}

func TestDirectNATPeer(t *testing.T) {
	raw := os.Getenv("2PCHAT_NAT_SEED")
	if raw == "" {
		t.Skip("run by TestDirectAcrossNAT")
	}
	seed, err := hex.DecodeString(raw)
	if err != nil {
		t.Fatal(err)
	}
	node, err := OpenWithSeed(Direct, seed)
	clear(seed)
	if err != nil {
		t.Fatal(err)
	}
	defer node.Close()
	if err := node.Pin(os.Getenv("2PCHAT_NAT_PEER")); err != nil {
		t.Fatal(err)
	}
	message := DeliveryEvent{ID: strings.Repeat("a", 32), Text: "Direct over two NAT gateways"}
	receipt := DeliveryEvent{ID: message.ID, Receipt: true}
	endpoint := os.Getenv("2PCHAT_NAT_ENDPOINT")
	if endpoint == "" {
		fmt.Println("port=" + strconv.Itoa(node.Port))
		awaitNATEvent(t, node, message, 32*time.Second)
		if err := node.SendDelivery(receipt); err != nil {
			t.Fatal(err)
		}
		return
	}
	if err := node.Dial(endpoint, ""); os.Getenv("2PCHAT_NAT_WANT") == "blocked" {
		if !errors.Is(err, ErrConnect) || node.Poll().Online {
			t.Fatalf("expected a failed TCP connection, got %v", err)
		}
		return
	} else if err != nil {
		t.Fatal(err)
	}
	if err := node.SendDelivery(message); err != nil {
		t.Fatal(err)
	}
	awaitNATEvent(t, node, receipt, 3*time.Second)
}

func awaitNATEvent(t *testing.T, node *Node, event DeliveryEvent, timeout time.Duration) {
	t.Helper()
	for deadline := time.Now().Add(timeout); time.Now().Before(deadline); time.Sleep(20 * time.Millisecond) {
		if deliveries := node.Poll().Delivery; len(deliveries) != 0 {
			if len(deliveries) != 1 || deliveries[0] != event {
				t.Fatalf("unexpected delivery: %#v", deliveries)
			}
			return
		}
	}
	t.Fatal("no application delivery event")
}
