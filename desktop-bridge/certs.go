package main

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/base64"
	"encoding/pem"
	"errors"
	"fmt"
	"math/big"
	"net"
	"os"
	"path/filepath"
	"time"
)

// certStore 保存 Bridge 自己的身份证书：
//   - CA：首次运行时生成，用于给已配对设备签发客户端 TLS 证书；私钥只在本机（0600）。
//   - 服务器证书：手机配对二维码里固定的是它的 sha256(DER) 指纹。
//   - 设备客户端证书：桌面确认配对后，Bridge 按手机提供的 ECDSA P-256 公钥签发，
//     CN = 桌面设备 ID，用于 /v1/rpc 的 mTLS 客户端认证与撤销断开。
type certStore struct {
	dir               string
	caCert            *x509.Certificate
	caKey             *ecdsa.PrivateKey
	serverCert        tls.Certificate
	serverFingerprint string
}

func certificateFingerprint(der []byte) string {
	sum := sha256.Sum256(der)
	return base64.RawURLEncoding.EncodeToString(sum[:])
}

func loadOrCreateCertStore(dir string) (*certStore, error) {
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, err
	}
	store := &certStore{dir: dir}
	if err := store.ensureCA(); err != nil {
		return nil, err
	}
	if err := store.ensureServerCert(); err != nil {
		return nil, err
	}
	return store, nil
}

func parseCertPEM(raw []byte) (*x509.Certificate, error) {
	block, _ := pem.Decode(raw)
	if block == nil || block.Type != "CERTIFICATE" {
		return nil, errors.New("证书 PEM 格式无效")
	}
	return x509.ParseCertificate(block.Bytes)
}

func parseECKeyPEM(raw []byte) (*ecdsa.PrivateKey, error) {
	block, _ := pem.Decode(raw)
	if block == nil {
		return nil, errors.New("私钥 PEM 格式无效")
	}
	switch block.Type {
	case "EC PRIVATE KEY":
		return x509.ParseECPrivateKey(block.Bytes)
	case "PRIVATE KEY":
		key, err := x509.ParsePKCS8PrivateKey(block.Bytes)
		if err != nil {
			return nil, err
		}
		ec, ok := key.(*ecdsa.PrivateKey)
		if !ok {
			return nil, errors.New("私钥不是 ECDSA 密钥")
		}
		return ec, nil
	default:
		return nil, fmt.Errorf("不支持的私钥类型：%s", block.Type)
	}
}

func encodeCertPEM(der []byte) []byte {
	return pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})
}

func encodeECKeyPEM(key *ecdsa.PrivateKey) ([]byte, error) {
	der, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		return nil, err
	}
	return pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der}), nil
}

func randomSerial() (*big.Int, error) {
	return rand.Int(rand.Reader, new(big.Int).Lsh(big.NewInt(1), 128))
}

func writePrivateFile(path string, data []byte) error {
	return os.WriteFile(path, data, 0o600)
}

func (s *certStore) ensureCA() error {
	certPath := filepath.Join(s.dir, "ca.pem")
	keyPath := filepath.Join(s.dir, "ca-key.pem")
	if certRaw, err := os.ReadFile(certPath); err == nil {
		if keyRaw, err := os.ReadFile(keyPath); err == nil {
			cert, certErr := parseCertPEM(certRaw)
			key, keyErr := parseECKeyPEM(keyRaw)
			if certErr == nil && keyErr == nil {
				s.caCert = cert
				s.caKey = key
				return nil
			}
		}
	}
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return err
	}
	serial, err := randomSerial()
	if err != nil {
		return err
	}
	now := time.Now()
	tmpl := &x509.Certificate{
		SerialNumber:          serial,
		Subject:               pkix.Name{CommonName: "Nioma Desktop Bridge CA", Organization: []string{"Nioma"}},
		NotBefore:             now.Add(-time.Hour),
		NotAfter:              now.AddDate(5, 0, 0),
		KeyUsage:              x509.KeyUsageCertSign | x509.KeyUsageCRLSign | x509.KeyUsageDigitalSignature,
		BasicConstraintsValid: true,
		IsCA:                  true,
		MaxPathLen:            0,
		MaxPathLenZero:        true,
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &key.PublicKey, key)
	if err != nil {
		return err
	}
	keyPEM, err := encodeECKeyPEM(key)
	if err != nil {
		return err
	}
	cert, err := x509.ParseCertificate(der)
	if err != nil {
		return err
	}
	if err := writePrivateFile(keyPath, keyPEM); err != nil {
		return err
	}
	if err := os.WriteFile(certPath, encodeCertPEM(der), 0o644); err != nil {
		return err
	}
	s.caCert = cert
	s.caKey = key
	return nil
}

