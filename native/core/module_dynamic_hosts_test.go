package core

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
)

type stubRoundTrip func(*http.Request) (*http.Response, error)

func (fn stubRoundTrip) RoundTrip(request *http.Request) (*http.Response, error) { return fn(request) }

func stubHTTPResponse(request *http.Request, status int, headers map[string]string, body string) *http.Response {
	header := make(http.Header, len(headers))
	for key, value := range headers {
		header.Set(key, value)
	}
	return &http.Response{
		StatusCode: status,
		Status:     http.StatusText(status),
		Proto:      "HTTP/1.1",
		ProtoMajor: 1,
		ProtoMinor: 1,
		Header:     header,
		Body:       io.NopCloser(strings.NewReader(body)),
		Request:    request,
	}
}

// publicSafeTestTransport 复刻生产环境里直连通道的装配方式：
// 拨号层挂公网守卫，代理层挂放行包装。
func publicSafeTestTransport(proxy func(*http.Request) (*url.URL, error)) *http.Transport {
	transport := http.DefaultTransport.(*http.Transport).Clone()
	if transport.DialContext != nil {
		transport.DialContext = dialPublicSafeContext(transport.DialContext)
	}
	transport.Proxy = wrapPublicSafeProxy(proxy)
	return transport
}

func TestDynamicHostsManifestValidationAndAPIGating(t *testing.T) {
	invalid := []struct {
		name     string
		manifest string
		want     string
	}{
		{
			name:     "api1_rejects_dynamic_hosts",
			manifest: `{"id":"dyn1","name":"测试","runtime":"js","api":1,"adult":false,"hosts":["nav.example.com"],"dynamicHosts":{"mode":"script"}}`,
			want:     "接口版本 2",
		},
		{
			name:     "api3_rejected",
			manifest: `{"id":"dyn3","name":"测试","runtime":"js","api":3,"adult":false}`,
			want:     "1~2",
		},
		{
			name:     "unknown_mode",
			manifest: `{"id":"dynmode","name":"测试","runtime":"js","api":2,"adult":false,"hosts":["nav.example.com"],"dynamicHosts":{"mode":"auto"}}`,
			want:     "dynamicHosts.mode",
		},
		{
			name:     "max_over_limit",
			manifest: `{"id":"dynmax","name":"测试","runtime":"js","api":2,"adult":false,"hosts":["nav.example.com"],"dynamicHosts":{"mode":"script","max":9}}`,
			want:     "dynamicHosts.max",
		},
		{
			name:     "script_forbids_sources",
			manifest: `{"id":"dynscript","name":"测试","runtime":"js","api":2,"adult":false,"hosts":["nav.example.com"],"dynamicHosts":{"mode":"script","sources":["nav.example.com"]}}`,
			want:     "script 模式不能声明 sources",
		},
		{
			name:     "discovered_requires_sources",
			manifest: `{"id":"dyndisc","name":"测试","runtime":"js","api":2,"adult":false,"hosts":["nav.example.com"],"dynamicHosts":{"mode":"discovered"}}`,
			want:     "至少一个 sources",
		},
		{
			name:     "source_must_be_in_hosts",
			manifest: `{"id":"dynsrc","name":"测试","runtime":"js","api":2,"adult":false,"hosts":["other.example.com"],"dynamicHosts":{"mode":"discovered","sources":["nav.example.com"]}}`,
			want:     "须同时声明在 hosts 中",
		},
		{
			name:     "source_url_rejects_dot_segments",
			manifest: `{"id":"dyndot","name":"测试","runtime":"js","api":2,"adult":false,"hosts":["nav.example.com"],"dynamicHosts":{"mode":"discovered","sources":["https://nav.example.com/a/../b"]}}`,
			want:     "路径无效",
		},
		{
			name:     "source_url_rejects_http_when_https_only",
			manifest: `{"id":"dynhttp","name":"测试","runtime":"js","api":2,"adult":false,"hosts":["nav.example.com"],"dynamicHosts":{"mode":"discovered","sources":["http://nav.example.com/nav"]}}`,
			want:     "协议不允许",
		},
		{
			name:     "source_url_rejects_nonstandard_port",
			manifest: `{"id":"dynport","name":"测试","runtime":"js","api":2,"adult":false,"hosts":["nav.example.com"],"dynamicHosts":{"mode":"discovered","sources":["https://nav.example.com:8443/nav"]}}`,
			want:     "非标准端口",
		},
	}
	for _, tc := range invalid {
		t.Run(tc.name, func(t *testing.T) {
			if _, err := parseModule([]byte(tc.manifest), []byte(`module.exports = {};`)); err == nil || !strings.Contains(err.Error(), tc.want) {
				t.Fatalf("parseModule error = %v, want substring %q", err, tc.want)
			}
		})
	}

	valid := `{"id":"dynok","name":"测试","runtime":"js","api":2,"adult":false,"hosts":["nav.example.com","*.cdn.example.com"],"dynamicHosts":{"mode":"discovered","sources":["https://nav.example.com/feed/nav.json","*.cdn.example.com"]}}`
	module, err := parseModule([]byte(valid), []byte(`module.exports = {};`))
	if err != nil {
		t.Fatalf("valid discovered manifest rejected: %v", err)
	}
	if module.manifest.DynamicHosts.effectiveMax() != dynamicHostsDefaultMax || !module.manifest.DynamicHosts.httpsOnly() {
		t.Fatalf("defaults = max %d, httpsOnly %v",
			module.manifest.DynamicHosts.effectiveMax(), module.manifest.DynamicHosts.httpsOnly())
	}

	// 接口版本 1 的老模块不该看到版本 2 的成员，否则模块一升级就报错。
	v1Dir := writeTestModule(t, `{"id":"v1gate","name":"旧版","runtime":"js","api":1,"adult":false}`, `
module.exports = {
  categories() {
    return [{ id: typeof host.setDynamicHosts, name: typeof host.dynamicHosts + "|" + typeof host.discoveredHosts }];
  },
};`)
	v1Module, err := readModule(v1Dir)
	if err != nil {
		t.Fatal(err)
	}
	categories, err := v1Module.provider(&moduleTestHost{}).Categories(context.Background(), false)
	if err != nil || len(categories) != 1 || categories[0].ID != "undefined" || categories[0].Name != "undefined|undefined" {
		t.Fatalf("v1 host exposed v2 dynamic host apis: %+v, %v", categories, err)
	}
}

