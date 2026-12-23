package core

import (
	"bytes"
	"context"
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
)

const (
	managedModuleFormat    = 1
	managedModuleMetaBytes = 64 << 10
	managedModuleTimeout   = 15 * time.Second
	managedModuleClient    = "guoapp"
	managedModuleID        = "hongguo"
)

var (
	nativeModuleUpdateServer    = ""
	nativeModuleUpdatePublicKey = ""
	managedModulePathPattern    = regexp.MustCompile(`^[A-Za-z0-9._-]+$`)
)

type managedModuleManifest struct {
	Format int                             `json:"format"`
	APIs   map[string]managedModuleRelease `json:"apis"`
}

type managedModuleRelease struct {
	Version string `json:"version"`
	SHA256  string `json:"sha256"`
	Sig     string `json:"sig"`
	Path    string `json:"path"`
}

type managedModuleUpdateResult struct {
	Updated bool               `json:"updated"`
	ID      string             `json:"id,omitempty"`
	Version string             `json:"version,omitempty"`
	Sources []nativeSourceInfo `json:"sources,omitempty"`
}

var defaultModuleUpdateServers = []string{
	"https://raw.githubusercontent.com/jiaguoliang2022/guoapp/main/docs",
	"https://jiaguoliang2022.github.io/guoapp",
	"https://gh-proxy.org/https://raw.githubusercontent.com/jiaguoliang2022/guoapp/main/docs",
}

func moduleUpdateServerTrusted(server string) bool {
	parsed, err := url.Parse(strings.TrimSpace(server))
	if err != nil || parsed.Scheme != "https" || parsed.User != nil ||
		parsed.RawQuery != "" || parsed.Fragment != "" {
		return false
	}
	if port := parsed.Port(); port != "" && port != "443" {
		return false
	}
	path := strings.TrimSuffix(parsed.Path, "/")
	switch strings.ToLower(parsed.Hostname()) {
	case "raw.githubusercontent.com":
		return path == "/jiaguoliang2022/guoapp/main/docs"
	case "jiaguoliang2022.github.io":
		return path == "/guoapp"
	}
	return false
}

func trustedManifestServers(servers []string) []string {
	var raw, pages []string
	for _, server := range servers {
		if !moduleUpdateServerTrusted(server) {
			continue
		}
		if strings.Contains(server, "raw.githubusercontent.com") {
			raw = append(raw, server)
		} else {
			pages = append(pages, server)
		}
	}
	return append(raw, pages...)
}

func nativeModuleUpdateServers() []string {
	raw := strings.TrimSpace(nativeModuleUpdateServer)
	if raw == "" {
		return append([]string(nil), defaultModuleUpdateServers...)
	}
	var servers []string
	for _, server := range strings.Split(raw, ",") {
		if server = strings.TrimRight(strings.TrimSpace(server), "/"); server != "" {
			servers = append(servers, server)
		}
	}
	return servers
}

func managedModulePublicKey() (ed25519.PublicKey, error) {
	encoded := strings.TrimSpace(nativeModuleUpdatePublicKey)
	if encoded == "" {
		return nil, nil
	}
	decoded, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil {
		decoded, err = base64.RawStdEncoding.DecodeString(encoded)
	}
	if err != nil || len(decoded) != ed25519.PublicKeySize {
		return nil, errors.New("模块更新签名公钥无效")
	}
	return ed25519.PublicKey(decoded), nil
}

func parseManagedModuleRelease(raw []byte) (managedModuleRelease, int, bool, error) {
	var manifest managedModuleManifest
	if err := json.Unmarshal(bytes.TrimPrefix(raw, []byte{0xEF, 0xBB, 0xBF}), &manifest); err != nil {
		return managedModuleRelease{}, 0, false, errors.New("云更新清单格式无效")
	}
	var release managedModuleRelease
	selectedAPI := 0
	for key, candidate := range manifest.APIs {
		if api, err := strconv.Atoi(strings.TrimSpace(key)); err == nil &&
			api >= moduleMinAPIVersion && api <= moduleAPIVersion && api > selectedAPI {
			release = candidate
			selectedAPI = api
		}
	}
	if selectedAPI == 0 {
		return managedModuleRelease{}, 0, false, nil
	}
	if strings.TrimSpace(release.Version) == "" ||
		!moduleIndexHash.MatchString(strings.ToLower(strings.TrimSpace(release.SHA256))) ||
		!managedModulePathPattern.MatchString(release.Path) ||
		strings.Contains(release.Path, "..") {
		return managedModuleRelease{}, 0, false, errors.New("云更新条目字段无效")
	}
	release.SHA256 = strings.ToLower(strings.TrimSpace(release.SHA256))
	return release, selectedAPI, true, nil
}

