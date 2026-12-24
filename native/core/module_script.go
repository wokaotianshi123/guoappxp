package core

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"net/http"
	"net/url"
	"reflect"
	"strings"
	"sync"
	"time"

	"github.com/dop251/goja"
)

const (
	moduleInstanceLimit = 4
	moduleCallTimeout   = 60 * time.Second
	moduleQuickTimeout  = 5 * time.Second
	// moduleRedirectLimit 是一次 host.resolveRedirects 能带的地址数量上限。
	moduleRedirectLimit = 512
)

var moduleInvoker = goja.MustCompile("module-invoker", `(function(exports) {
	return function(name, encoded) {
		var target = exports[name];
		if (typeof target !== "function") throw new Error("模块未导出函数 " + name);
		var result = target.apply(exports, JSON.parse(encoded));
		// Promise 由 Go 侧解析（见 jsProvider.invokeModule），这里原样返回。
		if (result instanceof Promise) return result;
		return JSON.stringify(result === undefined ? null : result);
	};
})`, true)

// moduleByteHelpers 给 goja 的 Uint8Array 补上标准库有、goja 没实现的方法。
//
// goja 目前没有 Uint8Array.prototype.concat，而商店里的模块（如 cloudfront）
// 会把多段字节拼起来当 AES 密钥/向量用，缺了它会报
// "Object has no member 'concat'"。这里按规范补一个，返回新的 Uint8Array。
var moduleByteHelpers = goja.MustCompile("module-byte-helpers", `(function() {
	if (typeof Uint8Array.prototype.concat === "function") return;
	Object.defineProperty(Uint8Array.prototype, "concat", {
		value: function() {
			var total = this.length;
			var parts = [];
			for (var i = 0; i < arguments.length; i++) {
				var item = arguments[i];
				parts.push(item);
				total += item && typeof item.length === "number" ? item.length : 0;
			}
			var out = new Uint8Array(total);
			out.set(this, 0);
			var offset = this.length;
			for (var j = 0; j < parts.length; j++) {
				var part = parts[j];
				if (part && typeof part.length === "number") {
					out.set(part, offset);
					offset += part.length;
				}
			}
			return out;
		},
		writable: true,
		configurable: true
	});
})();`, true)

// moduleRuntimeGlobals 给每个模块 VM 装上最小的定时器实现。
//
// goja 没有事件循环，插件里的 `await new Promise(r => setTimeout(r, ms))`
// 会一直挂着，外层只能看到「Promise 未完成」。这里把定时器做成同步执行：
// 延迟被忽略，但回调会在本次调用内跑完，Promise 能正常结算。
var moduleRuntimeGlobals = goja.MustCompile("module-runtime-globals", `(function () {
	var G = (typeof globalThis !== "undefined") ? globalThis : this;
	if (!G || typeof G.setTimeout === "function") return;
	var seq = 0;
	G.setTimeout = function (fn) {
		var args = [];
		for (var i = 2; i < arguments.length; i++) args.push(arguments[i]);
		if (typeof fn === "function") {
			try { fn.apply(null, args); } catch (e) {}
		}
		return ++seq;
	};
	G.setInterval = function (fn) {
		try { if (typeof fn === "function") fn(); } catch (e) {}
		return ++seq;
	};
	G.clearTimeout = function () {};
	G.clearInterval = function () {};
	G.queueMicrotask = function (fn) {
		try { if (typeof fn === "function") fn(); } catch (e) {}
	};
})();`, true)

func installRuntimeGlobals(vm *goja.Runtime) error {
	_, err := vm.RunProgram(moduleRuntimeGlobals)
	return err
}

// installByteArrayHelpers 在每个新实例里装上字节数组补丁。
func installByteArrayHelpers(vm *goja.Runtime) error {
	_, err := vm.RunProgram(moduleByteHelpers)
	return err
}

// moduleCookieJars 已经改成 module_cookies.go 的持久化存储：
// iDuanJu 的 host.http 会自动带上本插件收到的 cookie（站点会话、游客 token
// 都靠它），登录态还需要跨进程保留。

func (p *jsProvider) cookieStore() *moduleCookieStore {
	return moduleCookies(p.module.manifest.ID, p.host)
}

type jsProvider struct {
	module    *jsModule
	host      Host
	exclusive chan struct{}
	slots     chan struct{}
	idle      chan *jsInstance
	cacheMu   sync.Mutex
	cache     map[string]moduleCacheEntry
}

type jsInstance struct {
	vm        *goja.Runtime
	invoke    goja.Callable
	exports   *goja.Object
	ctx       context.Context
	exclusive bool
}

type jsFetchRequest struct {
	Method  string            `json:"method"`
	URL     string            `json:"url"`
	Headers map[string]string `json:"headers"`
	Body    any               `json:"body"`
	// BodyBase64 是「请求体以 base64 传二进制」的写法。黄豆等模块把加密后的
	// 字节直接 base64 塞进来，宿主只认 Body 的话请求体就是空的，接口必然报错。
	BodyBase64      string `json:"bodyBase64"`
	Binary          bool   `json:"binary"`
	TimeoutMS       int64  `json:"timeoutMs"`
	Limit           int64  `json:"limit"`
	FollowRedirects bool   `json:"followRedirects"`
	// NoRedirect 只取响应（不跟随跳转），模块接口版本 2 起可用。
	NoRedirect   bool   `json:"noRedirect"`
	AnyStatus    bool   `json:"anyStatus"`
	AcceptStatus []int  `json:"acceptStatus"`
	Ticket       uint64 `json:"ticket"`
	Background   bool   `json:"background"`
	Direct       bool   `json:"direct"`
}

