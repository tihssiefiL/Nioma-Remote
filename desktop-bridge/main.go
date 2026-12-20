package main

import (
	"context"
	"flag"
	"fmt"
	"log"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
)

func displayListen(listen string, port int) string {
	if strings.TrimSpace(listen) != "" {
		return listen
	}
	return fmt.Sprintf(":%d", port)
}

func main() {
	var (
		configDir   string
		token       string
		niomaURL    string
		port        int
		listen      string
		advertise   string
		showVersion bool
	)
	flag.StringVar(&configDir, "config-dir", defaultConfigDir(), "配置与证书目录")
	flag.StringVar(&token, "token", "", "Nioma「设置 → 远程连接」里生成的 Bridge Token（首次配置时提供）")
	flag.StringVar(&niomaURL, "url", "", "Nioma 本机远控地址，例如 http://127.0.0.1:17891/remote")
	flag.IntVar(&port, "port", 0, "手机直连端口（默认 17892）")
	flag.StringVar(&listen, "listen", "", "监听地址（默认 :端口）")
	flag.StringVar(&advertise, "advertise", "", "额外上报的地址，逗号分隔，如 192.168.1.20 或 mymac.local:17892")
	flag.BoolVar(&showVersion, "version", false, "打印版本后退出")
	flag.Parse()

	// 由 Nioma 托管启动时通过环境变量传 Token，避免出现在进程参数里。
	if strings.TrimSpace(token) == "" {
		token = strings.TrimSpace(os.Getenv("NIOMA_BRIDGE_TOKEN"))
	}

	if showVersion {
		fmt.Println("nioma-bridge", bridgeVersion)
		return
	}
	logger := log.New(os.Stderr, "[nioma-bridge] ", log.LstdFlags)

	cfg, err := loadConfig(configDir)
	if err != nil {
		logger.Fatalf("%v", err)
	}
	changed := false
	if strings.TrimSpace(token) != "" {
		cfg.BridgeToken = strings.TrimSpace(token)
		changed = true
	}
	if strings.TrimSpace(niomaURL) != "" {
		cfg.NiomaURL = strings.TrimSpace(niomaURL)
		changed = true
	}
	if port != 0 {
		if port < 1024 || port > 65535 {
			logger.Fatalf("端口需为 1024–65535：%d", port)
		}
		cfg.Port = port
		changed = true
	}
	var extra []string
	if strings.TrimSpace(advertise) != "" {
		for _, item := range strings.Split(advertise, ",") {
			if trimmed := strings.TrimSpace(item); trimmed != "" {
				extra = append(extra, trimmed)
			}
		}
		cfg.Advertise = extra
		changed = true
	}
	cfg = normalizeConfig(cfg)
	if changed {
		if err := cfg.save(configDir); err != nil {
			logger.Fatalf("保存配置失败：%v", err)
		}
	}
	if strings.TrimSpace(cfg.BridgeToken) == "" {
		fmt.Fprintln(os.Stderr, "还没有 Bridge Token。请先在 Nioma「设置 → 远程连接」生成 Bridge 凭据，然后运行：")
		fmt.Fprintf(os.Stderr, "  nioma-bridge -token <Bridge Token> [-url %s]\n", defaultNiomaURL)
		os.Exit(2)
	}
	if _, err := cfg.upstreamURL(""); err != nil {
		logger.Fatalf("%v", err)
	}

	certs, err := loadOrCreateCertStore(filepath.Join(configDir, "certs"))
	if err != nil {
		logger.Fatalf("初始化连接证书失败：%v", err)
	}
	if len(extra) == 0 {
		extra = cfg.Advertise
	}
	b := newBridge(cfg, certs, logger, extra, listen)

	if endpoints := detectEndpoints(cfg.Port, extra, certs.serverFingerprint); len(endpoints) == 0 {
		logger.Printf("未发现可上报的局域网 / Tailscale 地址；请让手机与电脑同处一个 Wi-Fi，或用 -advertise 手动指定地址")
	} else {
		for _, ep := range endpoints {
			logger.Printf("直连地址 [%s] %s", ep.Kind, ep.URL)
		}
	}
	logger.Printf("证书指纹 %s", certs.serverFingerprint)

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	go b.runHeartbeat(ctx)
	logger.Printf("Bridge %s 已启动，监听 %s，转发到 %s", bridgeVersion, displayListen(listen, cfg.Port), cfg.NiomaURL)
	if err := b.serve(ctx); err != nil {
		logger.Fatalf("服务退出：%v", err)
	}
	logger.Printf("已停止")
}
