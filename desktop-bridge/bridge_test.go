package main

import (
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

/* ----------------------------- 测试用 Nioma ----------------------------- */

type fakeCall struct {
	Path string
	Auth string
	Body string
}

type fakeNioma struct {
	t      *testing.T
	server *httptest.Server
	token  string

	mu         sync.Mutex
	calls      []fakeCall
	deviceIDs  []string
	pairState  string
	deviceID   string
	rpcRevoked bool
	rpcCalls   int
}

func newFakeNioma(t *testing.T) *fakeNioma {
	t.Helper()
	f := &fakeNioma{t: t, token: "test-bridge-token", pairState: "pending", deviceID: "rd-phone-1"}
	f.server = httptest.NewServer(http.HandlerFunc(f.handle))
	t.Cleanup(f.server.Close)
	return f
}

func (f *fakeNioma) setDeviceIDs(ids ...string) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.deviceIDs = append([]string(nil), ids...)
}

func (f *fakeNioma) approve(deviceID string) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.pairState = "approved"
	f.deviceID = deviceID
}

func (f *fakeNioma) setRPCRevoked(revoked bool) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.rpcRevoked = revoked
}

func (f *fakeNioma) callsTo(path string) []fakeCall {
	f.mu.Lock()
	defer f.mu.Unlock()
	var found []fakeCall
	for _, call := range f.calls {
		if call.Path == path {
			found = append(found, call)
		}
	}
	return found
}

func (f *fakeNioma) handle(w http.ResponseWriter, r *http.Request) {
	body, _ := io.ReadAll(r.Body)
	f.mu.Lock()
	f.calls = append(f.calls, fakeCall{Path: r.URL.Path, Auth: r.Header.Get("Authorization"), Body: string(body)})
	authOK := r.Header.Get("Authorization") == "Bearer "+f.token
	f.mu.Unlock()

	w.Header().Set("Content-Type", "application/json")
	if !authOK {
		w.WriteHeader(http.StatusUnauthorized)
		_, _ = w.Write([]byte(`{"ok":false,"error":{"code":"REMOTE_AUTH_FAILED","message":"Bridge 凭据无效或已撤销"}}`))
		return
	}
	switch r.URL.Path {
	case "/remote/bridge/heartbeat":
		f.mu.Lock()
		ids := append([]string(nil), f.deviceIDs...)
		f.mu.Unlock()
		raw, _ := json.Marshal(map[string]any{
			"ok":     true,
			"result": map[string]any{"serverTime": time.Now().UnixMilli(), "deviceIds": ids},
		})
		_, _ = w.Write(raw)
	case "/remote/pair":
		_, _ = w.Write([]byte(`{"ok":true,"result":{"requestId":"rpr-1","status":"pending_confirmation"}}`))
	case "/remote/pair/status":
		f.mu.Lock()
		state := f.pairState
		deviceID := f.deviceID
		f.mu.Unlock()
		if state == "approved" {
			raw, _ := json.Marshal(map[string]any{
				"ok": true,
				"result": map[string]any{
					"status": "approved",
					"device": map[string]any{
						"id":          deviceID,
						"name":        "测试手机",
						"projectIds":  []string{"p1"},
						"permissions": []string{"view", "submit", "cancel", "approve", "approveHighRisk"},
					},
				},
			})
			_, _ = w.Write(raw)
			return
		}
		_, _ = w.Write([]byte(`{"ok":true,"result":{"status":"pending"}}`))
	case "/remote":
		f.mu.Lock()
		revoked := f.rpcRevoked
		f.rpcCalls++
		f.mu.Unlock()
		if revoked {
			_, _ = w.Write([]byte(`{"ok":false,"error":{"code":"REMOTE_DEVICE_UNKNOWN","message":"设备未配对或已撤销"}}`))
			return
		}
		_, _ = w.Write([]byte(`{"ok":true,"result":{"echo":"ok"}}`))
	default:
		w.WriteHeader(http.StatusNotFound)
		_, _ = w.Write([]byte(`{"ok":false,"error":{"code":"REMOTE_INVALID_INPUT","message":"not found"}}`))
	}
}