type jsFetchResponse struct {
	Status    int                 `json:"status"`
	Headers   map[string][]string `json:"headers"`
	Body      any                 `json:"body"`
	Blocked   bool                `json:"blocked"`
	Oversized bool                `json:"oversized"`
	// URL 是跟随重定向之后的最终地址，模块拿它当基准解析相对路径。
	URL string `json:"url"`
	// rawBody 保留原始字节，供 binary 响应直接交给模块；不参与 JSON 编解码。
	rawBody []byte
}

type jsDramaPage struct {
	Items   []Drama `json:"items"`
	HasMore bool    `json:"hasMore"`
	Warning string  `json:"warning"`
}

type jsDetail struct {
	Drama    Drama     `json:"drama"`
	Chapters []Chapter `json:"chapters"`
}

type jsTextRequest struct {
	URL       string   `json:"url"`
	Referer   string   `json:"referer"`
	UserAgent string   `json:"userAgent"`
	Cookie    string   `json:"cookie"`
	NoCache   bool     `json:"noCache"`
	Body      string   `json:"body"`
	Mirrors   []string `json:"mirrors"`
	// 商店里的模块常把 fetch 的写法套在 fetchText 上（method / headers /
	// anyStatus / limit / followRedirects / timeoutMs）。这些字段这里全部接受，
	// 让同一个请求对象在两种接口下都能用。
	Method          string            `json:"method"`
	Headers         map[string]string `json:"headers"`
	AnyStatus       bool              `json:"anyStatus"`
	Limit           int64             `json:"limit"`
	FollowRedirects bool              `json:"followRedirects"`
	TimeoutMS       int64             `json:"timeoutMs"`
}

type jsTextResponse struct {
	Body string `json:"body"`
	URL  string `json:"url"`
	// Status 与 Headers 让模块能读到响应码与响应头（例如 set-cookie）。
	// 老模块不读这两个字段，返回它们不影响兼容性。
	Status  int                 `json:"status"`
	Headers map[string][]string `json:"headers"`
}

type jsPlaylistRequest struct {
	URL         string         `json:"url"`
	Referer     string         `json:"referer"`
	Credentials *jsCredentials `json:"credentials"`
}

type jsPlaylist struct {
	Playlist   string `json:"playlist"`
	URL        string `json:"url"`
	DurationMS int64  `json:"durationMs"`
}

type jsURL struct {
	Scheme   string `json:"scheme"`
	Host     string `json:"host"`
	Hostname string `json:"hostname"`
	Port     string `json:"port"`
	Path     string `json:"path"`
	Query    string `json:"query"`
	Fragment string `json:"fragment"`
	UserInfo bool   `json:"userInfo"`
	Href     string `json:"href"`
}

type jsCredentials struct {
	Cookie    string `json:"cookie"`
	Origin    string `json:"origin"`
	Referer   string `json:"referer"`
	UserAgent string `json:"userAgent"`
	ExpiresMS int64  `json:"expiresMs"`
}

type jsMedia struct {
	Credentials *jsCredentials `json:"credentials"`
	URL         string         `json:"url"`
	Referer     string         `json:"referer"`
	Playlist    string         `json:"playlist"`
	HLSKey      []byte         `json:"hlsKey"`
	CENCKey     []byte         `json:"cencKey"`
	Quality     int            `json:"quality"`
	DurationMS  int64          `json:"durationMs"`
	Variants    []jsMedia      `json:"variants"`
}

func (media jsMedia) providerMedia() ProviderMedia {
	converted := ProviderMedia{URL: media.URL, Referer: media.Referer, Playlist: media.Playlist, Quality: media.Quality,
		HLSKey: media.HLSKey, CENCKey: media.CENCKey, Duration: time.Duration(media.DurationMS) * time.Millisecond}
	if credentials := media.Credentials; credentials != nil {
		converted.Credentials = &MediaCredentials{Cookie: credentials.Cookie, Origin: credentials.Origin,
			Referer: credentials.Referer, UserAgent: credentials.UserAgent}
		if credentials.ExpiresMS > 0 {
			converted.Credentials.Expires = time.UnixMilli(credentials.ExpiresMS)
		}
	}
	for _, variant := range media.Variants {
		converted.Variants = append(converted.Variants, variant.providerMedia())
	}
	return converted
}

func moduleMedia(media ProviderMedia) jsMedia {
	converted := jsMedia{URL: media.URL, Referer: media.Referer, Playlist: media.Playlist, Quality: media.Quality,
		HLSKey: media.HLSKey, CENCKey: media.CENCKey, DurationMS: media.Duration.Milliseconds()}
	if credentials := media.Credentials; credentials != nil {
		converted.Credentials = &jsCredentials{Cookie: credentials.Cookie, Origin: credentials.Origin,
			Referer: credentials.Referer, UserAgent: credentials.UserAgent}
		if !credentials.Expires.IsZero() {
			converted.Credentials.ExpiresMS = credentials.Expires.UnixMilli()
		}
	}
	for _, variant := range media.Variants {
		converted.Variants = append(converted.Variants, moduleMedia(variant))
	}
	return converted
}

func (module *jsModule) provider(host Host) Provider {
	p := &jsProvider{module: module, host: host, exclusive: make(chan struct{}, 1), cache: map[string]moduleCacheEntry{},
		slots: make(chan struct{}, moduleInstanceLimit), idle: make(chan *jsInstance, moduleInstanceLimit)}
	module.active.Store(p)
	return p
}

