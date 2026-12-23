package main

/*
#include <stdlib.h>
*/
import "C"
import (
	"context"
	"encoding/json"
	"io"
	"net"
	"net/netip"
	"nioma-remote/tailnet"
	"os"
	"runtime"
	"sync"
	"tailscale.com/tsnet"
	"time"
	"unsafe"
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
	node   *tailnet.Node
	ctx    context.Context
	cancel context.CancelFunc
	ports  map[string]net.Listener
}

//export NiomaNetworkStart
func NiomaNetworkStart(dir *C.char, deviceName *C.char) {
	state.Lock()
	defer state.Unlock()
	if state.node != nil || dir == nil {
		return
	}
	if runtime.GOOS == "android" && os.Getenv("XDG_CACHE_HOME") == "" {
		os.Setenv("XDG_CACHE_HOME", C.GoString(dir))
	}
	hostname := tailnet.PhoneHostname("")
	if deviceName != nil {
		hostname = tailnet.PhoneHostname(C.GoString(deviceName))
	}
	state.node = tailnet.Start(C.GoString(dir), hostname)
	state.ctx, state.cancel = context.WithCancel(context.Background())
	state.ports = make(map[string]net.Listener)
}

//export NiomaNetworkStatus
func NiomaNetworkStatus() *C.char {
	state.Lock()
	defer state.Unlock()
	st := tailnet.Status{State: "off"}
	if state.node != nil {
		st = state.node.Status()
	}
	var peers []tailnet.Peer
	if state.node != nil {
		peers = state.node.Desktops()
	}
	data, _ := json.Marshal(struct {
		tailnet.Status
		Peers []tailnet.Peer `json:"peers,omitempty"`
	}{st, peers})
	return C.CString(string(data))
}

//export NiomaNetworkFree
func NiomaNetworkFree(ptr *C.char) { C.free(unsafe.Pointer(ptr)) }

//export NiomaNetworkPort
func NiomaNetworkPort(address *C.char) C.int {
	state.Lock()
	defer state.Unlock()
	if state.node == nil || address == nil {
		return 0
	}
	if state.node.Status().State != "online" {
		return -1
	}
	a := C.GoString(address)
	target, err := netip.ParseAddrPort(a)
	if err != nil || !tail.Contains(target.Addr()) || target.Port() == 0 {
		return -1
	}
	if ln := state.ports[a]; ln != nil {
		return C.int(ln.Addr().(*net.TCPAddr).Port)
	}
	if len(state.ports) >= 32 {
		return -1
	}
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return -1
	}
	state.ports[a] = ln
	go forward(state.ctx, state.node.Server(), ln, target)
	return C.int(ln.Addr().(*net.TCPAddr).Port)
}

//export NiomaNetworkStop
func NiomaNetworkStop() {
	state.Lock()
	defer state.Unlock()
	if state.node == nil {
		return
	}
	state.cancel()
	for _, ln := range state.ports {
		ln.Close()
	}
	state.node.Close()
	state.node = nil
	state.ports = nil
}
func main() {}

//export NiomaNetworkInvite
func NiomaNetworkInvite(address *C.char) *C.char {
	state.Lock()
	node := state.node
	state.Unlock()
	if node == nil || address == nil {
		return C.CString("")
	}
	data, failure := node.Invite(C.GoString(address))
	if failure != "" {
		return C.CString(failure)
	}
	return C.CString(string(data))
}