/* ------------------------------ 测试工具 ------------------------------ */

func rootPool(certs *certStore) *x509.CertPool {
	pool := x509.NewCertPool()
	pool.AddCert(certs.caCert)
	return pool
}

func startBridge(t *testing.T, nioma *fakeNioma) (*Bridge, string, *certStore) {
	t.Helper()
	cfg := Config{NiomaURL: nioma.server.URL + "/remote", BridgeToken: nioma.token, Port: 17892}
	certs, err := loadOrCreateCertStore(t.TempDir())
	if err != nil {
		t.Fatalf("loadOrCreateCertStore: %v", err)
	}
	b := newBridge(cfg, certs, log.New(io.Discard, "", 0), nil, "127.0.0.1:0")
	ln, err := b.listen()
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() {
		defer close(done)
		_ = b.serveListener(ctx, ln)
	}()
	t.Cleanup(func() {
		cancel()
		select {
		case <-done:
		case <-time.After(3 * time.Second):
			t.Log("bridge server did not stop in time")
		}
	})
	b.port = ln.Addr().(*net.TCPAddr).Port
	return b, fmt.Sprintf("127.0.0.1:%d", b.port), certs
}

func plainClient(certs *certStore) *http.Client {
	return &http.Client{
		Timeout: 10 * time.Second,
		Transport: &http.Transport{TLSClientConfig: &tls.Config{
			RootCAs:    rootPool(certs),
			ServerName: "localhost",
			MinVersion: tls.VersionTLS13,
		}},
	}
}

func mtlsClient(certs *certStore, cert tls.Certificate) *http.Client {
	return &http.Client{
		Timeout: 10 * time.Second,
		Transport: &http.Transport{TLSClientConfig: &tls.Config{
			RootCAs:      rootPool(certs),
			ServerName:   "localhost",
			MinVersion:   tls.VersionTLS13,
			Certificates: []tls.Certificate{cert},
		}},
	}
}

func newECDSAKey(t *testing.T) *ecdsa.PrivateKey {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatalf("GenerateKey: %v", err)
	}
	return key
}

func publicKeyPEM(t *testing.T, key *ecdsa.PrivateKey) []byte {
	t.Helper()
	der, err := x509.MarshalPKIXPublicKey(&key.PublicKey)
	if err != nil {
		t.Fatalf("MarshalPKIXPublicKey: %v", err)
	}
	return pem.EncodeToMemory(&pem.Block{Type: "PUBLIC KEY", Bytes: der})
}

func privateKeyPEM(t *testing.T, key *ecdsa.PrivateKey) []byte {
	t.Helper()
	raw, err := encodeECKeyPEM(key)
	if err != nil {
		t.Fatalf("encodeECKeyPEM: %v", err)
	}
	return raw
}

func clientCertForTest(t *testing.T, certs *certStore, key *ecdsa.PrivateKey, deviceID string) tls.Certificate {
	t.Helper()
	certPEM, err := certs.issueClientCert(publicKeyPEM(t, key), deviceID)
	if err != nil {
		t.Fatalf("issueClientCert: %v", err)
	}
	pair, err := tls.X509KeyPair(certPEM, privateKeyPEM(t, key))
	if err != nil {
		t.Fatalf("X509KeyPair: %v", err)
	}
	return pair
}

