package main

// HGhubX v1 源包（`hg.json`）在本地服务版的接入。
//
// 与 App 端 `lib/js_source/hgx_source_package.dart` 保持同一套解析与落盘格式：
// 导入时把包转成一份带标记的沙箱脚本（`__hgxMeta` 让 meta 扫描拿到 id/name，
// 包本体放在 `/*HGX-JSON-START*/ … /*HGX-JSON-END*/` 之间），运行时由
// `js-sandbox-worker.js` 读出标记、装上 `web/hgx-prelude.js` 适配层。
// 这样 App 与网页导入同一个 hg.json 会得到可以互换的 `.js` 文件。

import (
	"bytes"
	"compress/gzip"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"regexp"
	"strings"
)

const (
	hgxJSONStart    = "/*HGX-JSON-START*/"
	hgxJSONEnd      = "/*HGX-JSON-END*/"
	hgxShareScheme  = "hghubx-src://"
	hgxMetaMarker   = "var __hgxMeta ="
	hgxMaxCodeBytes = 256 * 1024
	hgxMaxShareSize = 8 * 1024 * 1024
)

var (
	hgxIDPattern   = regexp.MustCompile(`^[a-z0-9][a-z0-9._-]{1,95}$`)
	hgxShareBase64 = regexp.MustCompile(`^[A-Za-z0-9+/\-_=\s]{80,}$`)
)

// hgxPackage 是 hg.json 里沙箱用得到的两段：manifest 与插件源码。
type hgxPackage struct {
	Manifest   map[string]any
	Code       string
	UpdateURLs []string
}

func (pkg *hgxPackage) id() string   { return hgxString(pkg.Manifest["id"]) }
func (pkg *hgxPackage) name() string { return hgxString(pkg.Manifest["name"]) }

// installJsScript 是导入脚本源的统一入口：内容是 HGhubX 源包时先转成等价
// 沙箱脚本（文件名统一为 `<包 id>.js`），其余脚本原样落盘。
func installJsScript(fileName, script string) (jsSourceMeta, error) {
	if pkg, ok := parseHgxPackage([]byte(script)); ok {
		return writeJsSource(pkg.id()+".js", hgxPackageScript(pkg))
	}
	return writeJsSource(fileName, script)
}

// parseHgxPackage 解析裸 JSON、`hghubx-src://` 分享口令或裸 Base64。
// 判据与 Dart 侧 `HgxSourcePackage.tryParse` 一致，普通脚本会快速返回 false。
func parseHgxPackage(raw []byte) (*hgxPackage, bool) {
	text := strings.TrimSpace(strings.TrimPrefix(string(raw), "\ufeff"))
	if text == "" {
		return nil, false
	}
	var payload []byte
	switch {
	case strings.HasPrefix(text, "{"):
		payload = []byte(text)
	case strings.HasPrefix(text, hgxShareScheme):
		decoded, ok := decodeHgxShare(text[len(hgxShareScheme):])
		if !ok {
			return nil, false
		}
		payload = decoded
	case len(text) <= 4*1024*1024 && hgxShareBase64.MatchString(text):
		decoded, ok := decodeHgxShare(text)
		if !ok {
			return nil, false
		}
		payload = decoded
	default:
		return nil, false
	}
	return hgxPackageFromJSON(payload)
}

func hgxPackageFromJSON(payload []byte) (*hgxPackage, bool) {
	var top map[string]any
	if json.Unmarshal(payload, &top) != nil || top == nil {
		return nil, false
	}
	manifest, _ := top["manifest"].(map[string]any)
	code, _ := top["code"].(string)
	if manifest == nil {
		return nil, false
	}
	id := hgxString(manifest["id"])
	name := hgxString(manifest["name"])
	if id == "" || name == "" || !hgxIDPattern.MatchString(id) {
		return nil, false
	}
	if len(code) > hgxMaxCodeBytes || strings.TrimSpace(code) == "" {
		return nil, false
	}
	urls := []string{}
	urls = append(urls, hgxCollectURLs(top["updateUrls"])...)
	urls = append(urls, hgxCollectURLs(manifest["updateUrls"])...)
	return &hgxPackage{Manifest: manifest, Code: code, UpdateURLs: urls}, true
}

func hgxCollectURLs(value any) []string {
	rows, _ := value.([]any)
	urls := []string{}
	for _, row := range rows {
		text, _ := row.(string)
		text = strings.TrimSpace(text)
		if !strings.HasPrefix(text, "https://") || len(urls) >= 8 {
			continue
		}
		duplicate := false
		for _, existing := range urls {
			if existing == text {
				duplicate = true
				break
			}
		}
		if !duplicate {
			urls = append(urls, text)
		}
	}
	return urls
}

