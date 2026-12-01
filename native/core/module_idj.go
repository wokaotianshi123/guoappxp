package core

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"path"
	"regexp"
	"strings"
)

// iDuanJu（i短剧）订阅兼容。
//
// iDuanJu 的订阅长这样（与本站的 index.json 完全不同）：
//
//	{"name":"多多短剧","plugins":[
//	   {"id":"com.idj.bundled.hongguo","name":"红果短剧","version":"1.1.4",
//	    "manifest":"https://xduo.bbroot.com/idj/hongguo-manifest.json"},
//	   {"id":"com.iduanju.huangguo","name":"黄果短剧","manifest":"huangguo-manifest.json",
//	    "type":"shortdrama","adult":true,"version":"1.1.0"}
//	 ],"cms":[]}
//
// 两个关键差异：
//
//  1. 没有 modules 数组，条目在 plugins 里；
//  2. 没有 repo/tag/sha256，只有一个 manifest 地址（可能是相对订阅地址的路径）。
//
// 本站的 moduleIndexEntry.usable() 要求 repo/tag/sha256 齐全，直接解析会把整批
// 条目过滤光，表现为「仓库里还没有模块」。所以这里把 idj 条目转换成同一种
// moduleIndexEntry，但用 manifest 地址替代 GitHub 的 repo/tag/sha256 下载路径。
//
// 只做格式转换：现有 index.json 仓库照旧走原解析路径，不受影响。

// idjIndexEntry 是 iDuanJu 订阅里单个插件的原始结构。
type idjIndexEntry struct {
	ID          string          `json:"id"`
	Name        string          `json:"name"`
	Version     string          `json:"version"`
	Description string          `json:"description"`
	Manifest    string          `json:"manifest"`
	Type        string          `json:"type"`
	Adult       any             `json:"adult"`
	Entry       string          `json:"entry"`
	Raw         json.RawMessage `json:"-"`
}

// idjSubscription 是 iDuanJu 订阅的顶层结构。
type idjSubscription struct {
	Name    string            `json:"name"`
	Plugins []idjIndexEntry   `json:"plugins"`
	CMS     []json.RawMessage `json:"cms"`
}

