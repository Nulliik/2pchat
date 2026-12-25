package main

import (
	"errors"
	"reflect"
	"unsafe"

	"golang.zx2c4.com/wireguard/tun/netstack"
	"gvisor.dev/gvisor/pkg/tcpip"
	"gvisor.dev/gvisor/pkg/tcpip/stack"
	"gvisor.dev/gvisor/pkg/tcpip/transport/tcp"
)

// tuneStack turns off RACK loss detection. After a burst loss that takes
// the whole flight (the overlay drops in-flight packets when a session
// rekeys), RACK puts the sender in recovery after every retransmission
// timeout, and it then sends nothing until the next one: one or two segments
// per timeout, minutes for a flight to recover, and every message of the
// contact waits behind it. Classic duplicate-ACK recovery resends the flight
// in slow start.
func tuneStack(n *netstack.Net) error {
	s := netStack(n)
	if s == nil {
		return errors.New("netstack without a stack")
	}
	recovery := tcpip.TCPRecovery(0)
	if err := s.SetTransportProtocolOption(tcp.ProtocolNumber, &recovery); err != nil {
		return errors.New(err.String())
	}
	return nil
}

// netStack reads the stack the netstack package keeps unexported.
func netStack(n *netstack.Net) *stack.Stack {
	field := reflect.ValueOf(n).Elem().FieldByName("stack")
	if !field.IsValid() || field.Type() != reflect.TypeFor[*stack.Stack]() {
		return nil
	}
	return *(**stack.Stack)(unsafe.Pointer(field.UnsafeAddr()))
}