func verifyManagedModulePackage(raw []byte, release managedModuleRelease, publicKey ed25519.PublicKey) error {
	sum := sha256.Sum256(raw)
	if hex.EncodeToString(sum[:]) != release.SHA256 {
		return errors.New("云更新包校验和不符")
	}
	if publicKey == nil {
		return nil
	}
	signature, err := base64.StdEncoding.DecodeString(strings.TrimSpace(release.Sig))
	if err != nil {
		signature, err = base64.RawStdEncoding.DecodeString(strings.TrimSpace(release.Sig))
	}
	if err != nil || len(signature) != ed25519.SignatureSize {
		return errors.New("云更新包签名格式无效")
	}
	if !ed25519.Verify(publicKey, raw, signature) {
		return errors.New("云更新包签名校验失败")
	}
	return nil
}

func (engine *nativeEngine) fetchManagedModuleResource(ctx context.Context, address string, limit int) ([]byte, error) {
	ctx, cancel := context.WithTimeout(ctx, managedModuleTimeout)
	defer cancel()
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
	if err != nil {
		return nil, err
	}
	request.Header.Set("X-App-Client", managedModuleClient)
	response, err := engine.downloader.client.Do(request)
	if err != nil {
		return nil, err
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("HTTP %d", response.StatusCode)
	}
	raw, err := io.ReadAll(io.LimitReader(response.Body, int64(limit)+1))
	if err != nil {
		return nil, err
	}
	if len(raw) > limit {
		return nil, errors.New("云更新文件过大")
	}
	return raw, nil
}

func (engine *nativeEngine) updateBundledModules(ctx context.Context) (managedModuleUpdateResult, error) {
	ctx, cancel := context.WithTimeout(ctx, 60*time.Second)
	defer cancel()
	servers := nativeModuleUpdateServers()
	if len(servers) == 0 {
		return managedModuleUpdateResult{}, nil
	}
	publicKey, err := managedModulePublicKey()
	if err != nil {
		engine.recordManagedModuleUpdate("warn", "", err.Error())
		return managedModuleUpdateResult{}, nil
	}
	manifestServers := servers
	if publicKey == nil {
		manifestServers = trustedManifestServers(servers)
		if len(manifestServers) == 0 {
			engine.recordManagedModuleUpdate("warn", "", "模块更新服务器非官方直连源且未配置签名公钥，拒绝无签名更新")
			return managedModuleUpdateResult{}, nil
		}
	}
	bundled, _ := readBundledModules()
	if _, ok := bundled[managedModuleID]; !ok {
		return managedModuleUpdateResult{}, nil
	}
	d := engine.downloader
	if d.removedBundledModules()[managedModuleID] {
		return managedModuleUpdateResult{}, nil
	}
	installed, err := readModule(filepath.Join(d.moduleRoot(), managedModuleID))
	if err != nil {
		return managedModuleUpdateResult{}, nil
	}
	version, changed := engine.updateManagedModule(ctx, servers, manifestServers, publicKey, managedModuleID, installed.manifest.Version)
	if !changed {
		return managedModuleUpdateResult{}, nil
	}
	return managedModuleUpdateResult{
		Updated: true,
		ID:      managedModuleID,
		Version: version,
		Sources: engine.sourceList(),
	}, nil
}

