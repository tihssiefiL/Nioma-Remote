package main

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"errors"
	"io"
	"log"
	"net"
	"net/http"
	"strings"
	"sync"
	"time"
)

const (
	maxBodyBytes      = 64 << 10
	pendingTLSSeconds = 10 * 60
)

type pendingTLSKey struct {
	PublicKeyPEM string
	ExpiresAt    time.Time
}

// Transport handles mobile HTTPS only on a tsnet listener.
// 安全边界：
//   - 只代理三个固定路由，不暴露 Nioma 其他接口；
//   - 配对前不要求客户端证书（只允许 /v1/pair 与 /v1/pair/status，配对本身由一次性码 + 签名校验）；
//   - 桌面确认配对后，按手机提供的 ECDSA P-256 公钥签发客户端证书（CN=设备 ID）；
//   - /v1/rpc 必须带有效客户端证书，且请求体的 deviceId 必须与证书 CN 一致；
//   - Nioma 返回设备已撤销时立即断开该设备的现有连接。
type Transport struct {
	dispatch      func(context.Context, string, []byte) (int, []byte, error)
	certs         *certStore
	logger        *log.Logger
	port          int
	mu            sync.Mutex
	pendingTLS    map[string]pendingTLSKey
	revoked       map[string]bool
	conns         map[net.Conn]string
	connsByDevice map[string]map[net.Conn]struct{}
}

func newTransport(certs *certStore, dispatch func(context.Context, string, []byte) (int, []byte, error)) *Transport {
	return &Transport{dispatch: dispatch, certs: certs, logger: log.New(io.Discard, "", 0), port: 17892, pendingTLS: map[string]pendingTLSKey{}, revoked: map[string]bool{}, conns: map[net.Conn]string{}, connsByDevice: map[string]map[net.Conn]struct{}{}}
}

/* ------------------------------ HTTP 路由 ------------------------------ */

func (b *Transport) handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/v1/pair", b.handlePair)
	mux.HandleFunc("/v1/pair/status", b.handlePairStatus)
	mux.HandleFunc("/v1/rpc", b.handleRPC)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			w.Header().Set("Allow", http.MethodPost)
			writeTransportError(w, http.StatusMethodNotAllowed, "REMOTE_INVALID_INPUT", "只支持 POST")
			return
		}
		mux.ServeHTTP(w, r)
	})
}

func writeTransportJSON(w http.ResponseWriter, status int, payload any) {
	body, err := json.Marshal(payload)
	if err != nil {
		status = http.StatusInternalServerError
		body = []byte(`{"ok":false,"error":{"code":"REMOTE_INVALID_INPUT","message":"响应序列化失败"}}`)
	}
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_, _ = w.Write(body)
}

func writeTransportError(w http.ResponseWriter, status int, code, message string) {
	writeTransportJSON(w, status, map[string]any{
		"ok":    false,
		"error": map[string]string{"code": code, "message": message},
	})
}

func relayResponse(w http.ResponseWriter, status int, body []byte) {
	if status == 0 {
		status = http.StatusBadGateway
	}
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_, _ = w.Write(body)
}

func readLimitedBody(r *http.Request) ([]byte, error) {
	data, err := io.ReadAll(io.LimitReader(r.Body, maxBodyBytes+1))
	if err != nil {
		return nil, err
	}
	if len(data) > maxBodyBytes {
		return nil, errors.New("请求体超过大小上限")
	}
	return data, nil
}

func (b *Transport) writeDispatchFailure(w http.ResponseWriter, err error) {
	b.logger.Printf("[warn] 无法连接 Nioma：%v", err)
	writeTransportError(w, http.StatusServiceUnavailable, "REMOTE_BRIDGE_OFFLINE", "电脑端暂时无法处理请求")
}

/* -------------------------------- 配对 -------------------------------- */

type pairRequest struct {
	SessionID       string `json:"sessionId"`
	Code            string `json:"code"`
	Name            string `json:"name"`
	PublicKey       string `json:"publicKey"`
	Signature       string `json:"signature"`
	TLSPublicKeyPEM string `json:"tlsPublicKeyPem"`
}