func TestDynamicHostNormalizationAndSubdomainScope(t *testing.T) {
	// IP、保留后缀、公共后缀、带协议/端口的写法一律拒绝。
	for _, host := range []string{
		"", "localhost", "sub.localhost", "printer.local", "intranet.internal", "router.lan",
		"127.0.0.1", "8.8.8.8", "::1", "com", "co.uk", "pages.dev", "github.io",
		"*.site123.xyz", "https://site123.xyz", "site123.xyz:443",
		"bad.invalid", "bad.test", "bad.example", "bad.home.arpa",
	} {
		if normalized, err := normalizeDynamicHost(host); err == nil {
			t.Fatalf("normalizeDynamicHost(%q) unexpectedly succeeded with %q", host, normalized)
		}
	}
	for _, host := range []string{"Site123.XYZ.", "www.site123.xyz", "foo.pages.dev", "bar.github.io"} {
		if _, err := normalizeDynamicHost(host); err != nil {
			t.Fatalf("normalizeDynamicHost(%q) failed: %v", host, err)
		}
	}

	// www 前缀按下限收窄：允许 www 与它的子域，也放行裸域。
	wwwEntries := buildDynamicHostEntries([]string{"www.site123.xyz"}, true)
	for _, allowed := range []string{"site123.xyz", "www.site123.xyz", "api.site123.xyz", "v2.api.site123.xyz"} {
		if !dynamicHostMatches(wwwEntries, true, allowed) {
			t.Fatalf("www entry did not match %s", allowed)
		}
	}
	if dynamicHostMatches(wwwEntries, true, "other.xyz") {
		t.Fatal("www entry matched unrelated domain")
	}

	// 非 www 的子域只覆盖它自己和它的子域，不能反向放大到父域。
	subEntries := buildDynamicHostEntries([]string{"app.site123.xyz"}, true)
	if !dynamicHostMatches(subEntries, true, "app.site123.xyz") || !dynamicHostMatches(subEntries, true, "v2.app.site123.xyz") {
		t.Fatal("subdomain entry did not match itself or child")
	}
	for _, forbidden := range []string{"site123.xyz", "api.site123.xyz"} {
		if dynamicHostMatches(subEntries, true, forbidden) {
			t.Fatalf("subdomain entry widened to %s", forbidden)
		}
	}

	// 共享后缀托管域名（*.pages.dev）也按租户收窄。
	hostedEntries := buildDynamicHostEntries([]string{"www.tenant.pages.dev"}, true)
	if !dynamicHostMatches(hostedEntries, true, "tenant.pages.dev") || !dynamicHostMatches(hostedEntries, true, "api.tenant.pages.dev") {
		t.Fatal("hosted tenant entry did not match tenant root/subdomain")
	}
	if dynamicHostMatches(hostedEntries, true, "other.pages.dev") || dynamicHostMatches(hostedEntries, true, "pages.dev") {
		t.Fatal("hosted tenant entry widened to shared suffix")
	}

	wwwPublicSuffix := buildDynamicHostEntries([]string{"www.pages.dev"}, true)
	if dynamicHostMatches(wwwPublicSuffix, true, "pages.dev") || dynamicHostMatches(wwwPublicSuffix, true, "other.pages.dev") {
		t.Fatal("www.<publicsuffix> widened to shared suffix")
	}
}

