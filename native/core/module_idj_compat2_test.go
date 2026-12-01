package core

import (
	"context"
	"strings"
	"testing"
)

func idjTestManifest(t *testing.T, id, name string, hosts ...string) []byte {
	t.Helper()
	raw := map[string]any{
		"id": id, "name": name, "version": "1.0.0", "type": "video",
		"permissions": map[string]any{"http": hosts},
	}
	module, err := idjModuleManifest(raw, id)
	if err != nil {
		t.Fatalf("转换清单失败: %v", err)
	}
	return module
}

// 「全部」分类（空 id）要用首页 items 兜底，不能把空 id 传给插件。
func TestIDJBridgeEmptyCategoryUsesHome(t *testing.T) {
	code := []byte(`export default {
  home() { return { categories: [{id:'hot',name:'热播'}], items: [{id:'d1',title:'测试剧'}] }; },
  category({id, page}) { if (!id) throw host.error('E_PARSE','未知列表'); return {items:[], page:page, hasMore:false}; }
};`)
	adapted, err := idjProviderScript(code)
	if err != nil {
		t.Fatal(err)
	}
	module, err := parseModule(idjTestManifest(t, "idjempty", "空分类"), adapted)
	if err != nil {
		t.Fatal(err)
	}
	p := module.provider(&moduleTestHost{state: map[string][]byte{}})
	items, more, err := p.CatalogPage(context.Background(), 1, "")
	if err != nil {
		t.Fatalf("空分类不应报错: %v", err)
	}
	if len(items) != 1 || items[0].SourceID != "d1" || more {
		t.Fatalf("items = %+v, more=%v", items, more)
	}
}

// idj 的 play({line,episodeId,id}) 里 id 是剧集 id；传成 episodeId 会被判「短视频不存在」。
func TestIDJBridgePlayPassesSeriesID(t *testing.T) {
	code := []byte(`export default {
  home() { return { categories: [{id:'hot',name:'热播'}] }; },
  category({id, page}) { return {items:[{id:'d1',title:'测试剧'}], page:page, hasMore:false}; },
  detail({id}) { return {title:'测试剧', lines:[{name:'线路一', episodes:[{id:'e1',name:'第1集'}]}]}; },
  play({line, episodeId, id}) {
    if (id !== 'd1') throw host.error('E_NOT_FOUND', '短视频不存在');
    return {streams:[{url:'https://cdn.example.com/1.m3u8'}]};
  }
};`)
	adapted, err := idjProviderScript(code)
	if err != nil {
		t.Fatal(err)
	}
	module, err := parseModule(idjTestManifest(t, "idjplay", "播放"), adapted)
	if err != nil {
		t.Fatal(err)
	}
	p := module.provider(&moduleTestHost{state: map[string][]byte{}})
	drama, chapters, err := p.Detail(context.Background(), "d1")
	if err != nil || len(chapters) != 1 {
		t.Fatalf("detail = %+v, %d 集, %v", drama, len(chapters), err)
	}
	media, err := p.ResolveMedia(context.Background(), Task{DramaID: drama.ID, Chapter: chapters[0]})
	if err != nil {
		t.Fatalf("取流失败: %v", err)
	}
	if media.URL != "https://cdn.example.com/1.m3u8" {
		t.Fatalf("url = %q", media.URL)
	}
}

type cookieTestHost struct {
	moduleTestHost
	seen []HTTPRequest
}

func (h *cookieTestHost) Fetch(_ context.Context, request HTTPRequest) (HTTPResponse, error) {
	h.seen = append(h.seen, request)
	headers := map[string][]string{}
	if strings.Contains(request.URL, "/set") {
		headers["Set-Cookie"] = []string{"sid=abc; Path=/"}
	}
	return HTTPResponse{Status: 200, Header: headers, Body: []byte("ok")}, nil
}

