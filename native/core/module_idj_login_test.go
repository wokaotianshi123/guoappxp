package core

import (
	"context"
	"encoding/hex"
	"encoding/json"
	"errors"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func idjTestProvider(t *testing.T, script string) Provider {
	t.Helper()
	adapted, err := idjProviderScript([]byte(script))
	if err != nil {
		t.Fatalf("转换失败: %v", err)
	}
	module, err := parseModule([]byte(`{"id":"com-idj-account","name":"账号测试","runtime":"js","api":1,"adult":false,"hosts":["cdn.example.com","hongguoduanju.com"],"idjType":"shortdrama","idjLogin":true,"idjCapabilities":["authQrStart","authQrPoll","accountProfile","accountLogout"]}`), adapted)
	if err != nil {
		t.Fatalf("parseModule: %v", err)
	}
	return module.provider(&moduleTestHost{state: map[string][]byte{}})
}

// 红果的播放流带 CENC 内容密钥；桥接必须把 key 转成 cencKey（Base64），
// 否则播放器解不了密，恢复流程会反复向插件取流，最后判「所有线路失败」。
func TestIDJStreamKeepsCENCKey(t *testing.T) {
	provider := idjTestProvider(t, `export default {
  home() { return {categories: [{id: "1", name: "全部"}]}; },
  category() { return {items: [{id: "d1", title: "测试剧"}], hasMore: false}; },
  detail() { return {title: "测试剧", lines: [{name: "线路", episodes: [{id: "e1", name: "第1集"}]}]}; },
  play() {
    return {streams: [
      {url: "https://cdn.example.com/e1.mp4", format: "mp4", key: "00112233445566778899aabbccddeeff", height: 720},
      {url: "https://cdn.example.com/e1-1080.mp4", format: "mp4", key: "ffeeddccbbaa99887766554433221100", height: 1080}
    ]};
  }
};`)
	ctx := context.Background()
	_, chapters, err := provider.Detail(ctx, "d1")
	if err != nil || len(chapters) != 1 {
		t.Fatalf("detail = %+v, %v", chapters, err)
	}
	media, err := provider.ResolveMedia(ctx, Task{Chapter: chapters[0]})
	if err != nil {
		t.Fatalf("resolveMedia: %v", err)
	}
	if got := hex.EncodeToString(media.CENCKey); got != "ffeeddccbbaa99887766554433221100" {
		t.Fatalf("默认流应选最高画质且带解密密钥，实际 key=%q url=%q", got, media.URL)
	}
	if media.Quality != 1080 || len(media.Variants) != 1 {
		t.Fatalf("画质/变体 = %d / %d", media.Quality, len(media.Variants))
	}
	if got := hex.EncodeToString(media.Variants[0].CENCKey); got != "00112233445566778899aabbccddeeff" {
		t.Fatalf("备用画质没有密钥: %q", got)
	}
}

// 插件用 host.error('E_LOGIN_REQUIRED', …) 表示需要登录，核心要把它映射成
// SourceLoginError，前端才会显示「去登录」而不是普通取流失败。
func TestIDJLoginRequiredMapsToSourceLogin(t *testing.T) {
	provider := idjTestProvider(t, `export default {
  home() { return {categories: [{id: "1", name: "全部"}]}; },
  category() { return {items: [{id: "d1", title: "测试剧"}], hasMore: false}; },
  detail() { return {title: "测试剧", lines: [{name: "线路", episodes: [{id: "e1", name: "第1集"}]}]}; },
  play() { throw host.error('E_LOGIN_REQUIRED', '请登录爱果账号'); }
};`)
	ctx := context.Background()
	_, chapters, err := provider.Detail(ctx, "d1")
	if err != nil {
		t.Fatal(err)
	}
	_, err = provider.ResolveMedia(ctx, Task{Chapter: chapters[0]})
	if err == nil {
		t.Fatal("未登录时取流应失败")
	}
	if !strings.Contains(err.Error(), "登录") {
		t.Fatalf("错误信息 = %v", err)
	}
	var login SourceLoginError
	if !errors.As(err, &login) {
		t.Fatalf("错误类型 = %T，期望 SourceLoginError", err)
	}
}

// 账号函数经桥接的 account 分发调用：profile → accountProfile，
// qrStart → authQrStart，qrPoll → authQrPoll。
func TestIDJAccountBridgeDispatch(t *testing.T) {
	provider := idjTestProvider(t, `export default {
  home() { return {categories: []}; },
  category() { return {items: [], hasMore: false}; },
  detail() { return {lines: []}; },
  play() { return {streams: []}; },
  authQrStart() { return {token: "qr-token", qrImage: "data:image/png;base64,AAA", expiresIn: 120}; },
  authQrPoll({token}) { return {status: token === "qr-token" ? "confirmed" : "failed"}; },
  accountProfile() { return {loggedIn: true, id: "u1", nickname: "测试用户"}; },
  accountLogout() { return {ok: true}; }
};`)
	js, ok := provider.(*jsProvider)
	if !ok {
		t.Fatalf("provider 类型 = %T", provider)
	}
	ctx := context.Background()
	var start map[string]any
	if err := js.call(ctx, "account", &start, "qrStart", nil); err != nil {
		t.Fatalf("qrStart: %v", err)
	}
	if start["token"] != "qr-token" {
		t.Fatalf("qrStart = %+v", start)
	}
	var poll map[string]any
	if err := js.call(ctx, "account", &poll, "qrPoll", map[string]any{"token": "qr-token"}); err != nil {
		t.Fatalf("qrPoll: %v", err)
	}
	if poll["status"] != "confirmed" {
		t.Fatalf("qrPoll = %+v", poll)
	}
	var profile map[string]any
	if err := js.call(ctx, "account", &profile, "profile", nil); err != nil {
		t.Fatalf("profile: %v", err)
	}
	if profile["loggedIn"] != true || profile["nickname"] != "测试用户" {
		t.Fatalf("profile = %+v", profile)
	}
}

// 登录 / cookieShare 清单字段要被翻译并持久到模块清单里，旧转换逻辑把它们丢了。
func TestIDJManifestKeepsLoginFields(t *testing.T) {
	raw := []byte(`{
	  "schema": 1, "id": "com.idj.bundled.hongguo", "name": "多多红果", "type": "shortdrama",
	  "adult": false, "entry": "hongguo.js", "loginUrl": "https://hongguoduanju.com/",
	  "permissions": {
	    "http": ["hongguoduanju.com"],
	    "login": true,
	    "cookieShare": [{"from": "hongguoduanju.com", "to": ["*.fqnovel.com"], "names": ["sessionid"]}]
	  },
	  "capabilities": ["home", "play", "authQrStart", "authQrPoll", "accountProfile"]
	}`)
	var idj map[string]any
	if err := json.Unmarshal(raw, &idj); err != nil {
		t.Fatal(err)
	}
	encoded, err := idjModuleManifest(idj, "com-idj-bundled-hongguo")
	if err != nil {
		t.Fatal(err)
	}
	var manifest ModuleManifest
	if err := json.Unmarshal(encoded, &manifest); err != nil {
		t.Fatal(err)
	}
	if !manifest.IDJLogin || manifest.IDJLoginURL != "https://hongguoduanju.com/" {
		t.Fatalf("登录字段 = %v / %q", manifest.IDJLogin, manifest.IDJLoginURL)
	}
	if len(manifest.IDJCookieShare) != 1 || manifest.IDJCookieShare[0].To[0] != "*.fqnovel.com" {
		t.Fatalf("cookieShare = %+v", manifest.IDJCookieShare)
	}
	if len(manifest.IDJCapabilities) != 5 {
		t.Fatalf("capabilities = %+v", manifest.IDJCapabilities)
	}
}

// 同一集的取流结果在 TTL 内只解析一次，并发的重复请求合并到第一次。
func TestNativeResolveCacheDedupes(t *testing.T) {
	engine := &nativeEngine{}
	var calls atomic.Int32
	load := func() (ProviderMedia, error) {
		calls.Add(1)
		time.Sleep(40 * time.Millisecond)
		return ProviderMedia{URL: "https://cdn.example.com/a.mp4"}, nil
	}
	ctx := context.Background()
	first, err := engine.nativeResolveCached(ctx, "key", false, load)
	if err != nil || first.URL == "" {
		t.Fatalf("first = %+v, %v", first, err)
	}
	if _, err := engine.nativeResolveCached(ctx, "key", false, load); err != nil {
		t.Fatal(err)
	}
	if calls.Load() != 1 {
		t.Fatalf("缓存未命中：调用 %d 次", calls.Load())
	}

	var wg sync.WaitGroup
	for range 6 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			_, _ = engine.nativeResolveCached(ctx, "another", false, load)
		}()
	}
	wg.Wait()
	if calls.Load() != 2 {
		t.Fatalf("并发请求应合并成一次解析，实际 %d 次", calls.Load())
	}

	if _, err := engine.nativeResolveCached(ctx, "key", true, load); err != nil {
		t.Fatal(err)
	}
	if calls.Load() != 3 {
		t.Fatalf("force 应绕过缓存，实际 %d 次", calls.Load())
	}
}
func TestModuleCookieStorePersistsAndShares(t *testing.T) {
	const id = "persist-cookie-test"
	host := &moduleTestHost{state: map[string][]byte{}}
	moduleCookieStores.Delete(id)

	address, _ := url.Parse("https://hongguoduanju.com/")
	store := moduleCookies(id, host)
	store.SetCookies(address, []*http.Cookie{{Name: "sessionid", Value: "abc", Domain: "hongguoduanju.com", Path: "/"}})
	store.Flush()

	// 模拟进程重启：丢掉内存里的罐，用同一份宿主状态重建。
	moduleCookieStores.Delete(id)
	reopened := moduleCookies(id, host)
	got := reopened.Cookies(address)
	if len(got) != 1 || got[0].Value != "abc" {
		t.Fatalf("重建后 Cookie = %+v", got)
	}

	api, _ := url.Parse("https://api5-normal-sinfonlinea.fqnovel.com/")
	manifest := ModuleManifest{IDJCookieShare: []IDJCookieShare{{
		From:  "hongguoduanju.com",
		To:    []string{"*.fqnovel.com"},
		Names: []string{"sessionid"},
	}}}
	if header := reopened.SharedHeader(manifest, api); header != "sessionid=abc" {
		t.Fatalf("cookieShare 头 = %q", header)
	}
	reopened.Clear()
	if len(reopened.Cookies(address)) != 0 {
		t.Fatal("退出登录后 Cookie 未清空")
	}
	moduleCookieStores.Delete(id)
}