func (module *jsModule) validCategory(category string) bool {
	// 空分类永远有效（应用的「全部」入口），不必起 VM 问模块。
	if strings.TrimSpace(category) == "" {
		return true
	}
	p := module.active.Load()
	if p == nil {
		// provider 还没创建时（模块刚注册、用户第一次点分类）不能直接判无效，
		// 否则表现为「点击分类提示内容分类无效」。此时按「合法 id」放行，
		// 真正的校验交给模块自己的 catalogPage（它内部会再判一次）。
		return validCategoryIDShape(category)
	}
	// 模块没导出 validCategory 时（商店里很多 maccmsweb 模板模块就是如此），
	// 不能一律判 false——那样模块自己 categories() 报的分类会被判无效，
	// 表现为「点击分类提示内容分类无效」。这类模块交给 catalogPage 自己兜底。
	if !p.exportsFunction("validCategory") {
		return validCategoryIDShape(category)
	}
	ctx, cancel := context.WithTimeout(context.Background(), moduleQuickTimeout)
	defer cancel()
	var valid bool
	if err := p.call(ctx, "validCategory", &valid, category); err != nil {
		return validCategoryIDShape(category)
	}
	return valid
}

// validCategoryIDShape 只做形态校验：排除缓存键分隔符、反斜杠与控制字符。
// 与 ValidNativeCategory 的前置规则保持一致，避免在 provider 就绪前误杀合法分类。
func validCategoryIDShape(category string) bool {
	if len(category) > 128 || strings.ContainsAny(category, "|\\\x00\r\n") {
		return false
	}
	return true
}

func (p *jsProvider) Descriptor() SourceDescriptor { return p.module.descriptor() }

func (p *jsProvider) ProvidesCapability(capability reflect.Type) bool {
	return p.module.capabilities[capability]
}

func (p *jsProvider) Categories(ctx context.Context, force bool) ([]Category, error) {
	var raw json.RawMessage
	if err := p.call(ctx, "categories", &raw, force); err != nil {
		return nil, err
	}
	var categories []Category
	if json.Unmarshal(raw, &categories) == nil {
		return categories, nil
	}
	var partial struct {
		Items      []Category `json:"items"`
		Incomplete bool       `json:"incomplete"`
	}
	if err := json.Unmarshal(raw, &partial); err != nil {
		return nil, err
	}
	if partial.Incomplete {
		return partial.Items, ErrCategoriesIncomplete
	}
	return partial.Items, nil
}

func (p *jsProvider) CatalogPage(ctx context.Context, page int, category string) ([]Drama, bool, error) {
	var result jsDramaPage
	if err := p.call(ctx, "catalogPage", &result, page, category); err != nil {
		return nil, false, err
	}
	// 模块常漏写 source / id 前缀，补全后再交给上层，避免「无权访问」。
	for index := range result.Items {
		normalizeModuleDrama(p.module.manifest.ID, &result.Items[index])
	}
	if result.Warning != "" {
		return result.Items, result.HasMore, errors.New(result.Warning)
	}
	return result.Items, result.HasMore, nil
}

func (p *jsProvider) Search(ctx context.Context, page int, query string) ([]Drama, bool, error) {
	items, more, _, err := p.SearchInCategory(ctx, page, query, "")
	return items, more, err
}

func (p *jsProvider) SearchWithWarning(ctx context.Context, page int, query string) ([]Drama, bool, string, error) {
	return p.SearchInCategory(ctx, page, query, "")
}

// SearchInCategory 从 guoappxpx (#350) 移植：category 非空时把分类作为第三个
// 参数传给脚本的 search(page, query, category)；为空时保持旧的调用契约。
func (p *jsProvider) SearchInCategory(ctx context.Context, page int, query, category string) ([]Drama, bool, string, error) {
	var result jsDramaPage
	var err error
	if category == "" {
		err = p.call(ctx, "search", &result, page, query)
	} else {
		err = p.call(ctx, "search", &result, page, query, category)
	}
	for index := range result.Items {
		normalizeModuleDrama(p.module.manifest.ID, &result.Items[index])
	}
	return result.Items, result.HasMore, result.Warning, err
}

func (p *jsProvider) Detail(ctx context.Context, sourceID string) (Drama, []Chapter, error) {
	var result jsDetail
	err := p.call(ctx, "detail", &result, sourceID)
	// 详情与分集同样补全：详情页的权限判断只看 drama.source。
	normalizeModuleDrama(p.module.manifest.ID, &result.Drama)
	if result.Drama.SourceID == "" {
		result.Drama.SourceID = strings.TrimSpace(sourceID)
	}
	normalizeModuleChapters(p.module.manifest.ID, result.Drama.SourceID, result.Chapters)
	return result.Drama, result.Chapters, err
}

func (p *jsProvider) Account(ctx context.Context, command string, payload json.RawMessage) (any, error) {
	var result any
	return result, p.call(ctx, "account", &result, command, payload)
}

func (p *jsProvider) ResolveMedia(ctx context.Context, task Task) (ProviderMedia, error) {
	// 有的模块不给 resolveMedia，而是在 detail 里把直链写进 chapter.videoUrl
	// （采集站常见：分集本身就带 m3u8/mp4）。这时直接用清单里的地址，
	// 不要报「模块未导出函数 resolveMedia」。
	if !p.exportsFunction("resolveMedia") {
		if url := strings.TrimSpace(task.Chapter.VideoURL); url != "" {
			return ProviderMedia{URL: url, Referer: task.Chapter.Referer}, nil
		}
		return ProviderMedia{}, errors.New("这个模块没有提供播放地址，请刷新详情后重试")
	}
	var media jsMedia
	if err := p.call(ctx, "resolveMedia", &media, task); err != nil {
		return ProviderMedia{}, err
	}
	return media.providerMedia(), nil
}

