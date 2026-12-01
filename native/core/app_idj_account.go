package core

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/url"
	"path/filepath"
	"strings"
)

// iDuanJu 插件的账号能力（登录 / 扫码 / 资料 / 退出）。
//
// 插件把账号能力做成导出函数：authQrStart / authQrPoll / accountProfile /
// accountLogout。iDuanJu 客户端由宿主直接调用它们并把结果渲染成登录页；
// 本站通过模块桥接的 `account` 分发函数调用同一批导出函数。
//
// 登录态本身用模块 Cookie 罐保存（见 module_cookies.go），资料只作展示缓存。

type idjStoredProfile struct {
	ID       string `json:"id,omitempty"`
	Nickname string `json:"nickname,omitempty"`
	Avatar   string `json:"avatar,omitempty"`
	Subtitle string `json:"subtitle,omitempty"`
}

func (engine *nativeEngine) idjModule(source string) (*jsModule, error) {
	source = canonicalProviderSource(source)
	if strings.TrimSpace(source) == "" {
		return nil, errors.New("站源标识无效")
	}
	module, err := readModule(filepath.Join(engine.downloader.moduleRoot(), source))
	if err != nil {
		return nil, errors.New("找不到这个插件")
	}
	if !idjIsProvider(module.manifest) {
		return nil, errors.New("这个模块不支持账号登录")
	}
	return module, nil
}

func (engine *nativeEngine) idjProvider(source string) (*jsProvider, *jsModule, error) {
	module, err := engine.idjModule(source)
	if err != nil {
		return nil, nil, err
	}
	p, ok := engine.downloader.provider(module.manifest.ID)
	if !ok {
		return nil, nil, errors.New("插件未加载，请重新启用后再试")
	}
	provider, ok := p.(*jsProvider)
	if !ok {
		return nil, nil, errors.New("插件运行时不可用")
	}
	return provider, module, nil
}

func (engine *nativeEngine) idjProfile(source string) idjStoredProfile {
	raw, err := engine.downloader.LoadState(moduleStatePrefix + source + "-account")
	if err != nil || len(raw) == 0 {
		return idjStoredProfile{}
	}
	var profile idjStoredProfile
	if json.Unmarshal(raw, &profile) != nil {
		return idjStoredProfile{}
	}
	return profile
}

func (engine *nativeEngine) saveIDJProfile(source string, profile *idjStoredProfile) {
	var raw []byte
	if profile != nil && strings.TrimSpace(profile.Nickname) != "" {
		raw, _ = json.Marshal(profile)
	}
	_ = engine.downloader.SaveState(moduleStatePrefix+source+"-account", raw)
}

func idjProfileMap(profile idjStoredProfile) map[string]any {
	return map[string]any{
		"loggedIn": strings.TrimSpace(profile.Nickname) != "",
		"id":       profile.ID,
		"nickname": profile.Nickname,
		"avatar":   profile.Avatar,
		"subtitle": profile.Subtitle,
	}
}

// idjCapability 判断插件是否声明/实现了某个账号函数。
func idjCapability(manifest ModuleManifest, name string) bool {
	for _, capability := range manifest.IDJCapabilities {
		if strings.EqualFold(strings.TrimSpace(capability), name) {
			return true
		}
	}
	return false
}

// nativeIDJAccountInfo 返回登录入口需要的静态信息与已保存的资料。
//
// 不调用插件：模块列表与卡片每次刷新都会问一次，调用插件会把列表拖慢。
func (engine *nativeEngine) nativeIDJAccountInfo(source string) (map[string]any, error) {
	module, err := engine.idjModule(source)
	if err != nil {
		return nil, err
	}
	manifest := module.manifest
	profile := engine.idjProfile(manifest.ID)
	qr := idjCapability(manifest, "authQrStart") && idjCapability(manifest, "authQrPoll")
	return map[string]any{
		"source":       manifest.ID,
		"name":         manifest.Name,
		"login":        manifest.IDJLogin,
		"loginUrl":     manifest.IDJLoginURL,
		"capabilities": manifest.IDJCapabilities,
		"qr":           qr,
		"web":          manifest.IDJLoginURL != "",
		"profile":      idjProfileMap(profile),
	}, nil
}

// nativeIDJAccountAction 执行一个账号命令并返回插件结果。
//
// 命令：profile / qrStart / qrPoll / logout；
// history / favorites 等云端能力按原样透传，供后续使用。
func (engine *nativeEngine) nativeIDJAccountAction(ctx context.Context, source, command string, payload json.RawMessage) (any, error) {
	provider, module, err := engine.idjProvider(source)
	if err != nil {
		return nil, err
	}
	manifest := module.manifest
	command = strings.TrimSpace(command)
	switch command {
	case "profile", "refresh":
		return engine.idjRefreshProfile(ctx, provider, manifest)
	case "logout":
		return engine.idjLogout(ctx, provider, manifest)
	case "qrStart":
		if !idjCapability(manifest, "authQrStart") {
			return nil, errors.New("这个插件不支持扫码登录")
		}
	case "qrPoll":
		if !idjCapability(manifest, "authQrPoll") {
			return nil, errors.New("这个插件不支持扫码登录")
		}
	}

	var payloadArg any
	if command == "qrPoll" {
		var poll map[string]any
		if len(payload) > 0 {
			_ = json.Unmarshal(payload, &poll)
		}
		payloadArg = map[string]any{"token": stringValue(poll, "token"), "extra": poll["extra"]}
	} else if len(payload) > 0 && string(payload) != "null" {
		payloadArg = payload
	}

	var result any
	var callErr error
	if payloadArg == nil {
		callErr = provider.call(ctx, "account", &result, command, nil)
	} else {
		callErr = provider.call(ctx, "account", &result, command, payloadArg)
	}
	if callErr != nil {
		return nil, callErr
	}
	if command == "qrPoll" {
		// 扫码确认后插件才开始往 Cookie 罐里写登录态：先刷新资料，
		// 让界面能直接显示昵称；失败时把轮询结果原样返回。
		if polled, ok := result.(map[string]any); ok && strings.EqualFold(stringValue(polled, "status"), "confirmed") {
			if profile, err := engine.idjRefreshProfile(ctx, provider, manifest); err == nil {
				polled["profile"] = profile
				return polled, nil
			}
		}
	}
	return result, nil
}

