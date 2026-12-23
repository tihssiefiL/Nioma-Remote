package main

// Android restricts net.Interfaces for application UIDs. Use the SDK's
// route-based interface fallback in this application-only network.
import _ "tailscale.com/feature/androidbin"
