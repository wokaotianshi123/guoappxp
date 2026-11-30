package core

import (
	"encoding/json"
	"strings"
	"testing"
)

// 真实的 iDuanJu 订阅样本（截取自 https://xduo.bbroot.com/idj/duanju.json）。
// 关键特征：顶层是 plugins 而不是 modules；条目只有 manifest 地址，没有
// repo/tag/sha256；manifest 可以是相对订阅地址的路径。
const idjSampleSubscription = `{
 "name": "多多短剧 @yydsys",
 "plugins": [
  {
   "id": "com.idj.bundled.hongguo",
   "manifest": "https://xduo.bbroot.com/idj/hongguo-manifest.json",
   "name": "红果短剧",
   "version": "1.1.4"
  },
  {
   "id": "com.iduanju.huangguo",
   "name": "黄果短剧",
   "manifest": "huangguo-manifest.json",
   "type": "shortdrama",
   "adult": true,
   "version": "1.1.0",
   "description": "黄果 AI 短剧"
  },
  {
   "id": "com.idj.ext.duanjuhe",
   "name": "短剧合集",
   "manifest": "duanjuhe-manifest.json",
   "type": "video",
   "adult": false,
   "version": "1.0.3"
  }
 ],
 "cms": []
}`

// 本站原有 index.json 不能被误判成 idj 订阅。
func TestParseModuleIndexKeepsOriginalFormat(t *testing.T) {
	raw := []byte(`{
		"format": 1,
		"modules": [
			{"id":"demo","name":"示例","version":"1.0.0","api":1,"adult":false,
			 "repo":"owner/repo","tag":"v1.0.0",
			 "sha256":{"manifest.json":"` + strings.Repeat("a", 64) + `","main.js":"` + strings.Repeat("b", 64) + `"}}
		]
	}`)
	if looksLikeIDJSubscription(raw) {
		t.Fatal("本站 index.json 不应被识别为 idj 订阅")
	}
	entries, err := parseModuleIndexWithBase(raw, "https://example.com/index.json")
	if err != nil {
		t.Fatalf("解析失败: %v", err)
	}
	if len(entries) != 1 || entries[0].ID != "demo" {
		t.Fatalf("原有索引解析结果不对: %+v", entries)
	}
	if entries[0].ManifestURL != "" {
		t.Error("原有索引条目不应带 ManifestURL")
	}
}

// idj 订阅要能识别并转成索引条目，相对 manifest 要补成绝对地址。
func TestParseModuleIndexAcceptsIDJSubscription(t *testing.T) {
	if !looksLikeIDJSubscription([]byte(idjSampleSubscription)) {
		t.Fatal("应识别为 idj 订阅")
	}
	entries, err := parseModuleIndexWithBase(
		[]byte(idjSampleSubscription),
		"https://xduo.bbroot.com/idj/duanju.json",
	)
	if err != nil {
		t.Fatalf("解析失败: %v", err)
	}
	if len(entries) != 3 {
		t.Fatalf("应解析出 3 个插件，实际 %d: %+v", len(entries), entries)
	}
	byName := map[string]moduleIndexEntry{}
	for _, entry := range entries {
		byName[entry.Name] = entry
	}
	// 绝对地址原样保留。
	hongguo, ok := byName["红果短剧"]
	if !ok {
		t.Fatal("缺少红果短剧")
	}
	if hongguo.ManifestURL != "https://xduo.bbroot.com/idj/hongguo-manifest.json" {
		t.Errorf("绝对 manifest 被改动: %q", hongguo.ManifestURL)
	}
	// 相对路径要补成绝对地址。
	huangguo := byName["黄果短剧"]
	if huangguo.ManifestURL != "https://xduo.bbroot.com/idj/huangguo-manifest.json" {
		t.Errorf("相对 manifest 未补全: %q", huangguo.ManifestURL)
	}
	if !huangguo.Adult {
		t.Error("adult 丢失")
	}
	if huangguo.IDJType != "shortdrama" {
		t.Errorf("idjType = %q", huangguo.IDJType)
	}
	// idj 标识要归一成本站允许的形态。
	if !moduleIDPattern.MatchString(huangguo.ID) {
		t.Errorf("归一后的标识不合法: %q", huangguo.ID)
	}
	if huangguo.ID != "com-iduanju-huangguo" {
		t.Errorf("标识归一结果 = %q，期望 com-iduanju-huangguo", huangguo.ID)
	}
}