// exportsFunction 判断模块是否导出了某个函数，用于兼容不实现可选函数的模块。
func (p *jsProvider) exportsFunction(name string) bool {
	// 必须带超时：实例池只有 moduleInstanceLimit 个，并发搜索时可能全被占用，
	// 用 context.Background() 会在这里永久阻塞（点分类/搜索时表现为卡死）。
	ctx, cancel := context.WithTimeout(context.Background(), moduleQuickTimeout)
	defer cancel()
	instance, err := p.acquire(ctx)
	if err != nil {
		// 拿不到实例时按「已导出」处理，让 call 报出真实错误。
		return true
	}
	defer func() { p.idle <- instance }()
	if instance.exports == nil {
		return false
	}
	target := instance.exports.Get(name)
	if target == nil || goja.IsUndefined(target) || goja.IsNull(target) {
		return false
	}
	_, ok := goja.AssertFunction(target)
	return ok
}

func (p *jsProvider) call(ctx context.Context, function string, result any, arguments ...any) error {
	ctx, cancel := context.WithTimeout(withProxySource(ctx, p.module.manifest.ID), moduleCallTimeout)
	defer cancel()
	encoded, err := json.Marshal(arguments)
	if err != nil {
		return err
	}
	instance, err := p.acquire(ctx)
	if err != nil {
		return err
	}
	reuseInstance := true
	defer func() {
		if reuseInstance {
			p.idle <- instance
		}
	}()
	instance.ctx = ctx
	interrupted := make(chan struct{})
	stop := context.AfterFunc(ctx, func() {
		instance.vm.Interrupt(ctx.Err())
		close(interrupted)
	})
	value, err := instance.invoke(goja.Undefined(), instance.vm.ToValue(function), instance.vm.ToValue(string(encoded)))
	if !stop() {
		<-interrupted
		instance.vm.ClearInterrupt()
	}
	if err != nil || ctx.Err() != nil {
		// 超时/中断过的实例不再复用：插件里缓存的初始化 Promise（device/token 之类）
		// 会永远停在 pending，下次调用 await 它就表现为「不能是异步函数」。
		reuseInstance = false
	}
	if err != nil {
		return moduleError(ctx, err)
	}
	// iDuanJu 插件的桥接函数是 async，返回 Promise。goja 在同步调用返回时
	// 已把 Promise 跑到终态（含嵌套 await），这里直接取结果。
	if promise, ok := value.Export().(*goja.Promise); ok {
		switch promise.State() {
		case goja.PromiseStateFulfilled:
			settled := promise.Result()
			// async 函数没写 return 时结果是 undefined，等价于 null。
			if settled == nil || goja.IsUndefined(settled) || goja.IsNull(settled) {
				return json.Unmarshal([]byte("null"), result)
			}
			return instance.decode(settled, result)
		case goja.PromiseStateRejected:
			rejection := promise.Result()
			if rejection != nil && !goja.IsUndefined(rejection) && !goja.IsNull(rejection) {
				if mapped := moduleThrownValue(rejection); mapped != nil {
					return mapped
				}
				return errors.New(rejection.String())
			}
			return errors.New("模块执行失败")
		default:
			// Promise 一直没结算：可能是插件在等一个本沙箱没有的异步源。
			// 这个实例不再放回池里，避免后续调用继续拿到「中毒」的 VM；
			// 超时导致的未结算要按真实原因报，别误报成异步函数问题。
			reuseInstance = false
			if ctx.Err() != nil {
				return ctx.Err()
			}
			return errors.New("模块函数 " + function + " 无法完成（插件在等待不会返回的异步操作）")
		}
	}
	return json.Unmarshal([]byte(value.String()), result)
}

func moduleError(ctx context.Context, err error) error {
	var interrupted *goja.InterruptedError
	if errors.As(err, &interrupted) && ctx.Err() != nil {
		return ctx.Err()
	}
	var exception *goja.Exception
	if !errors.As(err, &exception) {
		return err
	}
	if cause := exception.Unwrap(); cause != nil {
		return cause
	}
	if thrown, ok := exception.Value().(*goja.Object); ok {
		if mapped := moduleThrownValue(thrown); mapped != nil {
			return mapped
		}
	}
	return errors.New(exception.Value().String())
}

// moduleThrownValue 把模块抛出的错误对象映射成本站错误。
//
// Promise 拒绝与同步 throw 走的是两条路径，但错误对象是同一个（iDuanJu 的
// host.error 会给 Error 补 code），登录判断要在两处保持一致。
func moduleThrownValue(value goja.Value) error {
	thrown, ok := value.(*goja.Object)
	if !ok {
		return nil
	}
	message := thrown.Get("message")
	if message == nil || goja.IsUndefined(message) {
		return nil
	}
	if login := thrown.Get("loginRequired"); login != nil && login.ToBoolean() {
		return SourceLoginError(message.String())
	}
	// iDuanJu 插件用 host.error('E_LOGIN_REQUIRED', …) 表达需要登录，
	// 与本站的「站源需要登录」是同一件事：前端据此弹登录入口。
	if code := thrown.Get("code"); code != nil && !goja.IsUndefined(code) &&
		strings.EqualFold(strings.TrimSpace(code.String()), "E_LOGIN_REQUIRED") {
		return SourceLoginError(message.String())
	}
	return errors.New(message.String())
}

func (p *jsProvider) acquire(ctx context.Context) (*jsInstance, error) {
	select {
	case instance := <-p.idle:
		return instance, nil
	default:
	}
	select {
	case instance := <-p.idle:
		return instance, nil
	case p.slots <- struct{}{}:
		instance, err := p.newInstance()
		if err != nil {
			<-p.slots
		}
		return instance, err
	case <-ctx.Done():
		return nil, ctx.Err()
	}
}

