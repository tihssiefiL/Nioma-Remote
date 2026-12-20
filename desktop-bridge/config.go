package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"strings"
)

const bridgeVersion = "0.1.0"

const (
	defaultNiomaURL = "http://127.0.0.1:17891/remote"
	defaultPort     = 17892
)

// Config 是 Bridge 的持久配置：Nioma 本机远控地址、Bridge Token、监听端口与额外上报地址。
// Token 只存在本机配置文件（0600），不从命令行以外的地方打印。
type Config struct {
	NiomaURL    string   `json:"niomaUrl"`
	BridgeToken string   `json:"bridgeToken"`
	Port        int      `json:"port"`
	Advertise   []string `json:"advertise,omitempty"`
}

func defaultConfig() Config {
	return Config{NiomaURL: defaultNiomaURL, Port: defaultPort}
}

func defaultConfigDir() string {
	if dir, err := os.UserConfigDir(); err == nil && dir != "" {
		return filepath.Join(dir, "nioma-bridge")
	}
	return ".nioma-bridge"
}

func configPath(dir string) string {
	return filepath.Join(dir, "config.json")
}

func normalizeConfig(cfg Config) Config {
	if strings.TrimSpace(cfg.NiomaURL) == "" {
		cfg.NiomaURL = defaultNiomaURL
	}
	if cfg.Port == 0 {
		cfg.Port = defaultPort
	}
	return cfg
}

func loadConfig(dir string) (Config, error) {
	cfg := defaultConfig()
	raw, err := os.ReadFile(configPath(dir))
	if errors.Is(err, os.ErrNotExist) {
		return cfg, nil
	}
	if err != nil {
		return cfg, err
	}
	if err := json.Unmarshal(raw, &cfg); err != nil {
		return defaultConfig(), fmt.Errorf("解析 %s 失败：%w", configPath(dir), err)
	}
	return normalizeConfig(cfg), nil
}

func (c Config) save(dir string) error {
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	payload, err := json.MarshalIndent(c, "", "  ")
	if err != nil {
		return err
	}
	tmp := configPath(dir) + ".tmp"
	if err := os.WriteFile(tmp, payload, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, configPath(dir))
}

// upstreamURL 拼出 Nioma 本机远控接口地址（基地址默认带 /remote）。
func (c Config) upstreamURL(suffix string) (string, error) {
	parsed, err := url.Parse(strings.TrimSpace(c.NiomaURL))
	if err != nil || parsed.Scheme == "" || parsed.Host == "" {
		return "", fmt.Errorf("Nioma 地址无效：%q", c.NiomaURL)
	}
	if parsed.Scheme != "http" && parsed.Scheme != "https" {
		return "", fmt.Errorf("Nioma 地址需为 http(s)：%q", c.NiomaURL)
	}
	basePath := strings.TrimRight(parsed.Path, "/")
	if basePath == "" {
		basePath = "/remote"
	}
	parsed.Path = basePath + suffix
	return parsed.String(), nil
}
