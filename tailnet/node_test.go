package tailnet

import "testing"

func TestLoginURL(t *testing.T) {
	for _, s := range []string{"http://login.tailscale.com/a/test", "https://login.tailscale.com.fake/a/test", "https://user@login.tailscale.com/a/test", "https://login.tailscale.com/other"} {
		if LoginURL(s) != "" {
			t.Fatal(s)
		}
	}
	if LoginURL("https://login.tailscale.com/a/test") == "" {
		t.Fatal("blocked official login")
	}
}