func (p *jsProvider) newInstance() (*jsInstance, error) {
	// 编译放在这里：模块注册时只做了语法检查，第一次真正起 VM 才编译。
	program, err := p.module.moduleScript()
	if err != nil {
		return nil, err
	}
	vm := goja.New()
	vm.SetFieldNameMapper(goja.TagFieldNameMapper("json", true))
	instance := &jsInstance{vm: vm, ctx: context.Background()}
	module, exports := vm.NewObject(), vm.NewObject()
	if err := module.Set("exports", exports); err != nil {
		return nil, err
	}
	if err := installByteArrayHelpers(vm); err != nil {
		return nil, err
	}
	if err := installRuntimeGlobals(vm); err != nil {
		return nil, err
	}
	wrapper, err := vm.RunProgram(program)
	if err != nil {
		return nil, moduleError(instance.ctx, err)
	}
	load, _ := goja.AssertFunction(wrapper)
	if _, err := load(goja.Undefined(), module, exports, p.hostObject(instance)); err != nil {
		return nil, moduleError(instance.ctx, err)
	}
	invoker, err := vm.RunProgram(moduleInvoker)
	if err != nil {
		return nil, err
	}
	bind, _ := goja.AssertFunction(invoker)
	bound, err := bind(goja.Undefined(), module.Get("exports"))
	if err != nil {
		return nil, moduleError(instance.ctx, err)
	}
	instance.invoke, _ = goja.AssertFunction(bound)
	// 记下 exports，供 exportsFunction 判断模块是否实现了可选函数。
	if exported := module.Get("exports"); exported != nil && !goja.IsUndefined(exported) && !goja.IsNull(exported) {
		instance.exports = exported.ToObject(vm)
	}
	return instance, nil
}