// 每个 idj 条目都要通过 usable()，否则会在 moduleStore 里被过滤掉。
func TestIDJEntriesAreUsable(t *testing.T) {
	entries, err := parseModuleIndexWithBase(
		[]byte(idjSampleSubscription),
		"https://xduo.bbroot.com/idj/duanju.json",
	)
	if err != nil {
		t.Fatalf("解析失败: %v", err)
	}
	for _, entry := range entries {
		if !entry.usable() {
			t.Errorf("%s 未通过 usable()，会被商店过滤掉", entry.Name)
		}
	}
}

// idj 清单要翻译成本站能接受的 ModuleManifest。
func TestIDJManifestTranslation(t *testing.T) {
	idj := map[string]any{
		"schema":  float64(1),
		"id":      "com.iduanju.huangguo",
		"name":    "黄果短剧",
		"version": "1.1.0",
		"type":    "shortdrama",
		"adult":   true,
		"entry":   "huangguo.js",
		"permissions": map[string]any{
			"http":  []any{"huangguoai.com", "*.adihsppe.cc"},
			"media": []any{"*.tjyyjk.cn", "huangguoai.com"},
		},
	}
	raw, err := idjModuleManifest(idj, "com-iduanju-huangguo")
	if err != nil {
		t.Fatalf("转换失败: %v", err)
	}
	module, err := parseModule(raw, []byte("module.exports = {};"))
	if err != nil {
		t.Fatalf("转换出的清单无法被 parseModule 接受: %v", err)
	}
	descriptor := module.descriptor()
	if descriptor.Name != "黄果短剧" {
		t.Errorf("name = %q", descriptor.Name)
	}
	if !descriptor.Adult {
		t.Error("adult 丢失")
	}
	if descriptor.Category != "shortDrama" {
		t.Errorf("category = %q，期望 shortDrama", descriptor.Category)
	}
	// http 与 media 的域名都要进 hosts，否则取流会被白名单拦住。
	hosts := map[string]bool{}
	for _, host := range descriptor.Hosts {
		hosts[host] = true
	}
	for _, want := range []string{"huangguoai.com", "*.adihsppe.cc", "*.tjyyjk.cn"} {
		if !hosts[want] {
			t.Errorf("hosts 缺少 %q，实际 %v", want, descriptor.Hosts)
		}
	}
	if module.manifest.IDJType != "shortdrama" {
		t.Errorf("idjType = %q", module.manifest.IDJType)
	}
}

// export default 要能被改写成 module.exports。
func TestIDJAdaptedSourceRewritesExport(t *testing.T) {
	code := []byte(`const x = 1;
export default {
  home() { return { categories: [{ id: "1", name: "全部" }] }; }
};`)
	adapted, err := idjAdaptedSource(code)
	if err != nil {
		t.Fatalf("转换失败: %v", err)
	}
	text := string(adapted)
	if strings.Contains(text, "export default") {
		t.Error("export default 未被改写")
	}
	if !strings.Contains(text, "module.exports = ") {
		t.Error("缺少 module.exports")
	}
}

// 已经是 module.exports 写法的脚本：语法不改正，但仍要带上兼容垫片。
func TestIDJAdaptedSourceKeepsModuleExports(t *testing.T) {
	code := []byte(`module.exports = { categories() { return []; } };`)
	adapted, err := idjAdaptedSource(code)
	if err != nil {
		t.Fatalf("转换失败: %v", err)
	}
	text := string(adapted)
	if !strings.HasSuffix(text, string(code)) {
		t.Error("已是 module.exports 的脚本正文不应被改动")
	}
	if !strings.Contains(text, "H.html") {
		t.Error("CommonJS 插件也必须注入兼容垫片")
	}
}

// 缺 export default 又不是 module.exports 的脚本要明确报错。
func TestIDJAdaptedSourceRejectsUnknown(t *testing.T) {
	if _, err := idjAdaptedSource([]byte(`var x = 1;`)); err == nil {
		t.Fatal("无法识别的脚本应报错")
	}
}

// idj 标识归一要合法、限长、去非法字符。
func TestIDJModuleID(t *testing.T) {
	cases := map[string]string{
		"com.idj.bundled.hongguo": "com-idj-bundled-hongguo",
		"com.iduanju.huangguo":    "com-iduanju-huangguo",
		"UPPER.Case":              "upper-case",
		"":                        "idj",
		"....":                    "idj",
	}
	for input, want := range cases {
		if got := idjModuleID(input); got != want {
			t.Errorf("idjModuleID(%q) = %q，期望 %q", input, got, want)
		}
	}
	// 超长标识要被截断且仍合法。
	long := idjModuleID(strings.Repeat("a", 100))
	if len(long) > 32 || !moduleIDPattern.MatchString(long) {
		t.Errorf("超长标识未正确截断: %q (len=%d)", long, len(long))
	}
}

