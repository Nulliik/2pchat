//go:build linux && integration

package preview

import (
	"fmt"
	"net"
	"os"
	"os/exec"
	"testing"
)

const natPublishedPort = "42174"

// Only the two routers share a transit link. Neither router can reach the host.
type directNATLab struct {
	sender, recipient, recipientRouter string
	recipientLAN, recipientWAN         string
}

func newDirectNATLab(t *testing.T) *directNATLab {
	t.Helper()
	prefix := fmt.Sprintf("2pchat-nat-%d-", os.Getpid())
	left, right := prefix+"a", prefix+"b"
	leftRouter, rightRouter := prefix+"ra", prefix+"rb"
	for _, namespace := range []string{left, right, leftRouter, rightRouter} {
		runNATCommand(t, "ip", "netns", "add", namespace)
		t.Cleanup(func() {
			if output, err := exec.Command("ip", "netns", "del", namespace).CombinedOutput(); err != nil {
				t.Errorf("delete %s: %v\n%s", namespace, err, output)
			}
		})
		runNATCommand(t, "ip", "-n", namespace, "link", "set", "lo", "up")
	}
	addNATLink(t, left, "peer", "10.182.1.2/24", leftRouter, "lan", "10.182.1.1/24")
	addNATLink(t, right, "peer", "10.182.2.2/24", rightRouter, "lan", "10.182.2.1/24")
	addNATLink(t, leftRouter, "wan", "172.30.199.1/24", rightRouter, "wan", "172.30.199.2/24")
	runNATCommand(t, "ip", "-n", left, "route", "add", "default", "via", "10.182.1.1")
	runNATCommand(t, "ip", "-n", right, "route", "add", "default", "via", "10.182.2.1")
	for _, router := range []string{leftRouter, rightRouter} {
		runNATCommand(t, "ip", "netns", "exec", router, "sysctl", "-qw", "net.ipv4.ip_forward=1")
		natFirewall(t, router, "-t", "nat", "-A", "POSTROUTING", "-o", "wan", "-j", "MASQUERADE")
		natFirewall(t, router, "-P", "FORWARD", "DROP")
		natFirewall(t, router, "-A", "FORWARD", "-m", "conntrack", "--ctstate", "ESTABLISHED,RELATED", "-j", "ACCEPT")
		natFirewall(t, router, "-A", "FORWARD", "-i", "lan", "-o", "wan", "-j", "ACCEPT")
	}
	natFirewall(t, rightRouter, "-A", "INPUT", "-i", "wan", "-p", "tcp", "--dport", natPublishedPort, "-j", "DROP")
	return &directNATLab{left, right, rightRouter, "10.182.2.2", "172.30.199.2"}
}

func (lab *directNATLab) recipientAddress() string {
	return net.JoinHostPort(lab.recipientWAN, natPublishedPort)
}

func (lab *directNATLab) exposeRecipient(t *testing.T, port string) {
	t.Helper()
	natFirewall(t, lab.recipientRouter, "-t", "nat", "-A", "PREROUTING", "-i", "wan", "-d", lab.recipientWAN,
		"-p", "tcp", "--dport", natPublishedPort, "-j", "DNAT", "--to-destination", net.JoinHostPort(lab.recipientLAN, port))
	natFirewall(t, lab.recipientRouter, "-A", "FORWARD", "-i", "wan", "-o", "lan",
		"-d", lab.recipientLAN, "-p", "tcp", "--dport", port, "-j", "ACCEPT")
}

func (lab *directNATLab) rotateRecipient(t *testing.T, oldPort string) {
	t.Helper()
	natFirewall(t, lab.recipientRouter, "-t", "nat", "-F", "PREROUTING")
	natFirewall(t, lab.recipientRouter, "-D", "FORWARD", "-i", "wan", "-o", "lan",
		"-d", lab.recipientLAN, "-p", "tcp", "--dport", oldPort, "-j", "ACCEPT")
	runNATCommand(t, "ip", "-n", lab.recipient, "addr", "del", lab.recipientLAN+"/24", "dev", "peer")
	runNATCommand(t, "ip", "-n", lab.recipientRouter, "addr", "del", "10.182.2.1/24", "dev", "lan")
	lab.recipientLAN, lab.recipientWAN = "10.182.3.2", "172.30.199.3"
	runNATCommand(t, "ip", "-n", lab.recipientRouter, "addr", "add", "10.182.3.1/24", "dev", "lan")
	runNATCommand(t, "ip", "-n", lab.recipient, "addr", "add", lab.recipientLAN+"/24", "dev", "peer")
	runNATCommand(t, "ip", "-n", lab.recipient, "route", "replace", "default", "via", "10.182.3.1")
	// Leave the old transit IP reachable so stale candidates exercise a TCP timeout.
	runNATCommand(t, "ip", "-n", lab.recipientRouter, "addr", "add", lab.recipientWAN+"/24", "dev", "wan")
}

func addNATLink(t *testing.T, left, leftDevice, leftAddress, right, rightDevice, rightAddress string) {
	t.Helper()
	runNATCommand(t, "ip", "link", "add", "name", leftDevice, "netns", left,
		"type", "veth", "peer", "name", rightDevice, "netns", right)
	for _, endpoint := range [][3]string{{left, leftDevice, leftAddress}, {right, rightDevice, rightAddress}} {
		runNATCommand(t, "ip", "-n", endpoint[0], "addr", "add", endpoint[2], "dev", endpoint[1])
		runNATCommand(t, "ip", "-n", endpoint[0], "link", "set", endpoint[1], "up")
	}
}

func natFirewall(t *testing.T, namespace string, args ...string) {
	t.Helper()
	command := append([]string{"netns", "exec", namespace, "iptables", "-w", "2"}, args...)
	runNATCommand(t, "ip", command...)
}

func runNATCommand(t *testing.T, command string, args ...string) {
	t.Helper()
	if output, err := exec.CommandContext(t.Context(), command, args...).CombinedOutput(); err != nil {
		t.Fatalf("%s %v: %v\n%s", command, args, err, output)
	}
}
