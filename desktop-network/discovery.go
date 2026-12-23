package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"nioma-remote/tailnet"
	"time"
)

// This listener exists only inside the authenticated tsnet overlay. The LAN
// HTTPS server intentionally has no endpoint for obtaining a pairing challenge.
func (b *Transport) serveInvites(ctx context.Context, ln net.Listener, ip string) {
	defer ln.Close()
	stop := context.AfterFunc(ctx, func() { ln.Close() })
	defer stop()
	slots := make(chan struct{}, 4)
	for {
		c, err := ln.Accept()
		if err != nil {
			return
		}
		select {
		case slots <- struct{}{}:
			go func() { defer func() { <-slots }(); defer c.Close(); b.writeInvite(ctx, c, ip) }()
		default:
			c.Close()
		}
	}
}
func (b *Transport) writeInvite(ctx context.Context, c net.Conn, ip string) {
	c.SetDeadline(time.Now().Add(5 * time.Second))
	req := make([]byte, len(tailnet.Request))
	if _, err := io.ReadFull(c, req); err != nil || string(req) != tailnet.Request {
		return
	}
	ctx, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()
	status, data, err := b.dispatch(ctx, "/pair/invite", []byte("{}"))
	if err != nil || status != 200 {
		return
	}
	var envelope struct {
		OK     bool           `json:"ok"`
		Result map[string]any `json:"result"`
	}
	if json.Unmarshal(data, &envelope) != nil || !envelope.OK || envelope.Result == nil {
		return
	}
	envelope.Result["endpoints"] = []Endpoint{{Kind: "tailscale", URL: fmt.Sprintf("https://%s:%d", ip, b.port), CertFingerprint: b.certs.serverFingerprint}}
	_ = json.NewEncoder(c).Encode(envelope.Result)
}
