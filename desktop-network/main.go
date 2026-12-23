// Nioma's in-process network adapter. Build with -buildmode=c-shared.
package main

/*
#include <stdlib.h>
*/
import "C"
import (
	"context"
	"crypto/tls"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"nioma-remote/tailnet"
	"path/filepath"
	"slices"
	"sync"
	"sync/atomic"
	"time"
	"unsafe"
)

type Endpoint struct {
	Kind            string `json:"kind"`
	URL             string `json:"url"`
	CertFingerprint string `json:"certFingerprint"`
}
type event struct {
	ID       uint64          `json:"id,omitempty"`
	Path     string          `json:"path"`
	Data     json.RawMessage `json:"data,omitempty"`
	State    string          `json:"state,omitempty"`
	Login    string          `json:"login,omitempty"`
	Endpoint *Endpoint       `json:"endpoint,omitempty"`
	Peers    []tailnet.Peer  `json:"peers,omitempty"`
}
type reply struct {
	ID   uint64          `json:"id"`
	Code int             `json:"code"`
	Body json.RawMessage `json:"body"`
}
type network struct {
	ctx       context.Context
	cancel    context.CancelFunc
	done      chan struct{}
	queue     chan event
	pending   sync.Map
	transport *Transport
}

var current atomic.Pointer[network]
var sequence atomic.Uint64
var lifecycle sync.Mutex

func (n *network) dispatch(ctx context.Context, path string, body []byte) (int, []byte, error) {
	if !json.Valid(body) {
		return 400, []byte(`{"ok":false,"error":{"code":"REMOTE_INVALID_INPUT"}}`), nil
	}
	id := sequence.Add(1)
	ch := make(chan reply, 1)
	n.pending.Store(id, ch)
	defer n.pending.Delete(id)
	select {
	case n.queue <- event{ID: id, Path: path, Data: body}:
	default:
		return 0, nil, errors.New("busy")
	}
	timer := time.NewTimer(20 * time.Second)
	defer timer.Stop()
	select {
	case r := <-ch:
		return r.Code, r.Body, nil
	case <-ctx.Done():
		return 0, nil, ctx.Err()
	case <-n.ctx.Done():
		return 0, nil, n.ctx.Err()
	case <-timer.C:
		return 0, nil, context.DeadlineExceeded
	}
}

func (n *network) run(dir string) {
	defer close(n.done)
	node := tailnet.Start(dir, "nioma-desktop")
	defer node.Close()
	ticker := time.NewTicker(time.Second)
	defer ticker.Stop()
	var last tailnet.Status
	var lastPeers []tailnet.Peer
	var data, invite net.Listener
	b := n.transport
	for {
		st := node.Status()
		if st.State == "online" && data == nil {
			var err error
			data, err = node.Server().Listen("tcp", fmt.Sprintf(":%d", b.port))
			if err != nil {
				st = tailnet.Status{State: "error"}
			} else {
				go b.serveListener(n.ctx, tls.NewListener(data, b.tlsConfig()))
			}
		}
		phones := node.Phones()
		stateChanged := st != last
		if stateChanged {
			if invite != nil {
				invite.Close()
				invite = nil
			}
			last = st
		}
		peersChanged := !slices.Equal(phones, lastPeers)
		if stateChanged || peersChanged {
			e := event{State: st.State, Login: st.URL, Peers: phones}
			if st.State == "online" && st.IP != "" {
				e.Endpoint = &Endpoint{"tailscale", fmt.Sprintf("https://%s:%d", st.IP, b.port), b.certs.serverFingerprint}
				if invite == nil {
					invite, _ = node.Server().Listen("tcp", ":"+tailnet.DiscoveryPort)
					if invite != nil {
						go b.serveInvites(n.ctx, invite, st.IP)
					}
				}
			}
			select {
			case n.queue <- e:
				lastPeers = slices.Clone(phones)
			case <-n.ctx.Done():
				return
			}
		}
		select {
		case <-n.ctx.Done():
			return
		case <-ticker.C:
		}
	}
}

//export NiomaStart
func NiomaStart(root *C.char) C.int {
	lifecycle.Lock()
	defer lifecycle.Unlock()
	if current.Load() != nil {
		return 0
	}
	dir := C.GoString(root)
	certs, err := loadOrCreateCertStore(filepath.Join(dir, "certs"))
	if err != nil {
		return -1
	}
	ctx, cancel := context.WithCancel(context.Background())
	n := &network{ctx: ctx, cancel: cancel, done: make(chan struct{}), queue: make(chan event, 128)}
	n.transport = newTransport(certs, n.dispatch)
	current.Store(n)
	go n.run(dir)
	return 0
}

//export NiomaStop
func NiomaStop() {
	lifecycle.Lock()
	defer lifecycle.Unlock()
	if n := current.Swap(nil); n != nil {
		n.cancel()
		<-n.done
	}
}

//export NiomaNext
func NiomaNext() *C.char {
	n := current.Load()
	if n == nil {
		return nil
	}
	for {
		select {
		case <-n.ctx.Done():
			return nil
		case e := <-n.queue:
			if e.ID != 0 {
				if _, ok := n.pending.Load(e.ID); !ok {
					continue
				}
			}
			data, err := json.Marshal(e)
			if err != nil {
				continue
			}
			return C.CString(string(data))
		}
	}
}

//export NiomaFree
func NiomaFree(p *C.char) { C.free(unsafe.Pointer(p)) }

//export NiomaReply
func NiomaReply(raw *C.char) {
	n := current.Load()
	if n == nil {
		return
	}
	var r reply
	if json.Unmarshal([]byte(C.GoString(raw)), &r) != nil {
		return
	}
	if ch, ok := n.pending.LoadAndDelete(r.ID); ok {
		ch.(chan reply) <- r
	}
}

//export NiomaRevoke
func NiomaRevoke(id *C.char) {
	if n := current.Load(); n != nil {
		n.transport.revokeDevice(C.GoString(id))
	}
}
func main() {}
