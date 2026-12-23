package tailnet

import (
	"net/netip"
	"tailscale.com/ipn/ipnstate"
	"tailscale.com/types/key"
	"testing"
	"time"
)

func TestDirectory(t *testing.T) {
	st := &ipnstate.Status{Peer: map[key.NodePublic]*ipnstate.PeerStatus{}}
	for _, p := range []struct {
		name, ip string
		online   bool
	}{{"nioma-desktop", "100.75.4.9", true}, {"other", "100.70.4.1", true}, {"nioma-desktop", "100.90.1.1", false}, {"nioma-desktop", "192.168.1.1", true}} {
		st.Peer[key.NewNode().Public()] = &ipnstate.PeerStatus{HostName: p.name, DNSName: "studio.example.", Online: p.online, TailscaleIPs: []netip.Addr{netip.MustParseAddr(p.ip)}}
	}
	if got := desktops(st); len(got) != 1 || got[0].Name != "studio" || got[0].IP != "100.75.4.9" || got[0].Path.Mode != "unknown" {
		t.Fatal(got)
	}
	if data, reason := (&Node{}).Invite("100.64.0.1"); data != nil || reason != "peer_offline" {
		t.Fatal("unexpected invitation")
	}
}

func TestPeerPath(t *testing.T) {
	st := &ipnstate.Status{Peer: map[key.NodePublic]*ipnstate.PeerStatus{}}
	now := time.Now()
	add := func(hostname, dns, ip string, p ipnstate.PeerStatus) {
		p.HostName = hostname
		p.DNSName = dns
		p.Online = true
		p.TailscaleIPs = []netip.Addr{netip.MustParseAddr(ip)}
		st.Peer[key.NewNode().Public()] = &p
	}
	add("nioma-desktop", "studio.tail.ts.net.", "100.75.4.11", ipnstate.PeerStatus{
		LastHandshake: now, CurAddr: "192.168.1.20:41641", Relay: "hkg",
	})
	add("nioma-desktop", "lab.tail.ts.net.", "100.75.4.12", ipnstate.PeerStatus{
		LastHandshake: now, Relay: "hkg",
	})
	add("nioma-desktop", "relay.tail.ts.net.", "100.75.4.13", ipnstate.PeerStatus{
		LastHandshake: now, Relay: "hkg", PeerRelay: "100.64.0.9:41641:vni:1",
	})
	add("nioma-desktop", "idle.tail.ts.net.", "100.75.4.14", ipnstate.PeerStatus{Relay: "hkg"})
	add("nioma-phone", "nioma-phone.tail.ts.net.", "100.64.3.4", ipnstate.PeerStatus{
		LastHandshake: now, CurAddr: "203.0.113.5:41641",
	})
	add("nioma-phone-pixel-9", "nioma-phone-pixel-9.tail.ts.net.", "100.64.3.5", ipnstate.PeerStatus{
		LastHandshake: now, Relay: "hkg",
	})
	add("nioma-phoneevil", "nioma-phoneevil.tail.ts.net.", "100.64.3.6", ipnstate.PeerStatus{
		LastHandshake: now, CurAddr: "203.0.113.6:41641",
	})
	add("other", "other.tail.ts.net.", "100.75.4.15", ipnstate.PeerStatus{LastHandshake: now})

	byIP := map[string]Path{}
	for _, peer := range desktops(st) {
		byIP[peer.IP] = peer.Path
	}
	if got := byIP["100.75.4.11"]; got.Mode != "direct" || got.Addr != "192.168.1.20:41641" || got.Relay != "" {
		t.Fatalf("direct: %+v", got)
	}
	if got := byIP["100.75.4.12"]; got.Mode != "relay" || got.Relay != "hkg" || got.Addr != "" {
		t.Fatalf("relay: %+v", got)
	}
	if got := byIP["100.75.4.13"]; got.Mode != "peer_relay" || got.Addr != "100.64.0.9:41641:vni:1" {
		t.Fatalf("peer relay: %+v", got)
	}
	if got := byIP["100.75.4.14"]; got.Mode != "unknown" || got.Relay != "" {
		t.Fatalf("unknown: %+v", got)
	}
	if len(byIP) != 4 {
		t.Fatalf("unexpected desktops: %+v", byIP)
	}
	phonesFound := phones(st)
	if len(phonesFound) != 2 {
		t.Fatalf("phones: %+v", phonesFound)
	}
	if phonesFound[0].Name != "nioma-phone" || phonesFound[0].IP != "100.64.3.4" || phonesFound[0].Path.Mode != "direct" {
		t.Fatalf("phone direct: %+v", phonesFound[0])
	}
	if phonesFound[1].Name != "nioma-phone-pixel-9" || phonesFound[1].IP != "100.64.3.5" || phonesFound[1].Path.Mode != "relay" || phonesFound[1].Path.Relay != "hkg" {
		t.Fatalf("phone named: %+v", phonesFound[1])
	}
}

func TestPhoneHostname(t *testing.T) {
	for input, want := range map[string]string{
		"":                "nioma-phone",
		"Pixel 9 Pro XL":  "nioma-phone-pixel-9-pro-xl",
		"杨杨的 Pixel 9":     "nioma-phone-pixel-9",
		"杨杨的手机":           "nioma-phone",
		"yang's Phone_5G": "nioma-phone-yangs-phone-5g",
		"---":             "nioma-phone",
		"123456789012345678901234567890123456789012345678901234567890": "nioma-phone-123456789012345678901234567890123456789012345678",
	} {
		if got := PhoneHostname(input); got != want {
			t.Errorf("PhoneHostname(%q) = %q, want %q", input, got, want)
		}
		if len(PhoneHostname(input)) > 63 {
			t.Errorf("PhoneHostname(%q) too long", input)
		}
	}
}