func TestDiscoveredModeEndToEndAndSourceURLPrefix(t *testing.T) {
	var seenJumpAuth, seenJumpCookie atomic.Value
	transport := stubRoundTrip(func(request *http.Request) (*http.Response, error) {
		switch request.URL.String() {
		case "https://nav.demo-site.org/feed/nav.json?v=1":
			return stubHTTPResponse(request, http.StatusOK, map[string]string{"Content-Type": "application/json"},
				`{"url":"https:\/\/mirror-a.demo-site.xyz\/home","plain":"http://insecure-only.demo-site.xyz"}`), nil
		case "https://nav.demo-site.org/other/page.html":
			// 不是清单声明的导航 source，正文里的域名不能进白名单。
			return stubHTTPResponse(request, http.StatusOK, map[string]string{"Content-Type": "text/html"},
				`<a href="https://untrusted.demo-site.xyz/">evil</a>`), nil
		case "https://nav.demo-site.org/go/noredir":
			return stubHTTPResponse(request, http.StatusFound, map[string]string{"Location": "https://mirror-b.demo-site.xyz/enter"}, ""), nil
		case "https://nav.demo-site.org/go/chain":
			return stubHTTPResponse(request, http.StatusFound, map[string]string{"Location": "https://jump.demo-site.xyz/step"}, ""), nil
		case "https://jump.demo-site.xyz/step":
			seenJumpAuth.Store(request.Header.Get("Authorization"))
			seenJumpCookie.Store(request.Header.Get("Cookie"))
			return stubHTTPResponse(request, http.StatusFound, map[string]string{"Location": "https://final.demo-site.xyz/ok"}, ""), nil
		case "https://final.demo-site.xyz/ok":
			return stubHTTPResponse(request, http.StatusOK, map[string]string{"Content-Type": "text/plain"}, "landed"), nil
		case "https://mirror-a.demo-site.xyz/api/list":
			return stubHTTPResponse(request, http.StatusOK, map[string]string{"Content-Type": "text/plain"}, "from-a"), nil
		case "https://final.demo-site.xyz/api/list":
			return stubHTTPResponse(request, http.StatusOK, map[string]string{"Content-Type": "text/plain"}, "from-final"), nil
		default:
			return stubHTTPResponse(request, http.StatusNotFound, nil, "not found"), nil
		}
	})

	dataDir := t.TempDir()
	downloader := &Downloader{
		cfg:           Config{dataDir: dataDir},
		client:        &http.Client{Transport: transport},
		providerHosts: map[string]string{},
		diagnostics:   newDiagnosticLog(dataDir),
	}

	directory := writeTestModule(t, `{
  "id": "disctest",
  "name": "导航测试",
  "version": "1.0.0",
  "runtime": "js",
  "api": 2,
  "adult": false,
  "hosts": ["nav.demo-site.org"],
  "dynamicHosts": {
    "mode": "discovered",
    "sources": ["https://nav.demo-site.org/feed/nav.json", "https://nav.demo-site.org/go/"],
    "max": 3
  }
}`, `
module.exports = {
  categories() {
    host.fetch({ url: "https://nav.demo-site.org/other/page.html" });
    let rejectedUntrusted = false;
    try { host.setDynamicHosts(["untrusted.demo-site.xyz"]); } catch (e) { rejectedUntrusted = true; }

    host.fetch({ url: "https://nav.demo-site.org/feed/nav.json?v=1" });
    let rejectedHttpOnly = false;
    try { host.setDynamicHosts(["insecure-only.demo-site.xyz"]); } catch (e) { rejectedHttpOnly = true; }

    const noRedir = host.fetch({ url: "https://nav.demo-site.org/go/noredir", noRedirect: true });
    const chain = host.fetch({
      url: "https://nav.demo-site.org/go/chain",
      followRedirects: true,
      headers: { Authorization: "Bearer secret", Cookie: "sid=1" },
    });

    const active = host.setDynamicHosts(["mirror-a.demo-site.xyz", "mirror-b.demo-site.xyz", "final.demo-site.xyz"]);
    const respA = host.fetch({ url: "https://mirror-a.demo-site.xyz/api/list" });
    const respFinal = host.fetch({ url: "https://final.demo-site.xyz/api/list" });

    let rejectedPlainHttp = false;
    try { host.fetch({ url: "http://mirror-a.demo-site.xyz/api/list" }); } catch (e) { rejectedPlainHttp = true; }
    let rejectedBadPort = false;
    try { host.fetch({ url: "https://mirror-a.demo-site.xyz:8443/api/list" }); } catch (e) { rejectedBadPort = true; }

    return [{
      id: [rejectedUntrusted, rejectedHttpOnly, noRedir.status, noRedir.headers.Location[0], chain.url, rejectedPlainHttp, rejectedBadPort].join("|"),
      name: [active.join(","), respA.body, respFinal.body, host.discoveredHosts().join(",")].join("|"),
    }];
  },
};`)

	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	categories, err := module.provider(downloader).Categories(context.Background(), false)
	if err != nil {
		t.Fatalf("categories error = %v", err)
	}
	wantID := "true|true|302|https://mirror-b.demo-site.xyz/enter|https://final.demo-site.xyz/ok|true|true"
	if len(categories) != 1 || categories[0].ID != wantID {
		t.Fatalf("id = %q, want %q", categories[0].ID, wantID)
	}
	if !strings.HasPrefix(categories[0].Name, "mirror-a.demo-site.xyz,mirror-b.demo-site.xyz,final.demo-site.xyz|from-a|from-final|") {
		t.Fatalf("name = %q", categories[0].Name)
	}
	// 跨域跳转不能把凭证带过去。
	if auth, _ := seenJumpAuth.Load().(string); auth != "" {
		t.Fatalf("cross-host redirect leaked Authorization: %q", auth)
	}
	if cookie, _ := seenJumpCookie.Load().(string); cookie != "" {
		t.Fatalf("cross-host redirect leaked Cookie: %q", cookie)
	}
}

