package core

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

// 端到端：订阅 → 索引条目 → 下载清单与脚本 → 转换 → 生成可安装模块包。
func TestIDJEndToEndInstall(t *testing.T) {
	// 一个最小的 idj 插件：只有 home 与 detail/play，用来验证转换链路。
	script := `export default {
  home() {
    return {categories: [{id: "1", name: "全部"}], items: [{id: "d1", title: "测试剧", cover: "https://img.example.com/a.jpg", remarks: "全 3 集"}]};
  },
  category({id, page}) {
    return {items: [{id: "d1", title: "测试剧"}], page: page, hasMore: false};
  },
  search({keyword, page}) {
    return {items: [{id: "d1", title: "测试剧"}], page: page, hasMore: false};
  },
  detail({id}) {
    return {title: "测试剧", cover: "https://img.example.com/a.jpg", desc: "简介",
      lines: [{name: "线路一", episodes: [{id: "e1", name: "第 1 集"}, {id: "e2", name: "第 2 集"}]}]};
  },
  play({line, episodeId}) {
    return {streams: [{url: "https://cdn.example.com/" + episodeId + ".m3u8", format: "hls",
      headers: {Referer: "https://site.example.com/"}}]};
  }
};`

	var server *httptest.Server
	server = httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		switch {
		case request.URL.Path == "/sub.json":
			_ = json.NewEncoder(writer).Encode(map[string]any{
				"name": "测试订阅",
				"plugins": []map[string]any{
					{
						"id":       "com.idj.test.demo",
						"name":     "测试插件",
						"version":  "1.0.0",
						"manifest": "demo-manifest.json",
						"type":     "shortdrama",
						"adult":    false,
					},
				},
				"cms": []any{},
			})
		case request.URL.Path == "/demo-manifest.json":
			_ = json.NewEncoder(writer).Encode(map[string]any{
				"schema":       1,
				"id":           "com.idj.test.demo",
				"name":         "测试插件",
				"version":      "1.0.0",
				"type":         "shortdrama",
				"adult":        false,
				"entry":        "demo.js",
				"permissions":  map[string]any{"http": []any{"site.example.com"}},
				"capabilities": []any{"home", "category", "search", "detail", "play"},
			})
		case request.URL.Path == "/demo.js":
			_, _ = writer.Write([]byte(script))
		default:
			http.NotFound(writer, request)
		}
	}))
	defer server.Close()

	engine := &nativeEngine{downloader: &Downloader{cfg: Config{dataDir: t.TempDir()}, client: server.Client()}}

	// 1. 索引解析
	entries, err := engine.fetchIndexList(context.Background(), server.URL+"/sub.json")
	if err != nil {
		t.Fatalf("索引解析失败: %v", err)
	}
	if len(entries) != 1 {
		t.Fatalf("条目数 = %d，期望 1", len(entries))
	}
	entry := entries[0]
	if entry.ID != "com-idj-test-demo" {
		t.Errorf("标识 = %q", entry.ID)
	}
	if entry.ManifestURL != server.URL+"/demo-manifest.json" {
		t.Errorf("清单地址 = %q", entry.ManifestURL)
	}

	// 2. 生成模块包
	packed, err := engine.fetchIDJModulePackage(context.Background(), entry)
	if err != nil {
		t.Fatalf("生成模块包失败: %v", err)
	}
	if len(packed) == 0 {
		t.Fatal("模块包为空")
	}

	// 3. 校验模块包能被正常解出、解析
	manifest, code, err := modulePackageFiles(packed)
	if err != nil {
		t.Fatalf("模块包结构不对: %v", err)
	}
	module, err := parseModule(manifest, code)
	if err != nil {
		t.Fatalf("模块包无法解析: %v\n清单: %s", err, manifest)
	}
	if module.manifest.IDJType != "shortdrama" {
		t.Errorf("idjType = %q", module.manifest.IDJType)
	}
	if descriptor := module.descriptor(); descriptor.Category != "shortDrama" {
		t.Errorf("category = %q", descriptor.Category)
	}

	// 4. 真正跑一遍 provider：分类 / 列表 / 详情 / 取流
	provider := module.provider(&moduleTestHost{})
	ctx := context.Background()
	categories, err := provider.Categories(ctx, false)
	if err != nil {
		t.Fatalf("categories 失败: %v", err)
	}
	if len(categories) != 1 || categories[0].ID != "1" {
		t.Fatalf("categories = %+v", categories)
	}
	items, _, err := provider.CatalogPage(ctx, 1, "1")
	if err != nil {
		t.Fatalf("catalogPage 失败: %v", err)
	}
	if len(items) != 1 || items[0].Title != "测试剧" {
		t.Fatalf("items = %+v", items)
	}
	drama, chapters, err := provider.Detail(ctx, "d1")
	if err != nil {
		t.Fatalf("detail 失败: %v", err)
	}
	if drama.Title != "测试剧" {
		t.Errorf("title = %q", drama.Title)
	}
	if len(chapters) != 2 {
		t.Fatalf("分集数 = %d，期望 2", len(chapters))
	}
	// 只有一条线路时不加线路前缀，直接用插件给的集名。
	if chapters[0].Title != "第 1 集" {
		t.Errorf("第一集标题 = %q", chapters[0].Title)
	}
	if !strings.HasPrefix(chapters[0].VideoURL, "idj:") {
		t.Errorf("分集地址未带 idj 前缀: %q", chapters[0].VideoURL)
	}
	// 取流
	media, err := provider.ResolveMedia(ctx, Task{DramaID: drama.ID, Chapter: chapters[0]})
	if err != nil {
		t.Fatalf("resolveMedia 失败: %v", err)
	}
	if media.URL != "https://cdn.example.com/e1.m3u8" {
		t.Errorf("播放地址 = %q", media.URL)
	}
	if media.Credentials == nil || media.Credentials.Referer != "https://site.example.com/" {
		t.Errorf("请求头未透传: %+v", media.Credentials)
	}
}