// idjIDPattern 放行 iDuanJu 的反向域名标识（com.idj.bundled.hongguo）。
//
// 本站模块标识只允许小写字母数字与 -_，最长 32 字符；idj 的标识带点、且常常
// 超过 32 字符。转换时会归一成合法标识，这里只做基本形态校验。
var idjIDPattern = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$`)

// looksLikeIDJSubscription 判断一份索引是不是 iDuanJu 的订阅格式。
//
// 判据：顶层有 plugins 数组，且没有本站的 modules 数组。两者同时存在时按本站
// 索引处理，避免把混合格式误判。
func looksLikeIDJSubscription(raw []byte) bool {
	var probe struct {
		Modules json.RawMessage `json:"modules"`
		Plugins json.RawMessage `json:"plugins"`
	}
	if err := json.Unmarshal(raw, &probe); err != nil {
		return false
	}
	if len(probe.Modules) > 0 && string(probe.Modules) != "null" {
		return false
	}
	if len(probe.Plugins) == 0 || string(probe.Plugins) == "null" {
		return false
	}
	return true
}

// parseIDJSubscription 把 iDuanJu 订阅转换成 moduleIndexEntry 列表。
//
// baseURL 是订阅本身的地址，用来把相对的 manifest 路径补成绝对地址。
func parseIDJSubscription(raw []byte, baseURL string) ([]moduleIndexEntry, error) {
	var subscription idjSubscription
	if err := json.Unmarshal(raw, &subscription); err != nil {
		return nil, errors.New("iDuanJu 订阅格式无效")
	}
	base, _ := url.Parse(strings.TrimSpace(baseURL))
	entries := make([]moduleIndexEntry, 0, len(subscription.Plugins))
	seen := map[string]bool{}
	for _, plugin := range subscription.Plugins {
		// 订阅里写明 music / comic / live 的直接跳过：本站只有视频类站源，
		// 装进来也只会得到空详情（QQ 音乐那张截图就是这个原因）。
		if idjUnsupportedType(plugin.Type) {
			continue
		}
		entry, ok := idjModuleEntry(plugin, base)
		if !ok || seen[entry.ID] {
			continue
		}
		seen[entry.ID] = true
		entries = append(entries, entry)
	}
	if len(entries) == 0 {
		return nil, errors.New("这份 iDuanJu 订阅里没有可安装的插件")
	}
	return entries, nil
}

// idjModuleEntry 把单个 idj 插件条目转成本站的索引条目。
//
// 转换后的条目里 Repo/Tag/SHA256 留空，改由 ManifestURL 记录真正的清单地址；
// moduleIndexEntry.usable() 对 idj 条目走单独的分支（见 isIDJEntry）。
func idjModuleEntry(plugin idjIndexEntry, base *url.URL) (moduleIndexEntry, bool) {
	id := strings.TrimSpace(plugin.ID)
	name := strings.TrimSpace(plugin.Name)
	if !idjIDPattern.MatchString(id) || name == "" {
		return moduleIndexEntry{}, false
	}
	manifest := resolveIDJManifest(plugin.Manifest, base)
	if manifest == "" {
		return moduleIndexEntry{}, false
	}
	version := strings.TrimSpace(plugin.Version)
	if version == "" {
		version = "0.0.0"
	}
	return moduleIndexEntry{
		ID:          idjModuleID(id),
		Name:        name,
		Version:     version,
		Description: strings.TrimSpace(plugin.Description),
		Adult:       idjAdult(plugin.Adult),
		ManifestURL: manifest,
		IDJType:     strings.TrimSpace(plugin.Type),
	}, true
}

// resolveIDJManifest 把 manifest 字段补成绝对地址；只接受 http(s)。
func resolveIDJManifest(raw string, base *url.URL) string {
	text := strings.TrimSpace(raw)
	if text == "" {
		return ""
	}
	parsed, err := url.Parse(text)
	if err != nil {
		return ""
	}
	if base != nil {
		parsed = base.ResolveReference(parsed)
	}
	if parsed.Scheme != "http" && parsed.Scheme != "https" {
		return ""
	}
	if parsed.Host == "" {
		return ""
	}
	return parsed.String()
}

// idjAdult 兼容 idj 里 adult 写成布尔或字符串的情况。
func idjAdult(value any) bool {
	switch typed := value.(type) {
	case bool:
		return typed
	case string:
		return strings.EqualFold(strings.TrimSpace(typed), "true")
	case float64:
		return typed != 0
	default:
		return false
	}
}

// idjModuleID 把 idj 的反向域名标识归一成本站允许的模块标识：
// 小写、只留 a-z0-9_-、最长 32 字符。com.idj.bundled.hongguo → com-idj-bundled-hongguo
func idjModuleID(raw string) string {
	const maxLength = 32
	lower := strings.ToLower(strings.TrimSpace(raw))
	var builder strings.Builder
	for _, char := range lower {
		switch {
		case char >= 'a' && char <= 'z', char >= '0' && char <= '9', char == '-', char == '_':
			builder.WriteRune(char)
		default:
			builder.WriteByte('-')
		}
	}
	clean := strings.Trim(builder.String(), "-")
	if clean == "" {
		clean = "idj"
	}
	if len(clean) > maxLength {
		clean = strings.Trim(clean[:maxLength], "-")
	}
	if clean == "" {
		clean = "idj"
	}
	return clean
}

// idjEntryKey 判断某个索引条目是不是 iDuanJu 插件（靠 ManifestURL 非空区分）。
func isIDJEntry(entry moduleIndexEntry) bool {
	return strings.TrimSpace(entry.ManifestURL) != ""
}

// idjInstallID 返回安装时使用的模块标识；idj 条目已在解析时归一，直接用 ID。
func idjInstallID(entry moduleIndexEntry) string {
	return strings.TrimSpace(entry.ID)
}

// idjManifestURLOf 返回条目对应的清单地址。
func idjManifestURLOf(entry moduleIndexEntry) string {
	return strings.TrimSpace(entry.ManifestURL)
}

// idjManifestBase 返回清单地址同目录的基址，用于解析 entry 脚本的相对路径。
func idjManifestBase(manifestURL string) string {
	parsed, err := url.Parse(manifestURL)
	if err != nil {
		return ""
	}
	dir := path.Dir(parsed.Path)
	if dir == "/" || dir == "." {
		dir = "/"
	} else {
		dir += "/"
	}
	parsed.Path = dir
	parsed.RawQuery = ""
	parsed.Fragment = ""
	return parsed.String()
}

// idjEntryScript 从 idj 清单里取入口脚本路径，缺省 main.js。
//
// 允许子目录（如 js/main.js），但不接受绝对路径、查询串与 `..` 越界写法。
func idjEntryScript(manifest map[string]any) string {
	entry, _ := manifest["entry"].(string)
	entry = strings.TrimSpace(entry)
	if entry == "" {
		return "main.js"
	}
	if strings.ContainsAny(entry, `\?#`) || strings.HasPrefix(entry, "/") {
		return "main.js"
	}
	for _, segment := range strings.Split(entry, "/") {
		if segment == "" || segment == "." || segment == ".." {
			return "main.js"
		}
	}
	return entry
}

