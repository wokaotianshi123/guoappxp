package main

import (
	"bytes"
	"compress/gzip"
	"encoding/base64"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// hgxTestPackage 是一份最小的 HGhubX v1 源包（结构与真实 hg.json 一致）。
func hgxTestPackage() map[string]any {
	return map[string]any{
		"schemaVersion": 1,
		"manifest": map[string]any{
			"id":          "com.example.hgx",
			"name":        "示例 HGhubX 源",
			"version":     "1.2.3",
			"author":      "tester",
			"description": "分类来自 manifest",
			"apiVersion":  "1",
			"runtime":     map[string]any{"kind": "quickjs", "entry": "inline"},
			"network": map[string]any{
				"origins":      []any{"https://api.example.com"},
				"mediaOrigins": []any{"https://cdn.example.com"},
			},
			"catalog": map[string]any{
				"shortcuts": []any{
					map[string]any{"id": "newest", "label": "最近上新"},
					map[string]any{"id": "recommend", "label": "热门推荐"},
				},
				"channels": []any{
					map[string]any{"id": "ai-duanju", "label": "AI成人短剧", "kind": "video"},
					map[string]any{"id": "ai-manju", "label": "AI成人漫剧", "kind": "video"},
					map[string]any{"id": "original", "label": "原创", "kind": "video"},
					map[string]any{"id": "remen-chigua", "label": "吃瓜视频", "kind": "post"},
				},
			},
		},
		"code":       "module.exports = { home() { return { items: [] }; } };",
		"updateUrls": []any{"https://api.example.com/hg.json"},
	}
}

func hgxTestJSON(t *testing.T) string {
	t.Helper()
	raw, err := json.Marshal(hgxTestPackage())
	if err != nil {
		t.Fatalf("marshal: %v", err)
	}
	return string(raw)
}

func TestParseHgxPackage(t *testing.T) {
	pkg, ok := parseHgxPackage([]byte(hgxTestJSON(t)))
	if !ok {
		t.Fatal("真实结构的源包没有被识别")
	}
	if pkg.id() != "com.example.hgx" || pkg.name() != "示例 HGhubX 源" {
		t.Fatalf("id/name = %q / %q", pkg.id(), pkg.name())
	}
	if len(pkg.UpdateURLs) != 1 {
		t.Fatalf("updateUrls = %v", pkg.UpdateURLs)
	}
}

func TestParseHgxPackageRejectsPlainScript(t *testing.T) {
	for _, script := range []string{
		`var meta = { id: "plain", name: "普通脚本" };`,
		`{"sources":[{"name":"a","url":"https://x/a.js"}]}`,
		`{`,
	} {
		if _, ok := parseHgxPackage([]byte(script)); ok {
			t.Fatalf("普通内容被当成源包：%s", script)
		}
	}
}

func TestParseHgxPackageShareCode(t *testing.T) {
	raw := []byte(hgxTestJSON(t))
	var compressed bytes.Buffer
	writer := gzip.NewWriter(&compressed)
	if _, err := writer.Write(raw); err != nil {
		t.Fatalf("gzip: %v", err)
	}
	if err := writer.Close(); err != nil {
		t.Fatalf("gzip close: %v", err)
	}
	code := base64.RawURLEncoding.EncodeToString(compressed.Bytes())
	pkg, ok := parseHgxPackage([]byte("hghubx-src://" + code))
	if !ok {
		t.Fatal("分享口令没有被识别")
	}
	if pkg.id() != "com.example.hgx" {
		t.Fatalf("id = %q", pkg.id())
	}
}

func TestHgxPackageScriptRoundTrip(t *testing.T) {
	pkg, _ := parseHgxPackage([]byte(hgxTestJSON(t)))
	script := hgxPackageScript(pkg)
	if !strings.Contains(script, hgxJSONStart) || !strings.Contains(script, hgxJSONEnd) {
		t.Fatal("转换后的脚本缺少包标记")
	}
	meta, ok := parseJsSourceMeta(script, pkg.id()+".js")
	if !ok {
		t.Fatal("转换后的脚本 meta 没被识别")
	}
	if meta.ID != pkg.id() || meta.Name != "示例 HGhubX 源" || meta.Version != "1.2.3" {
		t.Fatalf("meta = %+v", meta)
	}
	if len(meta.Features) != 2 || meta.Features[0] != "search" || meta.Features[1] != "categories" {
		t.Fatalf("features = %v", meta.Features)
	}
	back, ok := hgxPackageFromScript(script)
	if !ok || back.id() != pkg.id() {
		t.Fatalf("脚本读回失败：%+v", back)
	}
}

func TestHgxCatalogRowsSkipPosts(t *testing.T) {
	pkg, _ := parseHgxPackage([]byte(hgxTestJSON(t)))
	rows := hgxCatalogRows(pkg.Manifest)
	want := []string{"newest", "recommend", "ai-duanju", "ai-manju", "original"}
	if len(rows) != len(want) {
		t.Fatalf("rows = %+v", rows)
	}
	for index, id := range want {
		if rows[index].ID != id {
			t.Fatalf("rows[%d] = %+v, want id %s", index, rows[index], id)
		}
	}
	if rows[2].Name != "AI成人短剧" {
		t.Fatalf("rows[2].Name = %q", rows[2].Name)
	}
}

func TestInstallJsScriptConvertsHgx(t *testing.T) {
	setJsSourceDirectory(t.TempDir())
	meta, err := installJsScript("hg.json", hgxTestJSON(t))
	if err != nil {
		t.Fatalf("installJsScript: %v", err)
	}
	if meta.ID != "com.example.hgx" || meta.FileName != "com.example.hgx.js" {
		t.Fatalf("meta = %+v", meta)
	}
	raw, err := os.ReadFile(filepath.Join(jsSourceRoot, meta.FileName))
	if err != nil {
		t.Fatalf("读回脚本：%v", err)
	}
	if !strings.Contains(string(raw), hgxJSONStart) {
		t.Fatal("落盘内容不是转换后的脚本")
	}
	items := scanJsSources()
	if len(items) != 1 {
		t.Fatalf("scanJsSources = %+v", items)
	}
	if len(items[0].Catalog) != 5 || items[0].Catalog[0].ID != "newest" {
		t.Fatalf("扫描结果缺少静态分类：%+v", items[0].Catalog)
	}
}

// 本地服务版的适配层是 assets/sources/hgx_prelude.js 的副本（go:embed 不能
// 引用包外文件）。两份必须字节一致，否则 App 与网页会跑出不同行为。
func TestHgxPreludeCopyMatchesAppAsset(t *testing.T) {
	appAsset, err := os.ReadFile(filepath.Join("..", "..", "assets", "sources", "hgx_prelude.js"))
	if err != nil {
		t.Skipf("读不到 App 端适配层（可能是源码包）：%v", err)
	}
	webCopy, err := webAssets.ReadFile("web/hgx-prelude.js")
	if err != nil {
		t.Fatalf("读不到 web/hgx-prelude.js：%v", err)
	}
	if !bytes.Equal(appAsset, webCopy) {
		t.Fatalf(
			"web/hgx-prelude.js 与 assets/sources/hgx_prelude.js 不一致（%d vs %d 字节），请同步复制",
			len(webCopy), len(appAsset),
		)
	}
}