func decodeHgxShare(payload string) ([]byte, bool) {
	compact := strings.Join(strings.Fields(payload), "")
	compact = strings.ReplaceAll(compact, "-", "+")
	compact = strings.ReplaceAll(compact, "_", "/")
	for len(compact)%4 != 0 {
		compact += "="
	}
	decoded, err := base64.StdEncoding.DecodeString(compact)
	if err != nil {
		if decoded, err = base64.URLEncoding.DecodeString(compact); err != nil {
			return nil, false
		}
	}
	if len(decoded) > hgxMaxShareSize {
		return nil, false
	}
	if len(decoded) > 2 && decoded[0] == 0x1f && decoded[1] == 0x8b {
		reader, err := gzip.NewReader(bytes.NewReader(decoded))
		if err != nil {
			return nil, false
		}
		defer reader.Close()
		expanded, err := io.ReadAll(io.LimitReader(reader, hgxMaxShareSize+1))
		if err != nil || len(expanded) > hgxMaxShareSize {
			return nil, false
		}
		decoded = expanded
	}
	return decoded, true
}

// hgxPackageScript 拼出落盘的 `.js`。格式与 Dart 的 `toScript()` 对齐。
func hgxPackageScript(pkg *hgxPackage) string {
	body := map[string]any{
		"manifest": pkg.Manifest,
		"code":     pkg.Code,
	}
	if len(pkg.UpdateURLs) > 0 {
		body["updateUrls"] = pkg.UpdateURLs
	}
	payload, err := json.Marshal(body)
	if err != nil {
		payload = []byte(`{"manifest":{},"code":""}`)
	}
	meta := fmt.Sprintf(
		`{ id: %s, name: %s, version: %s, description: %s, author: %s, features: ["search", "categories"] }`,
		hgxJSONString(hgxString(pkg.Manifest["id"])),
		hgxJSONString(hgxString(pkg.Manifest["name"])),
		hgxJSONString(hgxStringDefault(pkg.Manifest["version"], "1.0.0")),
		hgxJSONString(hgxString(pkg.Manifest["description"])),
		hgxJSONString(hgxString(pkg.Manifest["author"])),
	)
	return strings.Join([]string{
		fmt.Sprintf("// HGhubX v1 源包（%s）· 由 App 转换成沙箱脚本，请勿手工编辑。", pkg.id()),
		"// 重新导入同 ID 的新版本会覆盖本文件。",
		hgxMetaMarker + " " + meta + ";",
		"var __hgxPackage = " + hgxJSONStart + string(payload) + hgxJSONEnd + ";",
		"",
	}, "\n")
}

// hgxCatalogRows 把 manifest.catalog 翻成分类条：shortcuts 在前、channels 在后，
// 图文频道（`kind: "post"`）跳过，与 prelude 的 `__hgxClassesOf` 同口径。
func hgxCatalogRows(manifest map[string]any) []jsCatalogRow {
	catalog, _ := manifest["catalog"].(map[string]any)
	if catalog == nil {
		return nil
	}
	rows := []jsCatalogRow{}
	seen := map[string]bool{}
	push := func(item any, kind string) {
		row, _ := item.(map[string]any)
		if row == nil {
			return
		}
		id := hgxString(row["id"])
		if id == "" || seen[id] {
			return
		}
		effective := kind
		if effective == "" {
			effective = hgxString(row["kind"])
		}
		if effective == "post" {
			return
		}
		label := hgxString(row["label"])
		if label == "" {
			label = hgxString(row["name"])
		}
		if label == "" {
			label = id
		}
		seen[id] = true
		rows = append(rows, jsCatalogRow{ID: id, Name: label})
	}
	if shortcuts, ok := catalog["shortcuts"].([]any); ok {
		for _, item := range shortcuts {
			push(item, "video")
		}
	}
	if channels, ok := catalog["channels"].([]any); ok {
		for _, item := range channels {
			push(item, "")
		}
	}
	return rows
}

// hgxScriptCatalog 从已落盘的 HGhubX 脚本里取 manifest 分类（含标记的才解析）。
func hgxScriptCatalog(script string) []jsCatalogRow {
	if !strings.Contains(script, hgxJSONStart) {
		return nil
	}
	pkg, ok := hgxPackageFromScript(script)
	if !ok {
		return nil
	}
	return hgxCatalogRows(pkg.Manifest)
}

func hgxPackageFromScript(script string) (*hgxPackage, bool) {
	start := strings.Index(script, hgxJSONStart)
	end := strings.Index(script, hgxJSONEnd)
	if start < 0 || end <= start {
		return nil, false
	}
	return hgxPackageFromJSON([]byte(script[start+len(hgxJSONStart) : end]))
}

func hgxString(value any) string {
	switch typed := value.(type) {
	case string:
		return strings.TrimSpace(typed)
	case json.Number:
		return strings.TrimSpace(typed.String())
	case float64:
		return strings.TrimSpace(fmt.Sprintf("%v", typed))
	default:
		return ""
	}
}

func hgxStringDefault(value any, fallback string) string {
	if text := hgxString(value); text != "" {
		return text
	}
	return fallback
}

func hgxJSONString(text string) string {
	encoded, err := json.Marshal(text)
	if err != nil {
		return `""`
	}
	return string(encoded)
}