func tryPost(client *http.Client, url string, payload any) (int, map[string]any, error) {
	data, err := json.Marshal(payload)
	if err != nil {
		return 0, nil, err
	}
	req, err := http.NewRequest(http.MethodPost, url, bytes.NewReader(data))
	if err != nil {
		return 0, nil, err
	}
	req.Header.Set("Content-Type", "application/json")
	resp, err := client.Do(req)
	if err != nil {
		return 0, nil, err
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(resp.Body)
	if err != nil {
		return resp.StatusCode, nil, err
	}
	var out map[string]any
	if err := json.Unmarshal(body, &out); err != nil {
		return resp.StatusCode, nil, fmt.Errorf("响应不是 JSON（HTTP %d）：%s", resp.StatusCode, string(body))
	}
	return resp.StatusCode, out, nil
}

func mustPost(t *testing.T, client *http.Client, url string, payload any) (int, map[string]any) {
	t.Helper()
	status, out, err := tryPost(client, url, payload)
	if err != nil {
		t.Fatalf("POST %s: %v", url, err)
	}
	return status, out
}

func errorCode(out map[string]any) string {
	errObj, _ := out["error"].(map[string]any)
	code, _ := errObj["code"].(string)
	return code
}

/* -------------------------------- 测试 -------------------------------- */

func TestTLS13OnlyAndFingerprint(t *testing.T) {
	nioma := newFakeNioma(t)
	_, addr, certs := startBridge(t, nioma)

	if _, err := tls.Dial("tcp", addr, &tls.Config{
		InsecureSkipVerify: true,
		MinVersion:         tls.VersionTLS12,
		MaxVersion:         tls.VersionTLS12,
	}); err == nil {
		t.Fatal("TLS 1.2 connection should be rejected")
	}

	conn, err := tls.Dial("tcp", addr, &tls.Config{
		RootCAs:    rootPool(certs),
		ServerName: "localhost",
		MinVersion: tls.VersionTLS13,
	})
	if err != nil {
		t.Fatalf("TLS 1.3 dial: %v", err)
	}
	defer conn.Close()
	state := conn.ConnectionState()
	if state.Version != tls.VersionTLS13 {
		t.Fatalf("expected TLS 1.3, got %x", state.Version)
	}
	if got := certificateFingerprint(state.PeerCertificates[0].Raw); got != certs.serverFingerprint {
		t.Fatalf("fingerprint mismatch: %s != %s", got, certs.serverFingerprint)
	}
}

func TestPairingIssuesMTLSCertAndRPCWorks(t *testing.T) {
	nioma := newFakeNioma(t)
	_, addr, certs := startBridge(t, nioma)
	base := "https://" + addr

	key := newECDSAKey(t)
	status, paired := mustPost(t, plainClient(certs), base+"/v1/pair", map[string]any{
		"sessionId":       "rs-1",
		"code":            "code-1",
		"name":            "测试手机",
		"publicKey":       "device-ed25519-pub",
		"signature":       "sig",
		"tlsPublicKeyPem": string(publicKeyPEM(t, key)),
	})
	if status != http.StatusOK || paired["ok"] != true {
		t.Fatalf("pair failed: %d %v", status, paired)
	}
	pairCalls := nioma.callsTo("/remote/pair")
	if len(pairCalls) != 1 {
		t.Fatalf("expected 1 upstream pair call, got %d", len(pairCalls))
	}
	if pairCalls[0].Auth != "Bearer "+nioma.token {
		t.Fatalf("unexpected upstream auth: %q", pairCalls[0].Auth)
	}
	var forwarded map[string]any
	if err := json.Unmarshal([]byte(pairCalls[0].Body), &forwarded); err != nil {
		t.Fatalf("forwarded pair body: %v", err)
	}
	if _, exists := forwarded["tlsPublicKeyPem"]; exists {
		t.Fatal("tlsPublicKeyPem must not be forwarded to Nioma")
	}
	if forwarded["sessionId"] != "rs-1" || forwarded["code"] != "code-1" {
		t.Fatalf("pair body not forwarded: %v", forwarded)
	}

	// 桌面还未确认：手机轮询拿到 pending，且没有客户端证书
	_, pending := mustPost(t, plainClient(certs), base+"/v1/pair/status", map[string]any{
		"sessionId": "rs-1",
		"publicKey": "device-ed25519-pub",
	})
	result, _ := pending["result"].(map[string]any)
	if result["status"] != "pending" {
		t.Fatalf("expected pending, got %v", pending)
	}
	if _, exists := result["clientCertPem"]; exists {
		t.Fatal("client cert must not be issued before desktop approval")
	}

	// 桌面确认后：返回设备信息并签发客户端证书（CN = 设备 ID，由 Bridge CA 签发）
	nioma.approve("rd-phone-1")
	_, approved := mustPost(t, plainClient(certs), base+"/v1/pair/status", map[string]any{
		"sessionId": "rs-1",
		"publicKey": "device-ed25519-pub",
	})
	result, _ = approved["result"].(map[string]any)
	if result["status"] != "approved" {
		t.Fatalf("expected approved, got %v", approved)
	}
	certPEM, _ := result["clientCertPem"].(string)
	if certPEM == "" {
		t.Fatal("expected clientCertPem after approval")
	}
	parsed, err := parseCertPEM([]byte(certPEM))
	if err != nil {
		t.Fatalf("parse client cert: %v", err)
	}
	if parsed.Subject.CommonName != "rd-phone-1" {
		t.Fatalf("client cert CN = %q, want rd-phone-1", parsed.Subject.CommonName)
	}
	if err := certs.verifyDeviceCert(parsed); err != nil {
		t.Fatalf("client cert not signed by bridge CA: %v", err)
	}

	tlsCert, err := tls.X509KeyPair([]byte(certPEM), privateKeyPEM(t, key))
	if err != nil {
		t.Fatalf("X509KeyPair: %v", err)
	}
	secure := mtlsClient(certs, tlsCert)

	// 没有客户端证书的 /v1/rpc 被拒绝
	status, noCert := mustPost(t, plainClient(certs), base+"/v1/rpc", map[string]any{
		"deviceId": "rd-phone-1",
		"method":   "tasks/list",
	})
	if status != http.StatusUnauthorized || errorCode(noCert) != "REMOTE_DEVICE_UNKNOWN" {
		t.Fatalf("expected 401 REMOTE_DEVICE_UNKNOWN, got %d %v", status, noCert)
	}
	if len(nioma.callsTo("/remote")) != 0 {
		t.Fatal("request without client cert must not reach Nioma")
	}

	// mTLS + 证书 CN 与 deviceId 一致：正常转发并回传结果
	rpcPayload := map[string]any{"deviceId": "rd-phone-1", "method": "tasks/list", "requestId": "r1"}
	status, ok := mustPost(t, secure, base+"/v1/rpc", rpcPayload)
	if status != http.StatusOK || ok["ok"] != true {
		t.Fatalf("rpc failed: %d %v", status, ok)
	}
	rpcCalls := nioma.callsTo("/remote")
	if len(rpcCalls) != 1 || rpcCalls[0].Auth != "Bearer "+nioma.token {
		t.Fatalf("rpc not forwarded with token: %+v", rpcCalls)
	}
	if rpcCalls[0].Body != `{"deviceId":"rd-phone-1","method":"tasks/list","requestId":"r1"}` {
		t.Fatalf("rpc body altered: %s", rpcCalls[0].Body)
	}

	// 证书 CN 与请求体 deviceId 不一致：拒绝
	status, mismatch := mustPost(t, secure, base+"/v1/rpc", map[string]any{"deviceId": "rd-other"})
	if status != http.StatusForbidden || errorCode(mismatch) != "REMOTE_DEVICE_MISMATCH" {
		t.Fatalf("expected 403 REMOTE_DEVICE_MISMATCH, got %d %v", status, mismatch)
	}

	// 不是本 Bridge CA 签发的客户端证书：TLS 握手就失败
	other, err := loadOrCreateCertStore(t.TempDir())
	if err != nil {
		t.Fatalf("other certs: %v", err)
	}
	untrusted := clientCertForTest(t, other, newECDSAKey(t), "rd-phone-1")
	if _, _, err := tryPost(mtlsClient(certs, untrusted), base+"/v1/rpc", map[string]any{"deviceId": "rd-phone-1"}); err == nil {
		t.Fatal("client cert from a foreign CA must fail the TLS handshake")
	}
}

func TestHeartbeatReportsEndpointsAndRevokesMissingDevices(t *testing.T) {
	nioma := newFakeNioma(t)
	b, _, certs := startBridge(t, nioma)
	b.port = 19000
	b.advertise = []string{"192.168.1.20:19000", "https://100.101.102.103:19000"}
	nioma.setDeviceIDs("rd-a")

	if err := b.heartbeatOnce(context.Background()); err != nil {
		t.Fatalf("heartbeatOnce: %v", err)
	}
	beats := nioma.callsTo("/remote/bridge/heartbeat")
	if len(beats) != 1 || beats[0].Auth != "Bearer "+nioma.token {
		t.Fatalf("unexpected heartbeat calls: %+v", beats)
	}
	var beat struct {
		Version   string     `json:"version"`
		Endpoints []Endpoint `json:"endpoints"`
	}
	if err := json.Unmarshal([]byte(beats[0].Body), &beat); err != nil {
		t.Fatalf("heartbeat body: %v", err)
	}
	if beat.Version != bridgeVersion {
		t.Fatalf("version = %q", beat.Version)
	}
	foundLAN, foundTS := false, false
	for _, ep := range beat.Endpoints {
		if ep.CertFingerprint != certs.serverFingerprint {
			t.Fatalf("endpoint fingerprint = %q, want %q", ep.CertFingerprint, certs.serverFingerprint)
		}
		if ep.URL == "https://192.168.1.20:19000" && ep.Kind == "lan" {
			foundLAN = true
		}
		if ep.URL == "https://100.101.102.103:19000" && ep.Kind == "tailscale" {
			foundTS = true
		}
	}
	if !foundLAN || !foundTS {
		t.Fatalf("heartbeat endpoints missing LAN/Tailscale: %+v", beat.Endpoints)
	}

	// 设备从桌面消失：下一次心跳把它记为已撤销并断开现有连接
	conn := newConnForTest(t, b)
	b.mu.Lock()
	b.conns[conn] = "rd-a"
	b.connsByDevice["rd-a"] = map[net.Conn]struct{}{conn: {}}
	b.mu.Unlock()
	nioma.setDeviceIDs()
	if err := b.heartbeatOnce(context.Background()); err != nil {
		t.Fatalf("second heartbeatOnce: %v", err)
	}
	if !b.isRevoked("rd-a") {
		t.Fatal("rd-a should be marked revoked after disappearing from heartbeat")
	}
	if !conn.closed.Load() {
		t.Fatal("revoked device connection should be closed")
	}
}

// fakeConn 只用于验证撤销时会关闭被跟踪的连接。
type fakeConn struct {
	net.Conn
	closed atomic.Bool
}

func (c *fakeConn) Close() error {
	c.closed.Store(true)
	return nil
}

func (c *fakeConn) RemoteAddr() net.Addr {
	return &net.TCPAddr{IP: net.ParseIP("127.0.0.1"), Port: 1}
}

func newConnForTest(t *testing.T, _ *Bridge) *fakeConn {
	t.Helper()
	return &fakeConn{}
}

func TestUpstreamRevocationClosesConnectionAfterReply(t *testing.T) {
	nioma := newFakeNioma(t)
	_, addr, certs := startBridge(t, nioma)
	base := "https://" + addr
	key := newECDSAKey(t)
	cert := clientCertForTest(t, certs, key, "rd-revoked")
	secure := mtlsClient(certs, cert)

	// 先正常请求一次，建立可复用的 keep-alive 连接
	status, ok := mustPost(t, secure, base+"/v1/rpc", map[string]any{"deviceId": "rd-revoked"})
	if status != http.StatusOK || ok["ok"] != true {
		t.Fatalf("first rpc failed: %d %v", status, ok)
	}

	// Nioma 返回 REMOTE_DEVICE_UNKNOWN：回执先返回给手机，随后该设备被记为撤销
	nioma.setRPCRevoked(true)
	status, revoked := mustPost(t, secure, base+"/v1/rpc", map[string]any{"deviceId": "rd-revoked"})
	if status != http.StatusOK || errorCode(revoked) != "REMOTE_DEVICE_UNKNOWN" {
		t.Fatalf("expected relayed REMOTE_DEVICE_UNKNOWN, got %d %v", status, revoked)
	}

	// 后续新连接因证书已撤销在 TLS 握手被拒绝
	if _, _, err := tryPost(secure, base+"/v1/rpc", map[string]any{"deviceId": "rd-revoked"}); err == nil {
		t.Fatal("request after revocation should fail at TLS handshake")
	}

	// 其他设备不受影响
	healthy := clientCertForTest(t, certs, newECDSAKey(t), "rd-ok")
	nioma.setRPCRevoked(false)
	status, ok = mustPost(t, mtlsClient(certs, healthy), base+"/v1/rpc", map[string]any{"deviceId": "rd-ok"})
	if status != http.StatusOK || ok["ok"] != true {
		t.Fatalf("healthy device rpc failed: %d %v", status, ok)
	}
}

func TestDetectEndpointsWithAdvertise(t *testing.T) {
	eps := detectEndpoints(17892, []string{
		"192.168.1.20",
		"example.local:18000",
		"https://100.101.102.103:17892",
		"192.168.1.20",
	}, "fp")
	byURL := map[string]Endpoint{}
	dup := 0
	for _, ep := range eps {
		if _, exists := byURL[ep.URL]; exists {
			dup++
		}
		byURL[ep.URL] = ep
	}
	if dup != 0 {
		t.Fatalf("endpoints should be deduped, got duplicates: %d", dup)
	}
	wants := map[string]string{
		"https://192.168.1.20:17892":    "lan",
		"https://example.local:18000":   "lan",
		"https://100.101.102.103:17892": "tailscale",
	}
	for url, kind := range wants {
		ep, ok := byURL[url]
		if !ok {
			t.Fatalf("missing endpoint %s in %+v", url, eps)
		}
		if ep.Kind != kind || ep.CertFingerprint != "fp" {
			t.Fatalf("endpoint %s = %+v", url, ep)
		}
	}
}

func TestConfigRoundTripAndUpstreamURL(t *testing.T) {
	dir := t.TempDir()
	cfg, err := loadConfig(dir)
	if err != nil {
		t.Fatalf("loadConfig: %v", err)
	}
	if cfg.NiomaURL != defaultNiomaURL || cfg.Port != defaultPort || cfg.BridgeToken != "" {
		t.Fatalf("unexpected defaults: %+v", cfg)
	}
	cfg.BridgeToken = "tok"
	cfg.NiomaURL = "http://127.0.0.1:17891/remote"
	cfg.Port = 17900
	cfg.Advertise = []string{"192.168.0.5"}
	if err := cfg.save(dir); err != nil {
		t.Fatalf("save: %v", err)
	}
	loaded, err := loadConfig(dir)
	if err != nil {
		t.Fatalf("reload: %v", err)
	}
	if loaded.BridgeToken != "tok" || loaded.Port != 17900 || len(loaded.Advertise) != 1 {
		t.Fatalf("round trip mismatch: %+v", loaded)
	}
	url, err := loaded.upstreamURL("/pair")
	if err != nil || !strings.HasSuffix(url, "/remote/pair") {
		t.Fatalf("upstreamURL(/pair) = %q, %v", url, err)
	}
	bare := Config{NiomaURL: "http://127.0.0.1:17891"}
	if url, err := bare.upstreamURL(""); err != nil || url != "http://127.0.0.1:17891/remote" {
		t.Fatalf("upstreamURL default = %q, %v", url, err)
	}
	if _, err := (Config{NiomaURL: "ftp://host"}).upstreamURL(""); err == nil {
		t.Fatal("expected invalid scheme error")
	}
}
