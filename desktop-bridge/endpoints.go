package main

import (
	"net"
	"net/url"
	"strconv"
	"strings"
)

// Endpoint 是上报给 Nioma、并写入配对二维码的直连地址。
// certFingerprint 是 Bridge 服务器证书的 sha256(DER) base64url（无填充），手机据此固定连接。
type Endpoint struct {
	Kind            string `json:"kind"`
	URL             string `json:"url"`
	CertFingerprint string `json:"certFingerprint"`
}

func isTailscaleIPv4(ip net.IP) bool {
	v4 := ip.To4()
	return v4 != nil && v4[0] == 100 && v4[1] >= 64 && v4[1] <= 127
}

func isLANIPv4(ip net.IP) bool {
	v4 := ip.To4()
	if v4 == nil {
		return false
	}
	return ip.IsPrivate()
}

func endpointKind(host string) string {
	if ip := net.ParseIP(host); ip != nil && isTailscaleIPv4(ip) {
		return "tailscale"
	}
	return "lan"
}

// parseAdvertise 解析手工指定地址：host、host:port 或 https://host:port。
func parseAdvertise(entry string, defaultPort int) (host string, port int, ok bool) {
	entry = strings.TrimSpace(entry)
	if entry == "" {
		return "", 0, false
	}
	if strings.Contains(entry, "://") {
		u, err := url.Parse(entry)
		if err != nil || u.Hostname() == "" {
			return "", 0, false
		}
		p := defaultPort
		if ps := u.Port(); ps != "" {
			if n, err := strconv.Atoi(ps); err == nil && n > 0 && n < 65536 {
				p = n
			}
		}
		return u.Hostname(), p, true
	}
	if h, ps, err := net.SplitHostPort(entry); err == nil {
		n, err := strconv.Atoi(ps)
		if err != nil || n <= 0 || n >= 65536 {
			return "", 0, false
		}
		return h, n, true
	}
	return strings.Trim(entry, "[]"), defaultPort, true
}

// detectEndpoints 汇总可上报的直连地址：本机活跃网卡的局域网 / Tailscale IPv4，
// 加上显式 advertise 指定的地址（可指定主机名或覆盖端口）。结果按 URL 去重。
func detectEndpoints(port int, extra []string, fingerprint string) []Endpoint {
	seen := map[string]bool{}
	result := make([]Endpoint, 0, 4)
	add := func(host string, p int, kind string) {
		if host == "" || p <= 0 || p >= 65536 {
			return
		}
		u := "https://" + net.JoinHostPort(host, strconv.Itoa(p))
		if seen[u] {
			return
		}
		seen[u] = true
		result = append(result, Endpoint{Kind: kind, URL: u, CertFingerprint: fingerprint})
	}

	ifaces, err := net.Interfaces()
	if err == nil {
		for _, iface := range ifaces {
			if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 {
				continue
			}
			addrs, err := iface.Addrs()
			if err != nil {
				continue
			}
			for _, addr := range addrs {
				var ip net.IP
				switch v := addr.(type) {
				case *net.IPNet:
					ip = v.IP
				case *net.IPAddr:
					ip = v.IP
				}
				v4 := ip.To4()
				if v4 == nil {
					continue
				}
				if isTailscaleIPv4(v4) {
					add(v4.String(), port, "tailscale")
				} else if isLANIPv4(v4) {
					add(v4.String(), port, "lan")
				}
			}
		}
	}
	for _, entry := range extra {
		host, p, ok := parseAdvertise(entry, port)
		if !ok {
			continue
		}
		add(host, p, endpointKind(host))
	}
	return result
}
