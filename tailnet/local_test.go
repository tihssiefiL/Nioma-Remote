package tailnet

import (
	"context"
	"io"
	"net/http/httptest"
	"tailscale.com/net/netns"
	"tailscale.com/tsnet"
	"tailscale.com/tstest/integration"
	"tailscale.com/tstest/integration/testcontrol"
	"tailscale.com/types/logger"
	"testing"
	"time"
)

func TestLocalDiscovery(t *testing.T) {
	netns.SetEnabled(false)
	defer netns.SetEnabled(true)
	ctrl := &testcontrol.Server{AllOnline: true, DERPMap: integration.RunDERPAndSTUN(t, logger.Discard, "127.0.0.1"), Logf: logger.Discard, MagicDNSDomain: "nioma.test"}
	ctrl.HTTPTestServer = httptest.NewUnstartedServer(ctrl)
	ctrl.HTTPTestServer.Start()
	defer ctrl.HTTPTestServer.Close()
	ctx, cancel := context.WithTimeout(t.Context(), 25*time.Second)
	defer cancel()
	newNode := func(name string) *tsnet.Server {
		s := &tsnet.Server{Dir: t.TempDir(), Hostname: name, ControlURL: ctrl.HTTPTestServer.URL, Ephemeral: true, UserLogf: logger.Discard, Logf: logger.Discard}
		t.Cleanup(func() { s.Close() })
		if _, e := s.Up(ctx); e != nil {
			t.Fatal(e)
		}
		return s
	}
	desktop := newNode("nioma-desktop")
	ln, e := desktop.Listen("tcp", ":"+DiscoveryPort)
	if e != nil {
		t.Fatal(e)
	}
	defer ln.Close()
	go func() {
		c, err := ln.Accept()
		if err != nil {
			return
		}
		defer c.Close()
		buf := make([]byte, len(Request))
		if _, err = io.ReadFull(c, buf); err == nil && string(buf) == Request {
			io.WriteString(c, `{"sessionId":"tn-test"}`)
		}
	}()
	phone := newNode("nioma-phone")
	client, _ := phone.LocalClient()
	for i := 0; i < 40; i++ {
		st, e := client.Status(ctx)
		if e != nil {
			t.Fatal(e)
		}
		peers := desktops(st)
		if len(peers) == 1 {
			n := &Node{server: phone, desktops: peers}
			if data, reason := n.Invite(peers[0].IP); reason != "" || string(data) != `{"sessionId":"tn-test"}` {
				t.Fatal("no invite")
			}
			return
		}
		if i == 39 {
			for _, p := range st.Peer {
				t.Log(p.HostName, p.Online, p.DNSName)
			}
		}
		time.Sleep(time.Millisecond * 250)
	}
	t.Fatal("no desktop")
}