func TestScriptModePersistenceSubsystemIntegrationAndCleanup(t *testing.T) {
	dataDir := t.TempDir()
	engine, err := newNativeEngine(dataDir, t.TempDir(), "")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		_, _ = engine.uninstallModule("scriptdyn")
		_, _ = engine.uninstallModule("staticowner")
	})

	// 静态站源占住 owned.demo-site.xyz，动态注册必须抢不过它。
	staticManifest := `{"id":"staticowner","name":"静态站源","version":"1.0.0","runtime":"js","api":1,"adult":false,"hosts":["owned.demo-site.xyz"]}`
	staticPackage := testModulePackage(t, "", map[string]string{moduleManifest: staticManifest, moduleEntry: `module.exports = {};`})
	staticPrepared, err := engine.prepareModule(context.Background(), staticPackage, "", "", false)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := engine.installModule(staticPrepared.Token); err != nil {
		t.Fatal(err)
	}

	scriptManifest := `{
  "id": "scriptdyn",
  "name": "动态脚本站",
  "version": "1.0.0",
  "runtime": "js",
  "api": 2,
  "adult": false,
  "hosts": ["nav.demo-site.org"],
  "browserFingerprint": true,
  "capabilities": ["mediaAuth"],
  "mediaAuthPaths": ["/key/"],
  "dynamicHosts": {
    "mode": "script",
    "max": 2,
    "includeSubdomains": true
  }
}`
	scriptCode := `
module.exports = {
  categories() {
    let rejectedOwned = false;
    try { host.setDynamicHosts(["owned.demo-site.xyz"]); } catch (e) { rejectedOwned = true; }
    let rejectedTooMany = false;
    try { host.setDynamicHosts(["a.demo-site.xyz", "b.demo-site.xyz", "c.demo-site.xyz"]); } catch (e) { rejectedTooMany = true; }
    const active = host.setDynamicHosts(["www.alpha.demo-site.xyz"]);
    return [{ id: rejectedOwned + "|" + rejectedTooMany, name: active.join(",") + "|" + host.dynamicHosts().join(",") }];
  },
  mediaAuthorization(address) {
    return { header: "X-Auth", value: address };
  },
  rejectMediaAuthorization() {},
};`
	pkg := testModulePackage(t, "", map[string]string{moduleManifest: scriptManifest, moduleEntry: scriptCode})
	prepared, err := engine.prepareModule(context.Background(), pkg, "", "", false)
	if err != nil {
		t.Fatal(err)
	}
	if prepared.API != 2 || prepared.DynamicHosts == nil || prepared.DynamicHosts.Mode != "script" ||
		prepared.DynamicHosts.Max != 2 || !prepared.DynamicHosts.IncludeSubdomains || len(prepared.DynamicHosts.Active) != 0 {
		t.Fatalf("prepared dynamicHosts = %+v", prepared.DynamicHosts)
	}
	if _, err := engine.installModule(prepared.Token); err != nil {
		t.Fatal(err)
	}

	provider, ok := engine.downloader.provider("scriptdyn")
	if !ok {
		t.Fatal("scriptdyn not loaded")
	}
	// 注册动态域名后，旧的首选站点（已不在白名单）要被清掉。
	engine.downloader.RememberSite("scriptdyn", "https://stale.demo-site.xyz")
	categories, err := provider.Categories(context.Background(), false)
	if err != nil || len(categories) != 1 || categories[0].ID != "true|true" ||
		categories[0].Name != "www.alpha.demo-site.xyz|www.alpha.demo-site.xyz" {
		t.Fatalf("categories = %+v, %v", categories, err)
	}
	if site := engine.downloader.PreferredSite("scriptdyn"); site != "" {
		t.Fatalf("stale preferred site was not cleared: %q", site)
	}

	// 动态域名要能推到站源解析、指纹通道与媒体鉴权三处。
	if source := ProviderSourceForURL("https://api.alpha.demo-site.xyz/v1"); source != "scriptdyn" {
		t.Fatalf("ProviderSourceForURL dynamic = %q, want scriptdyn", source)
	}
	browser, ok := engine.downloader.client.Transport.(*huangguoBrowserTransport)
	if !ok {
		t.Fatal("downloader client is not the browser fingerprint transport")
	}
	if source := browser.source(&url.URL{Scheme: "https", Host: "api.alpha.demo-site.xyz"}); source != "scriptdyn" {
		t.Fatalf("browserFingerprint dynamic = %q, want scriptdyn", source)
	}
	authorizer, ok := providerAs[MediaAuthorizer](provider)
	if !ok {
		t.Fatal("mediaAuth missing")
	}
	httpsKey, _ := url.Parse("https://api.alpha.demo-site.xyz/key/1")
	httpKey, _ := url.Parse("http://api.alpha.demo-site.xyz/key/1")
	if !authorizer.AuthorizesMedia(httpsKey) || authorizer.AuthorizesMedia(httpKey) {
		t.Fatal("mediaAuth did not follow dynamic host httpsOnly rules")
	}

	listed, err := engine.modules()
	if err != nil {
		t.Fatal(err)
	}
	var found *nativeModuleInfo
	for index := range listed {
		if listed[index].ID == "scriptdyn" {
			found = &listed[index]
			break
		}
	}
	if found == nil || found.DynamicHosts == nil || !slices.Equal(found.DynamicHosts.Active, []string{"www.alpha.demo-site.xyz"}) {
		t.Fatalf("listed module dynamic hosts = %+v", found)
	}

	// 重启（重新 loadModules）后要从磁盘恢复。
	engine.downloader.loadModules()
	reloaded, ok := engine.downloader.provider("scriptdyn")
	if !ok {
		t.Fatal("scriptdyn missing after reload")
	}
	if !reloaded.(*jsProvider).module.allowsDynamicHost("api.alpha.demo-site.xyz") {
		t.Fatal("dynamic hosts were not restored from disk after reload")
	}

	// 清单策略一变（max 2 → 3），旧记录按指纹失效。
	changedManifest := strings.Replace(scriptManifest, `"max": 2`, `"max": 3`, 1)
	changedPackage := testModulePackage(t, "", map[string]string{moduleManifest: changedManifest, moduleEntry: scriptCode})
	preparedChanged, err := engine.prepareModule(context.Background(), changedPackage, "", "", false)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := engine.installModule(preparedChanged.Token); err != nil {
		t.Fatal(err)
	}
	afterChange, _ := engine.downloader.provider("scriptdyn")
	if hosts := afterChange.(*jsProvider).module.dynamicHostsSnapshot(); len(hosts) != 0 {
		t.Fatalf("dynamic hosts survived policy change: %v", hosts)
	}

	if _, err := afterChange.Categories(context.Background(), false); err != nil {
		t.Fatal(err)
	}
	storedPath := engine.downloader.dynamicHostsPath("scriptdyn")
	if _, err := os.Stat(storedPath); err != nil {
		t.Fatalf("persisted dynamic hosts missing: %v", err)
	}
	if _, err := engine.uninstallModule("scriptdyn"); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(storedPath); !os.IsNotExist(err) {
		t.Fatalf("persisted dynamic hosts not deleted on uninstall: %v", err)
	}
}