func pendingTLSKeyOf(sessionID, publicKey string) string {
	return sessionID + "|" + publicKey
}

func (b *Transport) rememberPendingTLS(sessionID, publicKey, pemText string) {
	now := time.Now()
	key := pendingTLSKeyOf(sessionID, publicKey)
	b.mu.Lock()
	for k, entry := range b.pendingTLS {
		if now.After(entry.ExpiresAt) {
			delete(b.pendingTLS, k)
		}
	}
	b.pendingTLS[key] = pendingTLSKey{
		PublicKeyPEM: pemText,
		ExpiresAt:    now.Add(pendingTLSSeconds * time.Second),
	}
	b.mu.Unlock()
}

func (b *Transport) takePendingTLS(sessionID, publicKey string) (string, bool) {
	key := pendingTLSKeyOf(sessionID, publicKey)
	b.mu.Lock()
	defer b.mu.Unlock()
	entry, ok := b.pendingTLS[key]
	if !ok {
		return "", false
	}
	delete(b.pendingTLS, key)
	if time.Now().After(entry.ExpiresAt) {
		return "", false
	}
	return entry.PublicKeyPEM, true
}

// handlePair：保存手机附带的 TLS 公钥（不转发给 Nioma），把配对请求原样转发到 /remote/pair。
func (b *Transport) handlePair(w http.ResponseWriter, r *http.Request) {
	raw, err := readLimitedBody(r)
	if err != nil {
		writeTransportError(w, http.StatusBadRequest, "REMOTE_INVALID_INPUT", "请求体不合法")
		return
	}
	var input pairRequest
	if err := json.Unmarshal(raw, &input); err != nil {
		writeTransportError(w, http.StatusBadRequest, "REMOTE_INVALID_INPUT", "请求体不是合法 JSON")
		return
	}
	if input.SessionID != "" && input.PublicKey != "" && strings.TrimSpace(input.TLSPublicKeyPEM) != "" {
		b.rememberPendingTLS(input.SessionID, input.PublicKey, input.TLSPublicKeyPEM)
	}
	forwarded, err := json.Marshal(map[string]string{
		"sessionId": input.SessionID,
		"code":      input.Code,
		"name":      input.Name,
		"publicKey": input.PublicKey,
		"signature": input.Signature,
	})
	if err != nil {
		writeTransportError(w, http.StatusBadRequest, "REMOTE_INVALID_INPUT", "配对请求无法序列化")
		return
	}
	status, body, err := b.dispatch(r.Context(), "/pair", forwarded)
	if err != nil {
		b.writeDispatchFailure(w, err)
		return
	}
	relayResponse(w, status, body)
}