func (p *jsProvider) hostObject(instance *jsInstance) *goja.Object {
	id := p.module.manifest.ID
	host := instance.vm.NewObject()
	members := map[string]any{
		"source":    id,
		"dramaId":   func(sourceID string) string { return ProviderDramaID(id, sourceID) },
		"chapterId": func(sourceID, key string) string { return ProviderChapterID(id, sourceID, key) },
		// guoappcheng 商店的模块（maccms 采集站那一族）在脚本开头就读
		// host.manifest() 拿 config / base，本站自带的模块则直接把常量写在
		// 脚本里。缺了这两个成员，脚本一执行就报
		// "object has no member 'manifest'"。
		"manifest": func() any { return p.module.manifestData() },
		"baseUrl":  func() string { return p.module.manifest.effectiveBaseURL() },
		"cookie": map[string]any{
			"get": func(address, name string) string {
				parsed, err := url.Parse(address)
				if err != nil {
					return ""
				}
				for _, cookie := range p.cookieStore().Cookies(parsed) {
					if strings.EqualFold(cookie.Name, name) {
						return cookie.Value
					}
				}
				return ""
			},
			"set": func(address, name, value string) {
				parsed, err := url.Parse(address)
				if err != nil || name == "" {
					return
				}
				p.cookieStore().SetCookies(parsed, []*http.Cookie{{Name: name, Value: value, Path: "/"}})
			},
		},
		"cookieGet": func(address, name string) string {
			parsed, err := url.Parse(address)
			if err != nil {
				return ""
			}
			for _, cookie := range p.cookieStore().Cookies(parsed) {
				if strings.EqualFold(cookie.Name, name) {
					return cookie.Value
				}
			}
			return ""
		},
		"cookieSet": func(address, name, value string) bool {
			parsed, err := url.Parse(address)
			if err != nil || name == "" {
				return false
			}
			p.cookieStore().SetCookies(parsed, []*http.Cookie{{Name: name, Value: value, Path: "/"}})
			return true
		},
		"fetch": func(request jsFetchRequest) jsFetchResponse {
			var body []byte
			switch {
			case request.BodyBase64 != "":
				// 模块把加密后的二进制体以 base64 传进来（黄豆等）。
				decoded, err := base64.StdEncoding.DecodeString(request.BodyBase64)
				if err != nil {
					instance.fail(errors.New("请求体不是合法的 base64"), false)
					return jsFetchResponse{}
				}
				body = decoded
			case request.Body != nil:
				value := instance.vm.ToValue(request.Body)
				if !goja.IsUndefined(value) && !goja.IsNull(value) {
					body = instance.bytesOf(value)
				}
			}
			jar := p.cookieStore()
			requestURL, urlErr := url.Parse(request.URL)
			if urlErr == nil && request.URL != "" {
				if request.Headers == nil {
					request.Headers = map[string]string{}
				}
				if _, exists := request.Headers["Cookie"]; !exists {
					parts := []string{}
					for _, cookie := range jar.Cookies(requestURL) {
						parts = append(parts, cookie.Name+"="+cookie.Value)
					}
					// iDuanJu 的 cookieShare：登录站点（如 hongguoduanju.com）的
					// Cookie 要跟随到播放/列表 API 的域名上。
					if shared := jar.SharedHeader(p.module.manifest, requestURL); shared != "" {
						parts = append(parts, shared)
					}
					if len(parts) > 0 {
						request.Headers["Cookie"] = strings.Join(parts, "; ")
					}
				}
			}
			fetched, err := p.fetch(instance.ctx, request, body)
			if urlErr == nil && request.URL != "" {
				if values := fetched.Headers["Set-Cookie"]; len(values) > 0 {
					cookies := make([]*http.Cookie, 0, len(values))
					for _, line := range values {
						if cookie, parseErr := http.ParseSetCookie(line); parseErr == nil {
							cookies = append(cookies, cookie)
						}
					}
					if len(cookies) > 0 {
						jar.SetCookies(requestURL, cookies)
					}
				}
			}
			result := jsFetchResponse{Status: fetched.Status, Headers: fetched.Headers,
				Blocked: fetched.Blocked, Oversized: fetched.Oversized, URL: fetched.URL}
			// 响应体默认按文本给（模块大多当字符串用）；请求声明 binary 时给真正的
			// 字节数组，否则 gzip / AES 这类二进制响应会被转成 string 破坏掉。
			if request.Binary {
				result.Body = instance.bytesValue(fetched.rawBody)
			} else {
				result.Body = string(fetched.rawBody)
			}
			if err != nil {
				instance.failResponse(err, result)
			}
			return result
		},
		"fetchText": func(request jsTextRequest) jsTextResponse {
			response, err := p.fetchText(instance.ctx, request)
			if err != nil {
				instance.fail(err, false)
			}
			return response
		},
		"parseUrl":      parseModuleURL,
		"preferredSite": func() string { return p.host.PreferredSite(id) },
		// resolveRedirects 批量解析落地地址：站源的签名短链 / 302 跳板
		// 逐跳走 HEAD，只读 Location 头。返回顺序与入参一致；
		// 某个地址解析失败时保留原地址（不抛错），模块自己判断要不要用。
		"resolveRedirects": func(urls goja.Value) goja.Value {
			var list []string
			if err := instance.decode(urls, &list); err != nil {
				instance.fail(err, false)
			}
			if len(list) > moduleRedirectLimit {
				instance.fail(
					fmt.Errorf("重定向解析数量超出上限 %d", moduleRedirectLimit),
					false,
				)
			}
			for _, raw := range list {
				if _, err := p.allowedAddress(raw); err != nil {
					instance.fail(err, false)
				}
			}
			resolved := make([]string, len(list))
			copy(resolved, list)
			if len(list) == 0 {
				return instance.vm.ToValue(resolved)
			}
			var wait sync.WaitGroup
			limit := make(chan struct{}, 8)
			for index := range list {
				select {
				case limit <- struct{}{}:
				case <-instance.ctx.Done():
					wait.Wait()
					instance.fail(instance.ctx.Err(), false)
				}
				wait.Add(1)
				go func(index int) {
					defer wait.Done()
					defer func() { <-limit }()
					if final, err := p.host.ResolveRedirect(instance.ctx, list[index]); err == nil && final != "" {
						resolved[index] = final
						// 导航页的跳转结果也是「发现背书」的来源：
						// 站源在导航页里拿到落地域名后可以直接 setDynamicHosts。
						if p.isDiscoverySource(list[index]) {
							p.recordDiscoveredURL(list[index], final)
						}
					}
				}(index)
			}
			wait.Wait()
			return instance.vm.ToValue(resolved)
		},
		"fetchPlaylist": func(request jsPlaylistRequest) (jsPlaylist, error) {
			return p.fetchPlaylist(instance.ctx, request)
		},
		"exclusive": func(call goja.FunctionCall) goja.Value {
			critical, ok := goja.AssertFunction(call.Argument(0))
			if !ok {
				panic(instance.vm.NewTypeError("exclusive 需要一个函数"))
			}
			if instance.exclusive {
				panic(instance.vm.NewTypeError("exclusive 不可重入"))
			}
			select {
			case p.exclusive <- struct{}{}:
			case <-instance.ctx.Done():
				panic(instance.vm.NewGoError(instance.ctx.Err()))
			}
			instance.exclusive = true
			defer func() {
				instance.exclusive = false
				<-p.exclusive
			}()
			value, err := critical(goja.Undefined())
			if err != nil {
				panic(err)
			}
			return value
		},
		"prepareWebMedia": func(media jsMedia, sourceName string) (jsMedia, error) {
			prepared, err := p.host.PrepareWebMedia(instance.ctx, media.providerMedia(), sourceName)
			return moduleMedia(prepared), err
		},
		"loadState": func(name string) (string, error) {
			data, err := p.host.LoadState(moduleStatePrefix + id + "-" + name)
			return string(data), err
		},
		"saveState": func(name, value string) error {
			return p.host.SaveState(moduleStatePrefix+id+"-"+name, []byte(value))
		},
		"log": func(message string) {
			if downloader, ok := p.host.(*Downloader); ok {
				downloader.recordDiagnostic(diagnosticEvent{Time: time.Now(), Level: "info", Event: "module", Source: id, Message: message})
			}
		},
	}
	maps.Copy(members, p.hostUtilities(instance))
	// 动态域名（模块接口版本 2）：脚本自己注册当前可用域名。
	// 清单没声明 dynamicHosts 时这三个成员不存在，脚本一用就报错，
	// 而不是悄悄拿到空数组继续跑。
	if p.module.manifest.DynamicHosts != nil {
		members["setDynamicHosts"] = func(hosts []string) ([]string, error) {
			return p.setDynamicHosts(hosts)
		}
		members["dynamicHosts"] = func() []string {
			return p.module.dynamicHostsSnapshot()
		}
		members["discoveredHosts"] = func() []string {
			return p.module.discoveredHostsSnapshot()
		}
	}
	for name, member := range members {
		_ = host.Set(name, member)
	}
	return host
}

func (instance *jsInstance) fail(err error, oversized bool) {
	instance.failResponse(err, jsFetchResponse{Oversized: oversized})
}

func (instance *jsInstance) failResponse(err error, response jsFetchResponse) {
	failure := instance.vm.NewGoError(err)
	var backoff *RequestBackoff
	_ = failure.Set("backoff", errors.As(err, &backoff))
	_ = failure.Set("oversized", response.Oversized)
	_ = failure.Set("status", response.Status)
	body := response.Body
	if raw, ok := body.([]byte); ok {
		body = string(raw)
	}
	_ = failure.Set("body", body)
	_ = failure.Set("blocked", response.Blocked)
	panic(failure)
}

