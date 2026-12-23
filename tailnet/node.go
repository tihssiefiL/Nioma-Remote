// Package tailnet owns an opt-in, application-only Tailscale node.
package tailnet

import (
	"context"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"tailscale.com/tsnet"
	"tailscale.com/types/logger"
	"time"
)

type Status struct {
	State string `json:"state"`
	URL   string `json:"url,omitempty"`
	IP    string `json:"ip,omitempty"`
}

func LoginURL(raw string) string {
	u, err := url.Parse(raw)
	if err != nil || u.Scheme != "https" || u.Host != "login.tailscale.com" || u.User != nil || !strings.HasPrefix(u.Path, "/a/") {
		return ""
	}
	return raw
}

type Node struct {
	desktops []Peer
	phones   []Peer
	mu       sync.RWMutex
	status   Status
	server   *tsnet.Server
	cancel   context.CancelFunc
	done     chan struct{}
}

func (n *Node) Status() Status        { n.mu.RLock(); defer n.mu.RUnlock(); return n.status }
func (n *Node) Server() *tsnet.Server { return n.server }
func (n *Node) Close()                { n.cancel(); <-n.done }
func Start(dir, name string) *Node {
	ctx, cancel := context.WithCancel(context.Background())
	s := &tsnet.Server{Dir: filepath.Join(dir, "tailscale"), Hostname: name, ControlURL: "https://controlplane.tailscale.com", UserLogf: logger.Discard, Logf: logger.Discard}
	n := &Node{server: s, status: Status{State: "connecting"}, cancel: cancel, done: make(chan struct{})}
	go func() {
		defer close(n.done)
		if os.MkdirAll(s.Dir, 0700) != nil {
			n.mu.Lock()
			n.status = Status{State: "error"}
			n.mu.Unlock()
			return
		}
		client, err := s.LocalClient()
		if err != nil {
			n.mu.Lock()
			n.status = Status{State: "error"}
			n.mu.Unlock()
			return
		}
		defer s.Close()
		tick := time.NewTicker(2 * time.Second)
		defer tick.Stop()
		for {
			poll, c := context.WithTimeout(ctx, 4*time.Second)
			st, e := client.Status(poll)
			c()
			status := Status{State: "connecting"}
			if e != nil {
				status.State = "error"
			} else {
				switch st.BackendState {
				case "Running":
					for _, ip := range st.TailscaleIPs {
						if ip.Is4() {
							status = Status{State: "online", IP: ip.String()}
							break
						}
					}
				case "NeedsLogin":
					if link := LoginURL(st.AuthURL); link != "" {
						status = Status{State: "login", URL: link}
					}
				case "NeedsMachineAuth":
					status.State = "approval"
				}
			}
			var desktopPeers, phonePeers []Peer
			if status.State == "online" {
				desktopPeers = desktops(st)
				phonePeers = phones(st)
			}
			n.mu.Lock()
			n.desktops, n.phones, n.status = desktopPeers, phonePeers, status
			n.mu.Unlock()
			select {
			case <-ctx.Done():
				return
			case <-tick.C:
			}
		}
	}()
	return n
}