func stringValue(values map[string]any, key string) string {
	if values == nil {
		return ""
	}
	switch value := values[key].(type) {
	case string:
		return value
	case nil:
		return ""
	default:
		return ""
	}
}

func (engine *nativeEngine) idjRefreshProfile(ctx context.Context, provider *jsProvider, manifest ModuleManifest) (map[string]any, error) {
	if !idjCapability(manifest, "accountProfile") {
		// 有的插件把资料一起塞在 home() 或 login 流程里；没有声明就只回缓存。
		return idjProfileMap(engine.idjProfile(manifest.ID)), nil
	}
	var raw map[string]any
	if err := provider.call(ctx, "account", &raw, "profile", nil); err != nil {
		return idjProfileMap(engine.idjProfile(manifest.ID)), err
	}
	loggedIn := raw["loggedIn"] == true
	nickname := firstText(raw["nickname"], raw["name"])
	profile := idjStoredProfile{
		ID:       firstText(raw["id"]),
		Nickname: nickname,
		Avatar:   firstText(raw["avatar"], raw["avatarUrl"]),
		Subtitle: firstText(raw["subtitle"]),
	}
	if !loggedIn || nickname == "" {
		engine.saveIDJProfile(manifest.ID, nil)
		return idjProfileMap(idjStoredProfile{}), nil
	}
	engine.saveIDJProfile(manifest.ID, &profile)
	moduleCookies(manifest.ID, engine.downloader).Flush()
	return idjProfileMap(profile), nil
}

func (engine *nativeEngine) idjLogout(ctx context.Context, provider *jsProvider, manifest ModuleManifest) (map[string]any, error) {
	if idjCapability(manifest, "accountLogout") {
		var ignored any
		_ = provider.call(ctx, "account", &ignored, "logout", nil)
	}
	moduleCookies(manifest.ID, engine.downloader).Clear()
	engine.saveIDJProfile(manifest.ID, nil)
	return idjProfileMap(idjStoredProfile{}), nil
}

// nativeIDJImportCookies 把内嵌浏览器登录后的 Cookie 写进插件罐。
//
// cookies 是 WebView CookieManager 给出的 `a=b; c=d` 形式；域名取登录页
// 地址，路径固定为 /。写入后立刻尝试读一次账号资料。
func (engine *nativeEngine) nativeIDJImportCookies(ctx context.Context, source, address, rawCookies string) (map[string]any, error) {
	provider, module, err := engine.idjProvider(source)
	if err != nil {
		return nil, err
	}
	parsed, err := url.Parse(strings.TrimSpace(address))
	if err != nil || parsed.Hostname() == "" {
		return nil, errors.New("登录页地址无效")
	}
	store := moduleCookies(module.manifest.ID, engine.downloader)
	cookies := parseWebViewCookies(rawCookies, parsed)
	if len(cookies) == 0 {
		return nil, errors.New("没有读到登录 Cookie，请确认网页里已登录")
	}
	store.SetCookies(parsed, cookies)
	store.Flush()
	profile, err := engine.idjRefreshProfile(ctx, provider, module.manifest)
	if err != nil {
		// Cookie 已经写进去了，插件只是暂时没读出来（例如还要等一下它的登录会话接口）。
		// 别把导入当成失败，界面会提示「没读到登录态」并允许再试。
		return idjProfileMap(engine.idjProfile(module.manifest.ID)), nil
	}
	return profile, nil
}

func parseWebViewCookies(raw string, address *url.URL) []*http.Cookie {
	parts := strings.Split(raw, ";")
	cookies := make([]*http.Cookie, 0, len(parts))
	for _, part := range parts {
		part = strings.TrimSpace(part)
		if part == "" {
			continue
		}
		if index := strings.Index(part, "="); index > 0 {
			name := strings.TrimSpace(part[:index])
			value := strings.TrimSpace(part[index+1:])
			if name != "" {
				cookies = append(cookies, &http.Cookie{Name: name, Value: value, Path: "/", Domain: address.Hostname()})
			}
		}
	}
	return cookies
}

func firstText(values ...any) string {
	for _, value := range values {
		if text, ok := value.(string); ok {
			if text = strings.TrimSpace(text); text != "" {
				return text
			}
		}
	}
	return ""
}