// idj 的 cms 数组要能被读出来，供前端加入自定义源。
func TestIDJCmsEntries(t *testing.T) {
	raw := []byte(`{"name":"x","plugins":[],"cms":[
		{"name":"采集站","api":"https://api.example.com/api.php/provide/vod/","adult":false},
		{"name":"","api":"https://bad.example.com"}
	]}`)
	entries := idjCmsEntries(raw)
	if len(entries) != 1 {
		t.Fatalf("应只保留完整的一条，实际 %+v", entries)
	}
	if entries[0]["name"] != "采集站" {
		t.Errorf("name = %q", entries[0]["name"])
	}
}

// 漫画插件暂不支持，要明确拒绝而不是装一个跑不起来的模块。
func TestIDJUnsupportedComic(t *testing.T) {
	if err := idjUnsupported("comic"); err == nil {
		t.Fatal("漫画插件应被拒绝")
	}
	if err := idjUnsupported("video"); err != nil {
		t.Fatalf("视频插件不应被拒绝: %v", err)
	}
}

// 空 plugins 要给出明确提示，而不是静默返回空列表。
func TestIDJEmptySubscription(t *testing.T) {
	raw := []byte(`{"name":"空订阅","plugins":[],"cms":[]}`)
	_, err := parseIDJSubscription(raw, "https://example.com/sub.json")
	if err == nil || !strings.Contains(err.Error(), "没有可安装的插件") {
		t.Fatalf("空订阅错误提示不对: %v", err)
	}
}

// 混合格式（同时有 modules 与 plugins）按本站索引处理，不误判。
func TestLooksLikeIDJPrefersModules(t *testing.T) {
	raw := []byte(`{"format":1,"modules":[],"plugins":[{"id":"x","name":"x"}]}`)
	if looksLikeIDJSubscription(raw) {
		t.Fatal("同时有 modules 时不应判为 idj 订阅")
	}
}

// idjModuleManifest 生成的 JSON 要能被 json 正常解析（不能有裸的 any 值）。
func TestIDJManifestIsValidJSON(t *testing.T) {
	idj := map[string]any{"name": "测试", "type": "video", "adult": false}
	raw, err := idjModuleManifest(idj, "test-id")
	if err != nil {
		t.Fatalf("转换失败: %v", err)
	}
	var decoded map[string]any
	if err := json.Unmarshal(raw, &decoded); err != nil {
		t.Fatalf("生成的清单不是有效 JSON: %v", err)
	}
	if decoded["id"] != "test-id" {
		t.Errorf("id = %v", decoded["id"])
	}
}

// 音乐/漫画/直播插件都不支持；订阅里写明了类型的应该在解析阶段就过滤掉。
func TestIDJUnsupportedTypesAndFilter(t *testing.T) {
	for _, kind := range []string{"music", "comic", "live"} {
		if err := idjUnsupported(kind); err == nil {
			t.Errorf("%s 插件应被拒绝", kind)
		}
	}
	if err := idjUnsupported("video"); err != nil {
		t.Errorf("视频插件不应被拒绝: %v", err)
	}
	if err := idjUnsupported("shortdrama"); err != nil {
		t.Errorf("短剧插件不应被拒绝: %v", err)
	}

	raw := []byte(`{"name":"混合订阅","plugins":[
		{"id":"com.idj.bundled.nuomi","name":"糯米短剧","manifest":"nuomi-manifest.json","type":"video","version":"1.0.1"},
		{"id":"com.iduanju.music.qq","name":"QQ 音乐","manifest":"music-qq-manifest.json","type":"music","version":"1.0.0"},
		{"id":"com.idj.bundled.57duanju","name":"57短剧","manifest":"57duanju-manifest.json","type":"video","version":"1.0.11"}
	],"cms":[]}`)
	entries, err := parseIDJSubscription(raw, "https://example.com/sub.json")
	if err != nil {
		t.Fatalf("解析失败: %v", err)
	}
	if len(entries) != 2 {
		t.Fatalf("音乐插件应被过滤，实际 %d 条: %+v", len(entries), entries)
	}
	for _, entry := range entries {
		if entry.Name == "QQ 音乐" {
			t.Fatalf("音乐插件不应出现在索引里: %+v", entry)
		}
	}
}

// 兼容垫片必须提供 idj1 的宿主能力，否则插件加载即报 `xxx of undefined`。
func TestIDJShimHostCapabilities(t *testing.T) {
	for _, needle := range []string{
		"H.html", "H.crypto", "H.codec", "H.m3u8", "H.http", "aesRun", "md5Bytes", "console",
	} {
		if !strings.Contains(idjShimSource, needle) {
			t.Errorf("兼容垫片缺少 %q", needle)
		}
	}
}