// handlePairStatus：转发手机对桌面确认结果的轮询；桌面确认后，用之前保存的 TLS 公钥签发客户端证书。
func (b *Transport) handlePairStatus(w http.ResponseWriter, r *http.Request) {
	raw, err := readLimitedBody(r)
	if err != nil {
		writeTransportError(w, http.StatusBadRequest, "REMOTE_INVALID_INPUT", "请求体不合法")
		return
	}
	var input struct {
		SessionID string `json:"sessionId"`
		PublicKey string `json:"publicKey"`
	}
	if err := json.Unmarshal(raw, &input); err != nil {
		writeTransportError(w, http.StatusBadRequest, "REMOTE_INVALID_INPUT", "请求体不是合法 JSON")
		return
	}
	if strings.TrimSpace(input.SessionID) == "" || strings.TrimSpace(input.PublicKey) == "" {
		writeTransportError(w, http.StatusBadRequest, "REMOTE_INVALID_INPUT", "缺少 sessionId 或 publicKey")
		return
	}
	payload, _ := json.Marshal(map[string]string{
		"sessionId": input.SessionID,
		"publicKey": input.PublicKey,
	})
	status, body, err := b.dispatch(r.Context(), "/pair/status", payload)
	if err != nil {
		b.writeDispatchFailure(w, err)
		return
	}
	if status != http.StatusOK {
		relayResponse(w, status, body)
		return
	}
	var resp struct {
		OK     bool                       `json:"ok"`
		Result map[string]json.RawMessage `json:"result"`
	}
	if err := json.Unmarshal(body, &resp); err != nil || !resp.OK || resp.Result == nil {
		relayResponse(w, status, body)
		return
	}
	var state string
	_ = json.Unmarshal(resp.Result["status"], &state)
	if state == "approved" {
		var deviceID string
		if devRaw, ok := resp.Result["device"]; ok {
			var device struct {
				ID string `json:"id"`
			}
			_ = json.Unmarshal(devRaw, &device)
			deviceID = device.ID
		}
		if deviceID != "" {
			if pubPEM, ok := b.takePendingTLS(input.SessionID, input.PublicKey); ok {
				certPEM, err := b.certs.issueClientCert([]byte(pubPEM), deviceID)
				if err != nil {
					b.logger.Printf("[warn] 签发设备客户端证书失败：%v", err)
				} else {
					encoded := string(certPEM)
					if rawCert, err := json.Marshal(encoded); err == nil {
						resp.Result["clientCertPem"] = rawCert
					}
				}
			}
		}
	}
	out, err := json.Marshal(map[string]any{"ok": true, "result": resp.Result})
	if err != nil {
		relayResponse(w, status, body)
		return
	}
	relayResponse(w, status, out)
}

/* ------------------------------ RPC 代理 ------------------------------- */

func (b *Transport) clientDeviceID(r *http.Request) string {
	if r.TLS == nil || len(r.TLS.PeerCertificates) == 0 {
		return ""
	}
	return strings.TrimSpace(r.TLS.PeerCertificates[0].Subject.CommonName)
}

func upstreamDeviceRevoked(body []byte) bool {
	var resp struct {
		OK    bool `json:"ok"`
		Error *struct {
			Code string `json:"code"`
		} `json:"error"`
	}
	if err := json.Unmarshal(body, &resp); err != nil {
		return false
	}
	if resp.OK || resp.Error == nil {
		return false
	}
	return resp.Error.Code == "REMOTE_DEVICE_UNKNOWN"
}

func (b *Transport) handleRPC(w http.ResponseWriter, r *http.Request) {
	deviceID := b.clientDeviceID(r)
	if deviceID == "" {
		writeTransportError(w, http.StatusUnauthorized, "REMOTE_DEVICE_UNKNOWN", "未提供有效的设备客户端证书")
		return
	}
	if b.isRevoked(deviceID) {
		writeTransportError(w, http.StatusUnauthorized, "REMOTE_DEVICE_UNKNOWN", "设备已撤销")
		return
	}
	raw, err := readLimitedBody(r)
	if err != nil {
		writeTransportError(w, http.StatusBadRequest, "REMOTE_INVALID_INPUT", "请求体不合法")
		return
	}
	var envelope struct {
		DeviceID string `json:"deviceId"`
	}
	if err := json.Unmarshal(raw, &envelope); err != nil {
		writeTransportError(w, http.StatusBadRequest, "REMOTE_INVALID_INPUT", "请求体不是合法 JSON")
		return
	}
	if envelope.DeviceID == "" || envelope.DeviceID != deviceID {
		writeTransportError(w, http.StatusForbidden, "REMOTE_DEVICE_MISMATCH", "请求中的设备身份与客户端证书不一致")
		return
	}
	status, body, err := b.dispatch(r.Context(), "", raw)
	if err != nil {
		b.writeDispatchFailure(w, err)
		return
	}
	if upstreamDeviceRevoked(body) {
		// 桌面已撤销该设备：记入撤销集合并断开它的其他连接；本次响应写完后再由
		// Connection: close 关闭当前连接，保证手机先拿到「设备已撤销」的回执。
		b.revokeDeviceExcept(deviceID, r.RemoteAddr)
		w.Header().Set("Connection", "close")
	}
	relayResponse(w, status, body)
}

func (b *Transport) isRevoked(deviceID string) bool {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.revoked[deviceID]
}

