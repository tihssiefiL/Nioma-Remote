package tailnet

import (
	"context"
	"encoding/json"
	"io"
	"net"
	"net/netip"
	"slices"
	"strings"
	"tailscale.com/ipn/ipnstate"
	"tailscale.com/util/dnsname"
	"time"
)

const DiscoveryPort = "17893"
const Request = "nioma-pair-v1\n"

// Peer 是内嵌网络里已上线的对端节点：手机端为电脑节点，电脑端为手机节点。
type Peer struct {
	Name string `json:"name"`
	IP   string `json:"ip"`
	Path Path   `json:"path"`
}

// Path 描述本机到对端的传输线路：direct（点对点直连）、relay（经 DERP 中继）、
// peer_relay（经其他节点中继）或 unknown（尚未完成握手，线路未知）。
type Path struct {
	Mode  string `json:"mode"`
	Addr  string `json:"addr,omitempty"`
	Relay string `json:"relay,omitempty"`
}

const (
	desktopHost = "nioma-desktop"
	phoneHost   = "nioma-phone"
)

var network = netip.MustParsePrefix("100.64.0.0/10")

// pathOf 按 Tailscale 状态字段判定线路（与官方 CLI status 的规则一致）：
// 有直连地址（CurAddr）即直连；否则按 PeerRelay / DERP Relay 判定中继。
// 尚未握手（LastHandshake 为零）时不做中继判断，避免把只登记了 DERP 家的对端当成中继。
func pathOf(p *ipnstate.PeerStatus) Path {
	if p == nil || p.LastHandshake.IsZero() {
		return Path{Mode: "unknown"}
	}
	switch {
	case p.CurAddr != "":
		return Path{Mode: "direct", Addr: p.CurAddr}
	case p.PeerRelay != "":
		return Path{Mode: "peer_relay", Addr: p.PeerRelay}
	case p.Relay != "":
		return Path{Mode: "relay", Relay: p.Relay}
	default:
		return Path{Mode: "unknown"}
	}
}

// Read the SDK's peer directory only. Do not probe any host until the user selects it.
func peersNamed(st *ipnstate.Status, match func(string) bool) []Peer {
	var out []Peer
	for _, p := range st.Peer {
		if p == nil || !p.Online || !match(p.HostName) {
			continue
		}
		name, _, _ := strings.Cut(p.DNSName, ".")
		if name == "" {
			name = p.HostName
		}
		for _, ip := range p.TailscaleIPs {
			if network.Contains(ip) {
				out = append(out, Peer{Name: name, IP: ip.String(), Path: pathOf(p)})
				break
			}
		}
	}
	slices.SortFunc(out, func(a, b Peer) int { return strings.Compare(a.IP, b.IP) })
	return out
}

// PhoneHostname 由手机名称生成内嵌网络节点的主机名：保留 nioma-phone 前缀供电脑端识别，
// 后缀只保留 DNS label 可用字符；没有可用字符（如纯中文名称）时退回固定的 nioma-phone。
func PhoneHostname(deviceName string) string {
	slug := dnsname.SanitizeHostname(deviceName)
	if len(slug) > 48 {
		slug = strings.TrimRight(slug[:48], "-")
	}
	if slug == "" {
		return phoneHost
	}
	return phoneHost + "-" + slug
}

func isPhoneHost(hostname string) bool {
	return hostname == phoneHost || strings.HasPrefix(hostname, phoneHost+"-")
}

func desktops(st *ipnstate.Status) []Peer {
	return peersNamed(st, func(hostname string) bool { return hostname == desktopHost })
}
func phones(st *ipnstate.Status) []Peer { return peersNamed(st, isPhoneHost) }

func (n *Node) Desktops() []Peer { n.mu.RLock(); defer n.mu.RUnlock(); return slices.Clone(n.desktops) }
func (n *Node) Phones() []Peer   { n.mu.RLock(); defer n.mu.RUnlock(); return slices.Clone(n.phones) }

func (n *Node) Invite(ip string) ([]byte, string) {
	if !slices.ContainsFunc(n.Desktops(), func(p Peer) bool { return p.IP == ip }) {
		return nil, "peer_offline"
	}
	ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
	defer cancel()
	conn, err := n.server.Dial(ctx, "tcp", net.JoinHostPort(ip, DiscoveryPort))
	if err != nil {
		return nil, "dial_failed"
	}
	defer conn.Close()
	conn.SetDeadline(time.Now().Add(5 * time.Second))
	if _, err = io.WriteString(conn, Request); err != nil {
		return nil, "write_failed"
	}
	data, err := io.ReadAll(io.LimitReader(conn, 16384))
	if err != nil {
		return nil, "read_failed"
	}
	if len(data) == 0 {
		return nil, "no_reply"
	}
	if !json.Valid(data) {
		return nil, "invalid_json"
	}
	return data, ""
}