func TestFollowRedirectsValidatedAcrossAllAPIVersions(t *testing.T) {
	var evilHits atomic.Int32
	var allowedAuth atomic.Value
	transport := stubRoundTrip(func(request *http.Request) (*http.Response, error) {
		switch request.URL.String() {
		case "https://origin.demo-site.org/to-allowed":
			return stubHTTPResponse(request, http.StatusFound, map[string]string{"Location": "https://mirror.demo-site.org/ok"}, ""), nil
		case "https://mirror.demo-site.org/ok":
			allowedAuth.Store(request.Header.Get("Authorization"))
			return stubHTTPResponse(request, http.StatusOK, map[string]string{"Content-Type": "text/plain"}, "allowed-ok"), nil
		case "https://origin.demo-site.org/to-evil":
			return stubHTTPResponse(request, http.StatusFound, map[string]string{"Location": "https://evil.other-site.org/steal"}, ""), nil
		case "https://evil.other-site.org/steal":
			evilHits.Add(1)
			return stubHTTPResponse(request, http.StatusOK, nil, "stolen"), nil
		default:
			return stubHTTPResponse(request, http.StatusNotFound, nil, "not found"), nil
		}
	})

	downloader := &Downloader{
		cfg:           Config{Retries: 1},
		client:        &http.Client{Transport: transport},
		limiter:       newRequestLimiter(3, 0),
		providerHosts: map[string]string{},
	}

	// 接口版本 1 的老模块也必须逐跳校验，不能只有版本 2 才有白名单。
	directory := writeTestModule(t, `{"id":"v1redir","name":"旧版跳转","runtime":"js","api":1,"adult":false,"hosts":["origin.demo-site.org","mirror.demo-site.org"]}`, `
module.exports = {
  categories() {
    const ok = host.fetch({
      url: "https://origin.demo-site.org/to-allowed",
      followRedirects: true,
      headers: { Authorization: "Bearer secret" },
    });
    const textOk = host.fetchText({ url: "https://origin.demo-site.org/to-allowed" });
    return [{ id: ok.body + "|" + ok.url, name: textOk.body + "|" + textOk.url }];
  },
  catalogPage(page, category) {
    if (category === "fetch") {
      host.fetch({ url: "https://origin.demo-site.org/to-evil", followRedirects: true });
    } else {
      host.fetchText({ url: "https://origin.demo-site.org/to-evil" });
    }
    return { items: [], hasMore: false };
  },
};`)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	provider := module.provider(downloader)
	ctx := context.Background()

	categories, err := provider.Categories(ctx, false)
	if err != nil || len(categories) != 1 ||
		categories[0].ID != "allowed-ok|https://mirror.demo-site.org/ok" ||
		categories[0].Name != "allowed-ok|https://mirror.demo-site.org/ok" {
		t.Fatalf("allowed redirects = %+v, %v", categories, err)
	}
	if auth, _ := allowedAuth.Load().(string); auth != "" {
		t.Fatalf("cross-host redirect leaked Authorization: %q", auth)
	}
	if _, _, err := provider.CatalogPage(ctx, 1, "fetch"); err == nil || !strings.Contains(err.Error(), "evil.other-site.org") {
		t.Fatalf("v1 fetch redirect to undeclared host error = %v", err)
	}
	if _, _, err := provider.CatalogPage(ctx, 1, "fetchText"); err == nil || !strings.Contains(err.Error(), "evil.other-site.org") {
		t.Fatalf("v1 fetchText redirect to undeclared host error = %v", err)
	}
	if hits := evilHits.Load(); hits != 0 {
		t.Fatalf("undeclared redirect target was contacted %d times", hits)
	}
}

