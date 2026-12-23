//go:build darwin && !ios

package main

import (
	"context"
	"golang.org/x/net/http/httpproxy"
	"net"
	"net/url"
	"os/exec"
	"strconv"
	"strings"
	"sync"
	"tailscale.com/net/tshttpproxy"
	"time"
)

// tsnet does not read macOS system proxy settings by default. Follow local
// proxy changes without changing the Bridge HTTP transport or the host OS.
func init() {
	var mu sync.Mutex
	var until time.Time
	var lookup func(*url.URL) (*url.URL, error)
	_ = tshttpproxy.SetProxyFunc(func(u *url.URL) (*url.URL, error) {
		mu.Lock()
		defer mu.Unlock()
		if time.Now().After(until) {
			cfg := httpproxy.FromEnvironment()
			if cfg.HTTPSProxy == "" {
				ctx, cancel := context.WithTimeout(context.Background(), time.Second)
				defer cancel()
				if out, e := exec.CommandContext(ctx, "/usr/sbin/scutil", "--proxy").Output(); e == nil {
					cfg.HTTPSProxy = localProxy(string(out))
				}
			}
			lookup = cfg.ProxyFunc()
			until = time.Now().Add(30 * time.Second)
		}
		return lookup(u)
	})
}
func localProxy(raw string) string {
	settings := map[string]string{}
	for _, line := range strings.Split(raw, "\n") {
		if k, v, ok := strings.Cut(line, " : "); ok {
			settings[strings.TrimSpace(k)] = strings.TrimSpace(v)
		}
	}
	host := settings["HTTPSProxy"]
	port, err := strconv.Atoi(settings["HTTPSPort"])
	if settings["HTTPSEnable"] != "1" || !net.ParseIP(host).IsLoopback() || err != nil || port < 1 || port > 65535 {
		return ""
	}
	return "http://" + net.JoinHostPort(host, strconv.Itoa(port))
}