func moduleBody(body string) []byte {
	if body == "" {
		return nil
	}
	return []byte(body)
}

func parseModuleURL(raw string) (jsURL, error) {
	address, err := url.Parse(raw)
	if err != nil {
		return jsURL{}, errors.New("地址无效")
	}
	return jsURL{Scheme: address.Scheme, Host: address.Host, Hostname: address.Hostname(), Port: address.Port(),
		Path: address.Path, Query: address.RawQuery, Fragment: address.Fragment, UserInfo: address.User != nil, Href: address.String()}, nil
}

// allowedAddress 校验地址在模块白名单内，第二个返回值表示它走的是动态域名。
// 动态域名的请求还要额外挂「仅公网」守卫，防 SSRF。
func (p *jsProvider) allowedAddress(raw string) (bool, error) {
	address, err := url.Parse(raw)
	if err != nil || address.Scheme != "https" && address.Scheme != "http" || address.Hostname() == "" {
		return false, errors.New("请求地址无效")
	}
	if allowed, dynamic := p.module.allowsURL(address); allowed {
		return dynamic, nil
	}
	if p.module.allowsDynamicHost(address.Hostname()) {
		if address.User != nil {
			return false, errors.New("动态域名请求不能包含认证信息")
		}
		if p.module.manifest.DynamicHosts.httpsOnly() && !strings.EqualFold(address.Scheme, "https") {
			return false, fmt.Errorf("动态域名 %s 仅允许 HTTPS 访问", address.Hostname())
		}
		if !isStandardPort(strings.ToLower(address.Scheme), address.Port()) {
			return false, fmt.Errorf("动态域名 %s 不允许使用非标准端口", address.Hostname())
		}
		return true, nil
	}
	return false, fmt.Errorf("模块清单未声明访问 %s", address.Hostname())
}

// isDiscoverySource 判断这次请求是不是清单声明的「导航页」之一。
// 只有导航页的响应才允许发现新域名（导航页发现背书）。
func (p *jsProvider) isDiscoverySource(rawURL string) bool {
	cfg := p.module.manifest.DynamicHosts
	return cfg != nil && cfg.Mode == dynamicHostModeDiscovered && sourceMatchesURL(cfg.Sources, rawURL)
}

func (p *jsProvider) recordDiscoveredURL(baseURL, rawRef string) {
	cfg := p.module.manifest.DynamicHosts
	if cfg == nil || cfg.Mode != dynamicHostModeDiscovered {
		return
	}
	if host := extractDiscoveredHostFromURL(baseURL, rawRef, cfg.httpsOnly()); host != "" {
		p.module.recordDiscoveredHosts(host)
	}
}

// recordDiscoveredResponse 从导航页响应里收集候选域名：Location 头、最终地址、
// 以及正文里的 URL（只扫文本类响应，最多 4MB）。
func (p *jsProvider) recordDiscoveredResponse(requestURL string, response HTTPResponse, binary bool) {
	cfg := p.module.manifest.DynamicHosts
	if cfg == nil || cfg.Mode != dynamicHostModeDiscovered {
		return
	}
	base := response.URL
	if base == "" {
		base = requestURL
	}
	headers := http.Header(response.Header)
	for _, location := range headers.Values("Location") {
		p.recordDiscoveredURL(base, location)
	}
	p.recordDiscoveredURL("", response.URL)
	if !binary && len(response.Body) > 0 {
		p.module.recordDiscoveredHosts(extractDiscoveredHosts(response.Body, headers.Get("Content-Type"), cfg.httpsOnly())...)
	}
}

// setDynamicHosts 是 host.setDynamicHosts 的实现：校验 + 落盘 + 失效旧的重定向。
func (p *jsProvider) setDynamicHosts(rawHosts []string) ([]string, error) {
	var persist func([]string) error
	downloader, hasDownloader := p.host.(*Downloader)
	if hasDownloader {
		persist = func(hosts []string) error {
			return downloader.saveModuleDynamicHosts(p.module, hosts)
		}
	}
	updated, err := p.module.setDynamicHosts(rawHosts, persist)
	if err != nil {
		return nil, err
	}
	if hasDownloader {
		// 旧的首选站点可能已经被换掉了，失效掉免得之后直接打空域名。
		if preferred := downloader.PreferredSite(p.module.manifest.ID); preferred != "" {
			if _, allowedErr := p.allowedAddress(preferred); allowedErr != nil {
				downloader.RememberSite(p.module.manifest.ID, "")
			}
		}
	}
	return updated, nil
}

// redirectValidator 逐跳校验重定向目标。
//
// 全版本统一走这里：普通模块只认清单静态域名；导航页（discovered）额外允许
// 把「公网正规域名」登记为候选——这正是「导航页发现背书」的落点。跨到动态
// 域名或导航页跳转时给请求挂上「仅公网」守卫。
func (p *jsProvider) redirectValidator() func(*http.Request, []*http.Request) error {
	return func(next *http.Request, via []*http.Request) error {
		if next == nil || next.URL == nil {
			return errors.New("重定向目标地址无效")
		}
		startURL := ""
		if len(via) > 0 && via[0].URL != nil {
			startURL = via[0].URL.String()
		}
		if p.isDiscoverySource(startURL) {
			if len(via) >= dynamicRedirectHopLimit {
				return errors.New("导航源重定向次数过多")
			}
			cfg := p.module.manifest.DynamicHosts
			if allowed, dynamic := p.module.allowsURL(next.URL); allowed {
				p.recordDiscoveredURL("", next.URL.String())
				if dynamic {
					*next = *next.WithContext(withPublicNetworkOnly(next.Context()))
				}
				return nil
			}
			host := extractDiscoveredHostFromURL("", next.URL.String(), cfg.httpsOnly())
			if host == "" {
				return fmt.Errorf("导航源重定向目标不允许：%s", next.URL.Hostname())
			}
			p.module.recordDiscoveredHosts(host)
			*next = *next.WithContext(withPublicNetworkOnly(next.Context()))
			return nil
		}
		dynamic, err := p.allowedAddress(next.URL.String())
		if err != nil {
			return err
		}
		if dynamic {
			*next = *next.WithContext(withPublicNetworkOnly(next.Context()))
		}
		return nil
	}
}

