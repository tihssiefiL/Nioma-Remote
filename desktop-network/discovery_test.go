package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"nioma-remote/tailnet"
	"testing"
)

func TestInviteOnlyThroughDedicatedListener(t *testing.T) {
	n := newFakeNioma(t)
	b, _, certs := startTransport(t, n)
	w := httptest.NewRecorder()
	b.handler().ServeHTTP(w, httptest.NewRequest(http.MethodPost, "/v1/pair/invite", nil))
	if w.Code == 200 || len(n.callsTo("/remote/pair/invite")) != 0 {
		t.Fatal("invite exposed to LAN")
	}
	a, c := net.Pipe()
	defer c.Close()
	go func() { defer a.Close(); b.writeInvite(context.Background(), a, "100.65.1.3") }()
	if _, e := io.WriteString(c, tailnet.Request); e != nil {
		t.Fatal(e)
	}
	var reply struct {
		SessionID string
		Endpoints []Endpoint
	}
	if err := json.NewDecoder(c).Decode(&reply); err != nil {
		t.Fatal(err)
	}
	if reply.SessionID != "tn-test" || len(reply.Endpoints) != 1 || reply.Endpoints[0].URL != fmt.Sprintf("https://100.65.1.3:%d", b.port) || reply.Endpoints[0].CertFingerprint != certs.serverFingerprint {
		t.Fatal("incorrect invitation")
	}
}