func (s *certStore) ensureServerCert() error {
	certPath := filepath.Join(s.dir, "server.pem")
	keyPath := filepath.Join(s.dir, "server-key.pem")
	if certRaw, err := os.ReadFile(certPath); err == nil {
		if keyRaw, err := os.ReadFile(keyPath); err == nil {
			pair, pairErr := tls.X509KeyPair(certRaw, keyRaw)
			if pairErr == nil && len(pair.Certificate) > 0 {
				s.serverCert = pair
				s.serverFingerprint = certificateFingerprint(pair.Certificate[0])
				return nil
			}
		}
	}
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return err
	}
	serial, err := randomSerial()
	if err != nil {
		return err
	}
	now := time.Now()
	hostname, _ := os.Hostname()
	dnsNames := []string{"localhost"}
	if hostname != "" && hostname != "localhost" {
		dnsNames = append(dnsNames, hostname)
	}
	tmpl := &x509.Certificate{
		SerialNumber:          serial,
		Subject:               pkix.Name{CommonName: "Nioma Desktop Bridge", Organization: []string{"Nioma"}},
		NotBefore:             now.Add(-time.Hour),
		NotAfter:              now.AddDate(5, 0, 0),
		KeyUsage:              x509.KeyUsageDigitalSignature,
		ExtKeyUsage:           []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		BasicConstraintsValid: true,
		DNSNames:              dnsNames,
		IPAddresses:           []net.IP{net.ParseIP("127.0.0.1"), net.ParseIP("::1")},
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, s.caCert, &key.PublicKey, s.caKey)
	if err != nil {
		return err
	}
	keyPEM, err := encodeECKeyPEM(key)
	if err != nil {
		return err
	}
	certPEM := encodeCertPEM(der)
	if err := writePrivateFile(keyPath, keyPEM); err != nil {
		return err
	}
	if err := os.WriteFile(certPath, certPEM, 0o644); err != nil {
		return err
	}
	pair, err := tls.X509KeyPair(certPEM, keyPEM)
	if err != nil {
		return err
	}
	s.serverCert = pair
	s.serverFingerprint = certificateFingerprint(der)
	return nil
}

// issueClientCert 用 Bridge CA 给手机提供的 ECDSA P-256 公钥签发客户端证书，CN 为桌面设备 ID。
func (s *certStore) issueClientCert(publicKeyPEM []byte, deviceID string) ([]byte, error) {
	if deviceID == "" {
		return nil, errors.New("设备 ID 为空")
	}
	block, _ := pem.Decode(publicKeyPEM)
	if block == nil || block.Type != "PUBLIC KEY" {
		return nil, errors.New("客户端 TLS 公钥需为 PUBLIC KEY PEM")
	}
	pub, err := x509.ParsePKIXPublicKey(block.Bytes)
	if err != nil {
		return nil, fmt.Errorf("解析客户端 TLS 公钥失败：%w", err)
	}
	ecPub, ok := pub.(*ecdsa.PublicKey)
	if !ok || ecPub.Curve != elliptic.P256() {
		return nil, errors.New("客户端 TLS 公钥需为 ECDSA P-256")
	}
	serial, err := randomSerial()
	if err != nil {
		return nil, err
	}
	now := time.Now()
	tmpl := &x509.Certificate{
		SerialNumber:          serial,
		Subject:               pkix.Name{CommonName: deviceID, Organization: []string{"Nioma Remote Device"}},
		NotBefore:             now.Add(-5 * time.Minute),
		NotAfter:              now.AddDate(1, 0, 0),
		KeyUsage:              x509.KeyUsageDigitalSignature,
		ExtKeyUsage:           []x509.ExtKeyUsage{x509.ExtKeyUsageClientAuth},
		BasicConstraintsValid: true,
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, s.caCert, ecPub, s.caKey)
	if err != nil {
		return nil, err
	}
	return encodeCertPEM(der), nil
}

// verifyDeviceCert 校验一个客户端证书是否由本 Bridge CA 签发且未过期（用于测试与诊断）。
func (s *certStore) verifyDeviceCert(cert *x509.Certificate) error {
	pool := x509.NewCertPool()
	pool.AddCert(s.caCert)
	_, err := cert.Verify(x509.VerifyOptions{
		Roots:     pool,
		KeyUsages: []x509.ExtKeyUsage{x509.ExtKeyUsageClientAuth},
	})
	return err
}