// idjManifestField 安全读取清单里的字符串字段。
func idjManifestField(manifest map[string]any, key string) string {
	value, _ := manifest[key].(string)
	return strings.TrimSpace(value)
}

// idjModuleManifest 把 idj 清单翻译成本站 ModuleManifest 的 JSON。
//
// 关键映射：
//   - type: video/shortdrama/comic/live → category（决定站源类目分段）
//   - permissions.http + permissions.media → hosts（本站按域名白名单放行）
//   - adult 原样保留
//
// runtime/api 固定成本站的值，让 parseModule 能正常接受。
func idjModuleManifest(idj map[string]any, moduleID string) ([]byte, error) {
	name := idjManifestField(idj, "name")
	if name == "" {
		return nil, errors.New("插件清单缺少名称")
	}
	version := idjManifestField(idj, "version")
	if version == "" {
		version = "0.0.0"
	}
	hosts := idjHosts(idj)
	manifest := map[string]any{
		"id":          moduleID,
		"name":        name,
		"version":     version,
		"description": idjModuleDescription(idj, idjManifestField(idj, "description")),
		"runtime":     moduleRuntimeJS,
		"api":         moduleAPIVersion,
		"adult":       idjManifestAdult(idj),
		"hosts":       hosts,
		"category":    idjCategory(idjManifestField(idj, "type")),
		// idjType 标出来源，便于诊断与后续按类型做特殊处理。
		"idjType": idjManifestField(idj, "type"),
	}
	// 账号能力：iDuanJu 插件把扫码登录、资料、退出都做成插件导出的函数，
	// 本站需要在界面展示登录入口并在服务端调用它们，所以把这些清单字段
	// 原样留下来（不进入本站的 capabilities 校验）。
	if permissions, ok := idj["permissions"].(map[string]any); ok {
		if permissions["login"] == true {
			manifest["idjLogin"] = true
		}
		if rules := idjCookieShareRules(permissions["cookieShare"]); len(rules) > 0 {
			manifest["idjCookieShare"] = rules
		}
	}
	if loginURL := idjManifestField(idj, "loginUrl"); loginURL != "" {
		manifest["idjLoginUrl"] = loginURL
	}
	if capabilities := idjStringList(idj["capabilities"]); len(capabilities) > 0 {
		manifest["idjCapabilities"] = capabilities
	}
	// 入口名沿用 idj 的 entry，仅用于界面展示；实际入口脚本固定写 main.js。
	if entry := idjManifestField(idj, "entry"); entry != "" {
		manifest["entryName"] = entry
	}
	return json.Marshal(manifest)
}

// idjManifestAdult 读清单里的 adult 布尔值。
func idjManifestAdult(idj map[string]any) bool {
	return idjAdult(idj["adult"])
}

// idjHosts 汇总 permissions.http 与 permissions.media 里的域名。
//
// 本站的域名白名单用 hosts 表达，支持 *.example.com 通配；idj 的写法一致，
// 直接并集即可。media 里的 CDN 域名同样要放行，否则取流会被拦。
func idjHosts(idj map[string]any) []string {
	permissions, _ := idj["permissions"].(map[string]any)
	if permissions == nil {
		return []string{}
	}
	seen := map[string]bool{}
	hosts := make([]string, 0, 8)
	appendHosts := func(key string) {
		list, _ := permissions[key].([]any)
		for _, item := range list {
			host, _ := item.(string)
			host = strings.ToLower(strings.TrimSpace(host))
			if host == "" || seen[host] {
				continue
			}
			seen[host] = true
			hosts = append(hosts, host)
		}
	}
	appendHosts("http")
	appendHosts("media")
	return hosts
}

// idjStringList 把清单里的字符串数组转成 trim 过的列表。
func idjStringList(value any) []string {
	list, _ := value.([]any)
	out := make([]string, 0, len(list))
	for _, item := range list {
		text, _ := item.(string)
		if text = strings.TrimSpace(text); text != "" {
			out = append(out, text)
		}
	}
	return out
}

