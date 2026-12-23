package main

import (
	"context"
	"encoding/base64"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"tailscale.com/net/netns"
	"tailscale.com/tsnet"
	"tailscale.com/tstest/integration"
	"tailscale.com/tstest/integration/testcontrol"
	"tailscale.com/types/logger"
)

func TestDartTunnel(t *testing.T) {
	lib := os.Getenv("NIOMA_PROBE_LIB")
	if lib == "" {
		t.Skip("set NIOMA_PROBE_LIB to the macOS probe dylib")
	}
	netns.SetEnabled(false)
	defer netns.SetEnabled(true)
	ctrl := &testcontrol.Server{DERPMap: integration.RunDERPAndSTUN(t, logger.Discard, "127.0.0.1"), Logf: logger.Discard}
	ctrl.HTTPTestServer = httptest.NewUnstartedServer(ctrl)
	ctrl.HTTPTestServer.Start()
	defer ctrl.HTTPTestServer.Close()
	url := ctrl.HTTPTestServer.URL
	ctx, cancel := context.WithTimeout(t.Context(), 45*time.Second)
	defer cancel()
	desktop := &tsnet.Server{Dir: t.TempDir(), Hostname: "nioma-desktop", ControlURL: url, Ephemeral: true}
	defer desktop.Close()
	if _, err := desktop.Up(ctx); err != nil {
		t.Fatal(err)
	}
	ip, _ := desktop.TailscaleIPs()
	ln, err := desktop.Listen("tcp", ":17892")
	if err != nil {
		t.Fatal(err)
	}
	server := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { fmt.Fprint(w, "nioma-ok") }))
	server.Listener.Close()
	server.Listener = ln
	server.StartTLS()
	defer server.Close()
	packages, _ := filepath.Abs("../../mobile/.dart_tool/package_config.json")
	cmd := exec.CommandContext(ctx, "dart", "--packages="+packages, "probe.dart", lib, t.TempDir(), strings.TrimPrefix(url, "http://"), netip.AddrPortFrom(ip, 17892).String(), base64.StdEncoding.EncodeToString(server.Certificate().Raw))
	cmd.Env = append(os.Environ(), "TS_NO_LOGS_NO_SUPPORT=true", "TS_AUTHKEY=", "TS_AUTH_KEY=")
	out, err := cmd.CombinedOutput()
	if err != nil || !strings.Contains(string(out), "nioma-ok") {
		t.Fatalf("%v: %s", err, out)
	}
}