func (engine *nativeEngine) updateManagedModule(
	ctx context.Context,
	servers []string,
	manifestServers []string,
	publicKey ed25519.PublicKey,
	id, installedVersion string,
) (string, bool) {
	release, selectedAPI, found, mirror, err := engine.fetchManagedModuleRelease(ctx, manifestServers, id)
	if err != nil {
		engine.recordManagedModuleUpdate("warn", id, err.Error())
		return "", false
	}
	if !found || !newerModuleVersion(release.Version, installedVersion) {
		return "", false
	}
	raw, err := engine.fetchManagedModulePackage(ctx, servers, mirror, id, release, publicKey)
	if err != nil {
		engine.recordManagedModuleUpdate("error", id, err.Error())
		return "", false
	}
	manifest, code, err := modulePackageFiles(raw)
	if err != nil {
		engine.recordManagedModuleUpdate("error", id, err.Error())
		return "", false
	}
	module, err := parseModule(manifest, code)
	if err != nil {
		engine.recordManagedModuleUpdate("error", id, err.Error())
		return "", false
	}
	if module.manifest.ID != id {
		engine.recordManagedModuleUpdate("error", id, fmt.Sprintf("云更新包标识不符：%s", module.manifest.ID))
		return "", false
	}
	if module.manifest.API != selectedAPI {
		engine.recordManagedModuleUpdate("error", id, fmt.Sprintf("云更新包接口版本与槽位不一致：%d != %d", module.manifest.API, selectedAPI))
		return "", false
	}
	if module.manifest.API > moduleAPIVersion {
		engine.recordManagedModuleUpdate("error", id, fmt.Sprintf("云更新包接口版本超限：%d > %d，保留旧版", module.manifest.API, moduleAPIVersion))
		return "", false
	}
	if module.manifest.Version != release.Version {
		engine.recordManagedModuleUpdate("error", id, fmt.Sprintf("云更新包版本与清单不一致：%s != %s", module.manifest.Version, release.Version))
		return "", false
	}
	d := engine.downloader
	loadedModules.Lock()
	defer loadedModules.Unlock()
	if d.removedBundledModules()[id] {
		return "", false
	}
	current, err := readModule(filepath.Join(d.moduleRoot(), id))
	if err != nil || !newerModuleVersion(module.manifest.Version, current.manifest.Version) {
		return "", false
	}
	if err := moduleConflict(module.manifest); err != nil {
		engine.recordManagedModuleUpdate("error", id, err.Error())
		return "", false
	}
	if err := d.writeModuleLocked(id, manifest, code); err != nil {
		engine.recordManagedModuleUpdate("error", id, err.Error())
		return "", false
	}
	d.reloadModuleLocked(id)
	if !registeredProviderSource(id) {
		engine.recordManagedModuleUpdate("error", id, "云更新包写入后未能加载")
		return "", false
	}
	engine.recordManagedModuleUpdate("info", id, fmt.Sprintf("云更新成功：%s -> %s", current.manifest.Version, module.manifest.Version))
	return module.manifest.Version, true
}

func (engine *nativeEngine) fetchManagedModuleRelease(
	ctx context.Context,
	servers []string,
	id string,
) (managedModuleRelease, int, bool, string, error) {
	if len(servers) == 0 {
		return managedModuleRelease{}, 0, false, "", fmt.Errorf("检查 %s 云更新失败：无可用服务器", id)
	}
	var failures []string
	for _, server := range servers {
		address := fmt.Sprintf("%s/v1/modules/%s/latest.json", server, id)
		raw, err := engine.fetchManagedModuleResource(ctx, address, managedModuleMetaBytes)
		if err == nil {
			release, selectedAPI, found, parseErr := parseManagedModuleRelease(raw)
			if parseErr == nil {
				return release, selectedAPI, found, server, nil
			}
			err = parseErr
		}
		failures = append(failures, err.Error())
		if ctx.Err() != nil {
			break
		}
	}
	return managedModuleRelease{}, 0, false, "", fmt.Errorf("检查 %s 云更新失败：%s", id, strings.Join(failures, "；"))
}

func (engine *nativeEngine) fetchManagedModulePackage(
	ctx context.Context,
	servers []string,
	mirror string,
	id string,
	release managedModuleRelease,
	publicKey ed25519.PublicKey,
) ([]byte, error) {
	var ordered []string
	if mirror != "" {
		ordered = append(ordered, mirror)
	}
	for _, server := range servers {
		if server != mirror {
			ordered = append(ordered, server)
		}
	}
	var failures []string
	for _, server := range ordered {
		address := fmt.Sprintf("%s/v1/modules/%s/%s", server, id, release.Path)
		raw, err := engine.fetchManagedModuleResource(ctx, address, modulePackageBytes)
		if err == nil {
			if err = verifyManagedModulePackage(raw, release, publicKey); err == nil {
				return raw, nil
			}
		}
		failures = append(failures, err.Error())
		if ctx.Err() != nil {
			break
		}
	}
	return nil, fmt.Errorf("下载 %s 云更新失败：%s", id, strings.Join(failures, "；"))
}

func (engine *nativeEngine) recordManagedModuleUpdate(level, id, message string) {
	if engine.downloader == nil {
		return
	}
	engine.downloader.recordDiagnostic(diagnosticEvent{
		Time:    time.Now(),
		Level:   level,
		Event:   "module_cloud_update",
		Source:  id,
		Message: message,
	})
}
