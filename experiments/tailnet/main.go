// Experimental transport. No production credentials or persistent state.
package main

import "C"
import (
	"context"
	"io"
	"net"
	"net/netip"
	"sync"
	"tailscale.com/tsnet"
	"time"
)

var tail = netip.MustParsePrefix("100.64.0.0/10")

func forward(ctx context.Context, node *tsnet.Server, ln net.Listener, target netip.AddrPort) {
	for {
		local, err := ln.Accept()
		if err != nil {
			return
		}
		go func() {
			defer local.Close()
			dialCtx, cancel := context.WithTimeout(ctx, 8*time.Second)
			defer cancel()
			remote, err := node.Dial(dialCtx, "tcp", target.String())
			if err != nil {
				return
			}
			defer remote.Close()
			stop := context.AfterFunc(ctx, func() { local.Close(); remote.Close() })
			defer stop()
			go func() { io.Copy(remote, local); remote.Close() }()
			io.Copy(local, remote)
		}()
	}
}

var state struct {
	sync.Mutex
	cancel context.CancelFunc
}

//export NiomaProbeStart
func NiomaProbeStart(path, control, address *C.char) C.int {
	state.Lock()
	defer state.Unlock()
	if state.cancel != nil || path == nil || control == nil || address == nil {
		return -1
	}
	target, err := netip.ParseAddrPort(C.GoString(address))
	if err != nil || !tail.Contains(target.Addr()) || target.Port() == 0 {
		return -2
	}
	// Only a local test controller is permitted in the probe.
	controller, err := netip.ParseAddrPort(C.GoString(control))
	if err != nil || !controller.Addr().IsLoopback() {
		return -3
	}
	node := &tsnet.Server{Dir: C.GoString(path), ControlURL: "http://" + controller.String(), Hostname: "nioma-phone", Ephemeral: true, AuthKey: "test-only"}
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return -4
	}
	ctx, cancel := context.WithCancel(context.Background())
	state.cancel = func() { cancel(); ln.Close(); node.Close() }
	go forward(ctx, node, ln, target)
	return C.int(ln.Addr().(*net.TCPAddr).Port)
}

//export NiomaProbeStop
func NiomaProbeStop() {
	state.Lock()
	defer state.Unlock()
	if state.cancel != nil {
		state.cancel()
		state.cancel = nil
	}
}
func main() {}