// iDuanJu 的 host.http 会自动带本插件 cookie；本站要按模块维持 Cookie 罐。
func TestModuleCookieJarPerModule(t *testing.T) {
	code := []byte(`module.exports = { categories: function () {
  host.fetch({ url: 'https://a.example.com/set' });
  var sid = host.cookie.get('https://a.example.com/', 'sid');
  host.cookie.set('https://a.example.com/', 'extra', '1');
  host.fetch({ url: 'https://a.example.com/check' });
  return [{ id: '1', name: 'sid=' + sid }];
} };`)
	module, err := parseModule([]byte(`{"id":"cookietest","name":"t","runtime":"js","api":1,"adult":false,"hosts":["a.example.com"]}`), code)
	if err != nil {
		t.Fatal(err)
	}
	host := &cookieTestHost{moduleTestHost: moduleTestHost{state: map[string][]byte{}}}
	p := module.provider(host)
	categories, err := p.Categories(context.Background(), false)
	if err != nil {
		t.Fatalf("categories 失败: %v", err)
	}
	if len(categories) != 1 || categories[0].Name != "sid=abc" {
		t.Fatalf("categories = %+v（host.cookie 没读到 Set-Cookie）", categories)
	}
	if len(host.seen) != 2 {
		t.Fatalf("请求数 = %d", len(host.seen))
	}
	cookie := host.seen[1].Header["Cookie"]
	if !strings.Contains(cookie, "sid=abc") || !strings.Contains(cookie, "extra=1") {
		t.Fatalf("第二次请求没带 Cookie 罐内容: %q", cookie)
	}
}

// 沙箱没有事件循环，setTimeout 要能立即执行，让 await new Promise(r=>setTimeout(r)) 结算。
func TestModuleTimerSettlesAsync(t *testing.T) {
	code := []byte(`module.exports = { categories: async function () {
  await new Promise(function (resolve) { setTimeout(resolve, 50); });
  return [{ id: '1', name: 'timer-ok' }];
} };`)
	module, err := parseModule([]byte(`{"id":"timertest","name":"t","runtime":"js","api":1,"adult":false,"hosts":[]}`), code)
	if err != nil {
		t.Fatal(err)
	}
	p := module.provider(&moduleTestHost{state: map[string][]byte{}})
	categories, err := p.Categories(context.Background(), false)
	if err != nil || len(categories) != 1 || categories[0].Name != "timer-ok" {
		t.Fatalf("categories = %+v, err=%v", categories, err)
	}
}

// 真正不会结算的 Promise 要给出可读错误，而不是「不能是异步函数」。
func TestModulePendingPromiseError(t *testing.T) {
	code := []byte(`module.exports = { categories: async function () {
  await new Promise(function () {});
  return [];
} };`)
	module, err := parseModule([]byte(`{"id":"pendingtest","name":"t","runtime":"js","api":1,"adult":false,"hosts":[]}`), code)
	if err != nil {
		t.Fatal(err)
	}
	p := module.provider(&moduleTestHost{state: map[string][]byte{}})
	_, err = p.Categories(context.Background(), false)
	if err == nil || !strings.Contains(err.Error(), "无法完成") {
		t.Fatalf("err = %v", err)
	}
}

// 旧版安装包里的桥接要能在加载时自动换成当前版本，否则已装模块拿不到
// play/category 的新映射，用户必须卸载重装。
func TestIDJLegacyBridgeUpgradedOnLoad(t *testing.T) {
	code := []byte(`module.exports = {
  home() { return { categories: [{ id: '1', name: '旧包' }], items: [{ id: 'd1', title: '旧包剧' }] }; },
  category({ id, page }) { return { items: [], page: page, hasMore: false }; }
};
(function () {
  var __idj = module.exports || {};
  module.exports = { categories: function () { return []; } };
})();`)
	module, err := parseModule(idjTestManifest(t, "legacybridge", "旧桥接"), code)
	if err != nil {
		t.Fatal(err)
	}
	p := module.provider(&moduleTestHost{state: map[string][]byte{}})
	categories, err := p.Categories(context.Background(), false)
	if err != nil || len(categories) != 1 || categories[0].Name != "旧包" {
		t.Fatalf("categories = %+v, err=%v（旧桥接没被升级）", categories, err)
	}
	if !strings.Contains(string(code), idjBridgeMarker) {
		return
	}
}