func (p *jsProvider) fetchPlaylist(ctx context.Context, request jsPlaylistRequest) (jsPlaylist, error) {
	media := jsMedia{Credentials: request.Credentials}.providerMedia()
	playlist, address, err := p.host.FetchPlaylist(ctx, request.URL, request.Referer, media.Credentials)
	return jsPlaylist{Playlist: playlist, URL: address, DurationMS: M3u8Duration(playlist).Milliseconds()}, err
}

func (p *jsProvider) fetchText(ctx context.Context, request jsTextRequest) (jsTextResponse, error) {
	dynamic, err := p.allowedAddress(request.URL)
	if err != nil {
		return jsTextResponse{}, err
	}
	discoverySource := p.isDiscoverySource(request.URL)
	usePublicOnly := dynamic
	var mirrors []string
	for _, mirror := range request.Mirrors {
		mirrorDynamic, mirrorErr := p.allowedAddress(mirror)
		if mirrorErr != nil {
			continue
		}
		// 导航页的镜像也必须是导航页，否则等于给了模块一条绕过发现背书的私路。
		if discoverySource && !p.isDiscoverySource(mirror) {
			continue
		}
		if mirrorDynamic {
			usePublicOnly = true
		}
		mirrors = append(mirrors, mirror)
	}
	// 模块把 fetch 的写法套在 fetchText 上时（带 method / headers / anyStatus /
	// limit / followRedirects / timeoutMs），改走 fetch 通道，这样响应码与响应头
	// 都能拿到。商店里的 dongpiandi 就是这种写法，走原路径会拿不到 status。
	if request.usesFetchShape() {
		response, err := p.fetch(ctx, jsFetchRequest{
			Method:          request.Method,
			URL:             request.URL,
			Headers:         request.Headers,
			TimeoutMS:       request.TimeoutMS,
			Limit:           request.Limit,
			FollowRedirects: request.FollowRedirects,
			AnyStatus:       request.AnyStatus,
		}, moduleBody(request.Body))
		return jsTextResponse{
			Body: string(response.rawBody), URL: request.URL, Status: response.Status, Headers: response.Headers,
		}, err
	}
	reqCtx := withRedirectValidator(ctx, p.redirectValidator())
	if usePublicOnly {
		reqCtx = withPublicNetworkOnly(reqCtx)
	}
	response, err := p.host.FetchText(reqCtx, TextRequest{URL: request.URL, Referer: request.Referer, UserAgent: request.UserAgent,
		Cookie: request.Cookie, NoCache: request.NoCache, Body: moduleBody(request.Body), Mirrors: mirrors})
	if err == nil && discoverySource {
		p.recordDiscoveredURL("", response.URL)
		if response.Body != "" {
			p.module.recordDiscoveredHosts(extractDiscoveredHosts(
				[]byte(response.Body), "", p.module.manifest.DynamicHosts.httpsOnly())...)
		}
	}
	return jsTextResponse{Body: response.Body, URL: response.URL, Status: 200}, err
}

// usesFetchShape 判断这次 fetchText 调用是否用了 fetch 风格的字段。
func (request jsTextRequest) usesFetchShape() bool {
	return strings.TrimSpace(request.Method) != "" || len(request.Headers) > 0 ||
		request.AnyStatus || request.Limit > 0 || request.FollowRedirects || request.TimeoutMS > 0
}

func (p *jsProvider) fetch(ctx context.Context, request jsFetchRequest, body []byte) (jsFetchResponse, error) {
	dynamic, err := p.allowedAddress(request.URL)
	if err != nil {
		return jsFetchResponse{}, err
	}
	if request.Background {
		ctx = context.WithValue(ctx, BackgroundCatalogKey{}, true)
	}
	// noRedirect 只在接口版本 2 的模块上认，老模块别因为这个字段改变行为。
	noRedirect := request.NoRedirect && p.module.manifest.API >= 2
	discoverySource := p.isDiscoverySource(request.URL)
	response, err := p.host.Fetch(ctx, HTTPRequest{
		Label: p.module.manifest.Name, Method: request.Method, URL: request.URL, Header: request.Headers,
		Body: body, Timeout: time.Duration(request.TimeoutMS) * time.Millisecond, Limit: request.Limit,
		FollowRedirects: request.FollowRedirects, NoRedirect: noRedirect, AnyStatus: request.AnyStatus,
		AcceptJSONStatus: request.AcceptStatus, Ticket: request.Ticket, Direct: request.Direct,
		PublicNetworkOnly: dynamic, ValidateRedirect: p.redirectValidator(),
	})
	// 导航页的响应是「发现背书」的输入：Location、最终地址、正文里的域名都算。
	if discoverySource {
		p.recordDiscoveredResponse(request.URL, response, request.Binary)
	}
	if err != nil {
		return jsFetchResponse{Status: response.Status, rawBody: response.Body, URL: response.URL,
			Blocked: response.Blocked, Oversized: response.Oversized}, err
	}
	return jsFetchResponse{Status: response.Status, Headers: response.Header, rawBody: response.Body,
		URL: response.URL, Blocked: response.Blocked, Oversized: response.Oversized}, nil
}