// idjCookieShareRules 解析 permissions.cookieShare；格式不完整的规则直接丢弃，
// 避免把空域名交给后续的 Cookie 共享逻辑。
func idjCookieShareRules(value any) []IDJCookieShare {
	list, _ := value.([]any)
	rules := make([]IDJCookieShare, 0, len(list))
	for _, item := range list {
		entry, _ := item.(map[string]any)
		from, _ := entry["from"].(string)
		from = strings.ToLower(strings.TrimSpace(from))
		to := idjStringList(entry["to"])
		names := idjStringList(entry["names"])
		if from == "" || len(to) == 0 || len(names) == 0 {
			continue
		}
		rules = append(rules, IDJCookieShare{From: from, To: to, Names: names})
	}
	return rules
}

// idjCategory 把 idj 的 type 映射成本站的站源类目。
func idjCategory(idjType string) string {
	switch strings.ToLower(strings.TrimSpace(idjType)) {
	case "shortdrama":
		return "shortDrama"
	case "video":
		return "video"
	case "comic", "live":
		// 本站没有漫画 / 直播类目，归到视频类，至少能在菜单里找到。
		return "video"
	default:
		return ""
	}
}

// idjModuleIndexEntries 是「索引是 idj 订阅」时的统一入口：解析并返回条目。
// 供 parseModuleIndex 在识别到 idj 格式时调用。
func idjModuleIndexEntries(raw []byte, baseURL string) ([]moduleIndexEntry, error) {
	return parseIDJSubscription(raw, baseURL)
}

// idjSubscriptionName 读订阅显示名，作为仓库名的兜底提示。
func idjSubscriptionName(raw []byte) string {
	var subscription idjSubscription
	if err := json.Unmarshal(raw, &subscription); err != nil {
		return ""
	}
	return strings.TrimSpace(subscription.Name)
}

// idjCmsEntries 返回订阅里的 cms 数组（苹果 CMS 采集站）。
//
// 本站已有 provider_custom_maccms 处理自定义 MacCMS 源，这里只把 idj 订阅里
// 的 cms 项整理成「名称 + 接口地址」，供前端一键加入自定义源；没有则不返回。
func idjCmsEntries(raw []byte) []map[string]string {
	var subscription idjSubscription
	if err := json.Unmarshal(raw, &subscription); err != nil {
		return nil
	}
	entries := make([]map[string]string, 0, len(subscription.CMS))
	for _, item := range subscription.CMS {
		var cms struct {
			Name string `json:"name"`
			API  string `json:"api"`
		}
		if json.Unmarshal(item, &cms) != nil {
			continue
		}
		name := strings.TrimSpace(cms.Name)
		api := strings.TrimSpace(cms.API)
		if name == "" || api == "" {
			continue
		}
		entries = append(entries, map[string]string{"name": name, "api": api})
	}
	return entries
}

// idjTypeLabel 给界面展示用的类型说明。
func idjTypeLabel(idjType string) string {
	switch strings.ToLower(strings.TrimSpace(idjType)) {
	case "shortdrama":
		return "短剧"
	case "video":
		return "视频"
	case "comic":
		return "漫画"
	case "music":
		return "音乐"
	case "live":
		return "直播"
	default:
		return ""
	}
}

// idjUnsupportedReason 返回本站无法承载的插件类型说明；支持的类型返回空。
func idjUnsupportedReason(idjType string) string {
	switch strings.ToLower(strings.TrimSpace(idjType)) {
	case "comic":
		return "漫画插件暂不支持"
	case "music":
		return "音乐插件暂不支持"
	case "live":
		return "直播插件暂不支持"
	}
	return ""
}

// idjUnsupportedType 供订阅解析阶段过滤：订阅里就写明了不支持的类型，
// 不必等安装时才报错。类型为空要放行：有些条目把 type 写在清单里。
func idjUnsupportedType(idjType string) bool {
	return idjUnsupportedReason(idjType) != ""
}

func idjDescribe(entry moduleIndexEntry) string {
	label := idjTypeLabel(entry.IDJType)
	desc := strings.TrimSpace(entry.Description)
	switch {
	case label == "":
		return desc
	case desc == "":
		return "iDuanJu 插件（" + label + "）"
	default:
		return desc + "（" + label + "）"
	}
}

func idjErrorText(raw string) string {
	if strings.TrimSpace(raw) == "" {
		return "iDuanJu 订阅解析失败"
	}
	return raw
}

func idjWrap(op string, err error) error {
	if err == nil {
		return nil
	}
	return fmt.Errorf("%s：%w", op, err)
}