func TestPublicNetworkOnlyBlocksPrivateDialAndAllowsConfiguredProxy(t *testing.T) {
	var directHits atomic.Int32
	localTarget := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, _ *http.Request) {
		directHits.Add(1)
		_, _ = writer.Write([]byte("secret-local"))
	}))
	defer localTarget.Close()

	directClient := &http.Client{Transport: publicSafeTestTransport(nil)}
	request, err := http.NewRequestWithContext(withPublicNetworkOnly(context.Background()), http.MethodGet, localTarget.URL, nil)
	if err != nil {
		t.Fatal(err)
	}
	if response, err := directClient.Do(request); err == nil {
		response.Body.Close()
		t.Fatal("publicNetworkOnly allowed direct request to 127.0.0.1")
	}
	if hits := directHits.Load(); hits != 0 {
		t.Fatalf("local target was hit %d times", hits)
	}

	var mu sync.Mutex
	var proxiedHosts []string
	proxyServer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		mu.Lock()
		proxiedHosts = append(proxiedHosts, request.Host)
		mu.Unlock()
		_, _ = writer.Write([]byte("via-proxy"))
	}))
	defer proxyServer.Close()

	proxyURL, err := url.Parse(proxyServer.URL)
	if err != nil {
		t.Fatal(err)
	}
	proxiedClient := &http.Client{Transport: publicSafeTestTransport(http.ProxyURL(proxyURL))}

	publicRequest, err := http.NewRequestWithContext(withPublicNetworkOnly(context.Background()), http.MethodGet, "http://alpha.demo-site.xyz/ping", nil)
	if err != nil {
		t.Fatal(err)
	}
	response, err := proxiedClient.Do(publicRequest)
	if err != nil {
		t.Fatalf("proxied public dynamic host failed: %v", err)
	}
	body, _ := io.ReadAll(response.Body)
	response.Body.Close()
	if string(body) != "via-proxy" {
		t.Fatalf("proxied response = %q", string(body))
	}

	// 走代理也不能打内网：域名层就先拦下来，代理根本收不到请求。
	privateRequest, err := http.NewRequestWithContext(withPublicNetworkOnly(context.Background()), http.MethodGet, "http://127.0.0.1/admin", nil)
	if err != nil {
		t.Fatal(err)
	}
	if response, err := proxiedClient.Do(privateRequest); err == nil {
		response.Body.Close()
		t.Fatal("private IP target was allowed through proxy")
	}

	mu.Lock()
	defer mu.Unlock()
	if !slices.Equal(proxiedHosts, []string{"alpha.demo-site.xyz"}) {
		t.Fatalf("proxied hosts = %v", proxiedHosts)
	}
}