// idj 插件的 host.http.request 要走本站的 host.fetch。
func TestIDJShimMapsHTTPRequest(t *testing.T) {
	code := []byte(`export default {
  async home() {
    var response = await host.http.request({url: "https://api.example.com/home"});
    return {categories: [{id: "1", name: "status=" + response.status + " body=" + response.body}]};
  }
};`)
	adapted, err := idjProviderScript(code)
	if err != nil {
		t.Fatalf("转换失败: %v", err)
	}
	// moduleTestHost.Fetch 固定返回 200 + "pong " + 请求体。
	host := &moduleTestHost{}
	module, err := parseModule([]byte(`{
		"id":"shimtest","name":"shim","runtime":"js","api":1,"adult":false,
		"hosts":["api.example.com"]
	}`), adapted)
	if err != nil {
		t.Fatalf("parseModule 失败: %v", err)
	}
	provider := module.provider(host)
	categories, err := provider.Categories(context.Background(), false)
	if err != nil {
		t.Fatalf("categories 失败: %v", err)
	}
	if len(categories) != 1 {
		t.Fatalf("categories = %+v", categories)
	}
	name := categories[0].Name
	if !strings.Contains(name, "status=200") || !strings.Contains(name, "body=pong") {
		t.Fatalf("categories[0].Name = %q（说明 host.http.request 没走通 host.fetch）", name)
	}
	if len(host.requests) != 1 || host.requests[0].URL != "https://api.example.com/home" {
		t.Fatalf("请求没有落到 host.fetch: %+v", host.requests)
	}
}

// 兼容垫片要在 goja 里真正提供 host.html / host.crypto / host.codec：
// 57 短剧用 html.parse、糯米用 md5+aes、黄瓜用 aes-cbc，缺一个就报
// "Cannot read property 'xxx' of undefined"。
func TestIDJShimProvidesHTMLAndCrypto(t *testing.T) {
	code := []byte(`export default {
  home() {
    var doc = host.html.parse('<html><body><h1>标题甲</h1><div class="row"><a href="/d/1">第一条</a><span class="pic-text">全24集</span></div></body></html>');
    var title = doc.selectFirst('h1').text();
    var href = doc.selectFirst('.row > a').attr('href');
    var md5 = host.crypto.md5('abc');
    var sha = host.crypto.sha256('abc');
    var aes = host.crypto.aes({op: 'encrypt', mode: 'ecb', key: '0123456789abcdef', data: 'hello', in: 'utf8', out: 'base64', padding: 'pkcs7'});
    var back = host.crypto.aes({op: 'decrypt', mode: 'ecb', key: '0123456789abcdef', data: aes, in: 'base64', out: 'utf8', padding: 'pkcs7'});
    var b64 = host.codec.base64Encode('hello');
    var text = doc.selectFirst('.row').text();
    return {categories: [{id: '1', name: [title, href, text, md5, sha, back, b64].join('|')}]};
  }
};`)
	adapted, err := idjProviderScript(code)
	if err != nil {
		t.Fatalf("转换失败: %v", err)
	}
	module, err := parseModule([]byte(`{
		"id":"shimhtml","name":"shim","runtime":"js","api":1,"adult":false,
		"hosts":["api.example.com"]
	}`), adapted)
	if err != nil {
		t.Fatalf("parseModule 失败: %v", err)
	}
	provider := module.provider(&moduleTestHost{})
	categories, err := provider.Categories(context.Background(), false)
	if err != nil {
		t.Fatalf("categories 失败: %v", err)
	}
	if len(categories) != 1 {
		t.Fatalf("categories = %+v", categories)
	}
	name := categories[0].Name
	for _, want := range []string{
		"标题甲",
		"/d/1",
		"第一条全24集",
		"900150983cd24fb0d6963f7d28e17f72",
		"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
		"hello",
		"aGVsbG8=",
	} {
		if !strings.Contains(name, want) {
			t.Fatalf("categories[0].Name = %q，缺少 %q", name, want)
		}
	}
}

// 2.1.22 及更早装下的 idj 模块只有 host.http 垫片；升级后加载时要自动补新版，
// 用户不用卸载重装就能用 host.html / host.crypto。
func TestIDJLegacyModuleGetsShimOnLoad(t *testing.T) {
	code := []byte(`module.exports = {
  categories: async function () {
    var doc = host.html.parse('<html><body><h1>旧包也能解析</h1></body></html>');
    var md5 = host.crypto.md5('abc');
    return [{id: '1', name: doc.selectFirst('h1').text() + '|' + md5}];
  }
};`)
	manifest := []byte(`{
		"id":"legacyidj","name":"legacy","runtime":"js","api":1,"adult":false,
		"hosts":["api.example.com"],"idjType":"video"
	}`)
	module, err := parseModule(manifest, code)
	if err != nil {
		t.Fatalf("parseModule 失败: %v", err)
	}
	provider := module.provider(&moduleTestHost{})
	categories, err := provider.Categories(context.Background(), false)
	if err != nil {
		t.Fatalf("categories 失败: %v", err)
	}
	if len(categories) != 1 {
		t.Fatalf("categories = %+v", categories)
	}
	if want := "旧包也能解析|900150983cd24fb0d6963f7d28e17f72"; categories[0].Name != want {
		t.Fatalf("categories[0].Name = %q，期望 %q（旧包没补上垫片）", categories[0].Name, want)
	}
}