func (b *Transport) revokeDevice(deviceID string) {
	b.revokeDeviceExcept(deviceID, "")
}

// revokeDeviceExcept 把设备加入撤销集合并关闭它的现有连接；keepRemoteAddr 指定的
// 那条连接（正在写撤销回执的本次请求）留给 Connection: close 在响应后关闭。
func (b *Transport) revokeDeviceExcept(deviceID, keepRemoteAddr string) {
	b.mu.Lock()
	b.revoked[deviceID] = true
	tracked := b.connsByDevice[deviceID]
	conns := make([]net.Conn, 0, len(tracked))
	for conn := range tracked {
		delete(b.conns, conn)
		delete(tracked, conn)
		if keepRemoteAddr != "" && conn.RemoteAddr().String() == keepRemoteAddr {
			continue
		}
		conns = append(conns, conn)
	}
	if len(tracked) == 0 {
		delete(b.connsByDevice, deviceID)
	}
	b.mu.Unlock()
	for _, conn := range conns {
		_ = conn.Close()
	}
}

// connState 记录带客户端证书的 TLS 连接，在设备撤销时能立即关掉已有连接。
func (b *Transport) connState(conn net.Conn, state http.ConnState) {
	switch state {
	case http.StateActive:
		tlsConn, ok := conn.(*tls.Conn)
		if !ok {
			return
		}
		cs := tlsConn.ConnectionState()
		if len(cs.PeerCertificates) == 0 {
			return
		}
		cn := strings.TrimSpace(cs.PeerCertificates[0].Subject.CommonName)
		if cn == "" {
			return
		}
		b.mu.Lock()
		if _, tracked := b.conns[conn]; !tracked {
			b.conns[conn] = cn
			set := b.connsByDevice[cn]
			if set == nil {
				set = map[net.Conn]struct{}{}
				b.connsByDevice[cn] = set
			}
			set[conn] = struct{}{}
		}
		revoked := b.revoked[cn]
		b.mu.Unlock()
		if revoked {
			_ = conn.Close()
		}
	case http.StateClosed, http.StateHijacked:
		b.mu.Lock()
		if cn, ok := b.conns[conn]; ok {
			delete(b.conns, conn)
			if set := b.connsByDevice[cn]; set != nil {
				delete(set, conn)
				if len(set) == 0 {
					delete(b.connsByDevice, cn)
				}
			}
		}
		b.mu.Unlock()
	}
}

/* ------------------------------ TLS 与启动 ----------------------------- */

func (b *Transport) tlsConfig() *tls.Config {
	pool := x509.NewCertPool()
	pool.AddCert(b.certs.caCert)
	return &tls.Config{
		MinVersion:   tls.VersionTLS13,
		Certificates: []tls.Certificate{b.certs.serverCert},
		// 配对阶段客户端还没有证书：允许不提供；提供时必须是本 Transport CA 签发的设备证书。
		ClientAuth: tls.VerifyClientCertIfGiven,
		ClientCAs:  pool,
		VerifyConnection: func(state tls.ConnectionState) error {
			if len(state.PeerCertificates) == 0 {
				return nil
			}
			cn := strings.TrimSpace(state.PeerCertificates[0].Subject.CommonName)
			if cn != "" && b.isRevoked(cn) {
				return errors.New("设备已撤销")
			}
			return nil
		},
	}
}

func (b *Transport) newServer() *http.Server {
	return &http.Server{
		Handler:           b.handler(),
		ReadHeaderTimeout: 10 * time.Second,
		ReadTimeout:       30 * time.Second,
		WriteTimeout:      30 * time.Second,
		IdleTimeout:       60 * time.Second,
		ConnState:         b.connState,
		ErrorLog:          log.New(io.Discard, "", 0),
	}
}

func (b *Transport) serveListener(ctx context.Context, ln net.Listener) error {
	server := b.newServer()
	go func() {
		<-ctx.Done()
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = server.Shutdown(shutdownCtx)
	}()
	err := server.Serve(ln)
	if errors.Is(err, http.ErrServerClosed) {
		return nil
	}
	return err
}