func TestDiscoveredModeResolveRedirectsRecordsTarget(t *testing.T) {
	directory := writeTestModule(t, `{
  "id": "rdisc",
  "name": "跳转发现",
  "runtime": "js",
  "api": 2,
  "adult": false,
  "hosts": ["nav.demo-site.org"],
  "dynamicHosts": {
    "mode": "discovered",
    "sources": ["nav.demo-site.org"]
  }
}`, `
module.exports = {
  categories() {
    const resolved = host.resolveRedirects(["https://nav.demo-site.org/enter"]);
    const active = host.setDynamicHosts(["resolved.demo-site.xyz"]);
    return [{ id: resolved[0], name: active.join(",") }];
  },
};`)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	host := &moduleTestHost{
		resolveRedirect: func(context.Context, string) (string, error) {
			return "https://resolved.demo-site.xyz/home", nil
		},
	}
	categories, err := module.provider(host).Categories(context.Background(), false)
	if err != nil || len(categories) != 1 ||
		categories[0].ID != "https://resolved.demo-site.xyz/home" || categories[0].Name != "resolved.demo-site.xyz" {
		t.Fatalf("categories = %+v, %v", categories, err)
	}
}

func TestModuleIndexAcceptsV1AndV2AndRejectsFuture(t *testing.T) {
	hash := strings.Repeat("a", 64)
	raw, err := json.Marshal(map[string]any{
		"format": moduleIndexFormat,
		"modules": []moduleIndexEntry{
			{ID: "alpha", Name: "Alpha v1", Version: "1.9.0", API: 1, Repo: "guoapp-modules/alpha", Tag: "v1.9.0", SHA256: map[string]string{moduleManifest: hash, moduleEntry: hash}},
			{ID: "beta", Name: "Beta v2", Version: "2.0.0", API: 2, Repo: "guoapp-modules/beta", Tag: "v2.0.0", SHA256: map[string]string{moduleManifest: hash, moduleEntry: hash}},
			{ID: "future", Name: "Future", Version: "3.0.0", API: moduleAPIVersion + 1, Repo: "guoapp-modules/future", Tag: "v3.0.0", SHA256: map[string]string{moduleManifest: hash, moduleEntry: hash}},
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	entries, err := parseModuleIndex(raw)
	if err != nil {
		t.Fatal(err)
	}
	var ids []string
	for _, entry := range entries {
		ids = append(ids, entry.ID)
	}
	if !slices.Equal(ids, []string{"alpha", "beta"}) {
		t.Fatalf("entries = %+v", entries)
	}
}

func TestDynamicHostsDirectoryIgnoredByModuleScanner(t *testing.T) {
	dataDir := t.TempDir()
	engine := &nativeEngine{
		downloader:     &Downloader{cfg: Config{dataDir: dataDir}},
		cacheDirectory: t.TempDir(),
	}
	directory := filepath.Join(engine.downloader.moduleRoot(), dynamicHostsDirectory)
	if err := os.MkdirAll(directory, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(directory, "ghost.json"), []byte(`{}`), 0o600); err != nil {
		t.Fatal(err)
	}
	items, err := engine.modules()
	if err != nil || len(items) != 0 {
		t.Fatalf("modules() exposed hidden dynamic hosts directory: %+v, %v", items, err)
	}
}
