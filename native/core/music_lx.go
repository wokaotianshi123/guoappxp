package core

import (
	"bytes"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/md5"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"math/big"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"

	"github.com/dop251/goja"
)

// 落雪音乐自定义音源：脚本只负责 musicUrl / lyric / pic 解析，搜索与歌单
// 由 Flutter 侧的平台接口和本机 MusicStore 完成。这里把糖果 APK 里的
// goja 兼容层原文嵌进来，网络走项目现有的 Downloader 客户端。
const (
	lxMusicCacheLimit = 16
	lxMusicCacheTTL   = 30 * time.Minute
	lxMusicFetchBytes = 16 << 20
	lxMusicFetchTime  = 30 * time.Second
)

var lxMusicShimProgram = goja.MustCompile("lx-music-shim", lxMusicShim, true)

const lxMusicShim = `// 落雪音乐（LX Music）自定义音源兼容层：在 goja 内提供 globalThis.lx。
// 以糖果 APK 提取的 shim 为基础，并对照 lx-music-mobile 的
// user-api-preload.js 补齐官方 2.x 的事件 Promise / inited.sources 对象 /
// binary 响应等行为。音源脚本只负责 musicUrl/lyric/pic 解析，搜索与歌单由
// 应用侧平台接口完成，与落雪本体分工一致。网络走宿主 __lxFetch，定时器走
// 宿主泵，加密走宿主原语。脚本原文不做变换直接求值。

function __lxStr(value) {
  return value === undefined || value === null ? "" : String(value);
}
function __lxBytes(value) {
  if (value instanceof Uint8Array) return value;
  if (value instanceof ArrayBuffer) return new Uint8Array(value);
  if (Array.isArray(value)) return new Uint8Array(value);
  return host.utf8Encode(__lxStr(value));
}

// ---- Buffer（落雪 utils.buffer 与 Node 风格 Buffer.from 的共同底座）----
class LxBuffer extends Uint8Array {
  toString(encoding) {
    return __lxBufToString(this, encoding || "utf8");
  }
  static from(data, encoding) {
    if (data instanceof Uint8Array) return new LxBuffer(data);
    if (Array.isArray(data)) return new LxBuffer(data);
    if (data instanceof ArrayBuffer) return new LxBuffer(new Uint8Array(data));
    return new LxBuffer(__lxDecodeText(__lxStr(data), encoding || "utf8"));
  }
  static alloc(size, fill) {
    const buf = new LxBuffer(size);
    if (fill !== undefined) buf.fill(typeof fill === "number" ? fill : __lxBytes(fill)[0] || 0);
    return buf;
  }
  static concat(list) {
    let total = 0;
    for (const item of list) total += item.length;
    const out = new LxBuffer(total);
    let offset = 0;
    for (const item of list) { out.set(item, offset); offset += item.length; }
    return out;
  }
  static isBuffer(value) { return value instanceof Uint8Array; }
}
function __lxDecodeText(text, encoding) {
  switch (__lxStr(encoding).toLowerCase()) {
    case "base64": return host.base64Decode(text);
    case "hex": return host.hexDecode(text);
    case "binary": case "latin1": {
      const bytes = new Uint8Array(text.length);
      for (let i = 0; i < text.length; i++) bytes[i] = text.charCodeAt(i) & 0xff;
      return bytes;
    }
    default: return host.utf8Encode(text);
  }
}
function __lxBufToString(buf, encoding) {
  const bytes = __lxBytes(buf);
  switch (__lxStr(encoding).toLowerCase()) {
    case "base64": return host.base64Encode(bytes);
    case "hex": return host.hexEncode(bytes);
    case "binary": case "latin1": {
      let out = "";
      for (let i = 0; i < bytes.length; i++) out += String.fromCharCode(bytes[i]);
      return out;
    }
    default: return host.utf8Decode(bytes);
  }
}
if (typeof globalThis.Buffer === "undefined") globalThis.Buffer = LxBuffer;

// ---- Web 标准面补齐 ----
if (typeof globalThis.TextEncoder === "undefined") {
  globalThis.TextEncoder = class { encode(text) { return host.utf8Encode(__lxStr(text)); } };
}
if (typeof globalThis.TextDecoder === "undefined") {
  globalThis.TextDecoder = class {
    constructor(label) { this.encoding = __lxStr(label || "utf-8").toLowerCase(); }
    decode(data) { return host.utf8Decode(__lxBytes(data === undefined ? new Uint8Array(0) : data)); }
  };
}
if (typeof globalThis.atob === "undefined") {
  globalThis.atob = function (text) { return __lxBufToString(host.base64Decode(__lxStr(text)), "binary"); };
  globalThis.btoa = function (text) { return host.base64Encode(__lxDecodeText(__lxStr(text), "binary")); };
}
if (typeof globalThis.URLSearchParams === "undefined") {
  globalThis.URLSearchParams = class {
    constructor(init) {
      this.pairs = [];
      if (typeof init === "string") {
        for (const part of init.replace(/^\?/, "").split("&")) {
          if (!part) continue;
          const at = part.indexOf("=");
          const key = at < 0 ? part : part.slice(0, at);
          const value = at < 0 ? "" : part.slice(at + 1);
          this.pairs.push([decodeURIComponent(key.replace(/\+/g, " ")),
            decodeURIComponent(value.replace(/\+/g, " "))]);
        }
      } else if (init && typeof init === "object") {
        for (const key of Object.keys(init)) this.pairs.push([key, __lxStr(init[key])]);
      }
    }
    get(key) { const hit = this.pairs.find((p) => p[0] === key); return hit ? hit[1] : null; }
    set(key, value) { this.delete(key); this.pairs.push([key, __lxStr(value)]); }
    append(key, value) { this.pairs.push([key, __lxStr(value)]); }
    delete(key) { this.pairs = this.pairs.filter((p) => p[0] !== key); }
    has(key) { return this.pairs.some((p) => p[0] === key); }
    toString() {
      return this.pairs.map((p) => encodeURIComponent(p[0]) + "=" + encodeURIComponent(p[1])).join("&");
    }
  };
}
if (typeof globalThis.URL === "undefined") {
  globalThis.URL = class {
    constructor(url, base) {
      const href = base ? host.resolveUrl(__lxStr(base), __lxStr(url)) : __lxStr(url);
      const parsed = host.parseUrl(href);
      this.href = parsed.href;
      this.protocol = parsed.scheme ? parsed.scheme + ":" : "";
      this.host = parsed.host;
      this.hostname = parsed.hostname;
      this.port = parsed.port;
      this.pathname = parsed.path;
      this.search = parsed.query ? "?" + parsed.query : "";
      this.hash = parsed.fragment ? "#" + parsed.fragment : "";
      this.origin = parsed.scheme && parsed.host ? parsed.scheme + "://" + parsed.host : "null";
      this.searchParams = new URLSearchParams(parsed.query || "");
    }
    toString() { return this.href; }
  };
}
if (typeof globalThis.console === "undefined") {
  const log = function () {
    host.__lxLog(Array.prototype.map.call(arguments, __lxStr).join(" "));
  };
  globalThis.console = {log: log, info: log, warn: log, error: log, debug: log};
}
globalThis.setTimeout = function (callback, delay) {
  const args = Array.prototype.slice.call(arguments, 2);
  return host.__lxSetTimer(Math.max(0, Number(delay) || 0), false, function () {
    if (typeof callback === "function") callback.apply(undefined, args);
  });
};
globalThis.setInterval = function (callback, delay) {
  const args = Array.prototype.slice.call(arguments, 2);
  return host.__lxSetTimer(Math.max(1, Number(delay) || 0), true, function () {
    if (typeof callback === "function") callback.apply(undefined, args);
  });
};
globalThis.clearTimeout = function (id) { host.__lxClearTimer(id); };
globalThis.clearInterval = function (id) { host.__lxClearTimer(id); };

// ---- lx.request：回调式，resp.body 自动 JSON 解析，resp.raw 为原始字节 ----
function __lxRequest(url, options, callback) {
  if (typeof options === "function") { callback = options; options = {}; }
  options = options || {};
  const binary = options.binary === true;
  const headers = {};
  const rawHeaders = options.headers || {};
  for (const key of Object.keys(rawHeaders)) headers[key] = __lxStr(rawHeaders[key]);
  let body = options.body;
  if (options.form && typeof options.form === "object") {
    body = new URLSearchParams(options.form).toString();
    if (!headers["Content-Type"] && !headers["content-type"]) {
      headers["Content-Type"] = "application/x-www-form-urlencoded";
    }
  } else if (body !== undefined && body !== null && typeof body === "object" &&
      !(body instanceof Uint8Array)) {
    body = JSON.stringify(body);
    if (!headers["Content-Type"] && !headers["content-type"]) {
      headers["Content-Type"] = "application/json";
    }
  }
  let cancelled = false;
  host.__lxFetch({
    method: __lxStr(options.method || "GET").toUpperCase(),
    url: __lxStr(url),
    headers: headers,
    body: body === undefined || body === null ? null : __lxBytes(body),
    binary: binary,
    timeoutMs: Math.min(Math.max(Number(options.timeout) || 15000, 1000), 30000),
  }, function (result) {
    if (cancelled || typeof callback !== "function") return;
    if (result.error) { callback(new Error(result.error), null, null); return; }
    const text = host.utf8Decode(result.body);
    let parsed = text;
    try { parsed = JSON.parse(text); } catch (e) { /* 非 JSON 保持文本 */ }
    const raw = new LxBuffer(result.body);
    const value = binary ? raw : parsed;
    const resp = {
      statusCode: result.status,
      statusMessage: result.statusMessage || "",
      headers: result.headers || {},
      body: value,
      raw: raw,
    };
    callback(null, resp, value);
  });
  return function () { cancelled = true; };
}
// 部分新脚本用 fetch，顺手提供最小实现。
if (typeof globalThis.fetch === "undefined") {
  globalThis.fetch = function (url, options) {
    return new Promise(function (resolve, reject) {
      __lxRequest(url, options || {}, function (error, resp) {
        if (error) { reject(error); return; }
        resolve({
          ok: resp.statusCode >= 200 && resp.statusCode < 300,
          status: resp.statusCode,
          headers: {get: function (name) {
            return resp.headers[__lxStr(name).toLowerCase()] || null;
          }},
          text: function () { return Promise.resolve(host.utf8Decode(resp.raw)); },
          json: function () {
            return Promise.resolve(typeof resp.body === "object" ? resp.body
              : JSON.parse(host.utf8Decode(resp.raw)));
          },
        });
      });
    });
  };
}

// ---- lx 全局与事件 ----
const __lxState = {handler: null, inited: null, updateAlert: null, initWaiters: []};
globalThis.lx = {
  EVENT_NAMES: {request: "request", inited: "inited", updateAlert: "updateAlert"},
  request: __lxRequest,
  send: function (eventName, data) {
    if (eventName === "inited") {
      if (__lxState.inited) return Promise.reject(new Error("Script is inited"));
      __lxState.inited = data || {};
      const waiters = __lxState.initWaiters.splice(0);
      for (const resolve of waiters) resolve(__lxState.inited);
      return Promise.resolve();
    } else if (eventName === "updateAlert") {
      if (__lxState.updateAlert) {
        return Promise.reject(new Error("The update alert can only be called once."));
      }
      __lxState.updateAlert = data || null;
      return Promise.resolve();
    }
    return Promise.reject(new Error("The event is not supported: " + eventName));
  },
  on: function (eventName, handler) {
    if (eventName === "request") {
      __lxState.handler = handler;
      return Promise.resolve();
    }
    return Promise.reject(new Error("The event is not supported: " + eventName));
  },
  utils: {
    crypto: {
      md5: function (data) { return host.__lxMd5(__lxBytes(data)); },
      randomBytes: function (size) { return new LxBuffer(host.__lxRandomBytes(Number(size) || 0)); },
      aesEncrypt: function (data, mode, key, iv) {
        return new LxBuffer(host.__lxAesEncrypt(
          __lxBytes(data), __lxStr(mode), __lxBytes(key),
          iv === undefined || iv === null ? new Uint8Array(0) : __lxBytes(iv)));
      },
      rsaEncrypt: function (data, key) {
        return new LxBuffer(host.__lxRsaEncrypt(__lxBytes(data), __lxStr(key)));
      },
    },
    buffer: {
      from: function (data, encoding) { return LxBuffer.from(data, encoding); },
      bufToString: function (buf, encoding) { return __lxBufToString(buf, encoding); },
    },
  },
  version: "2.0.0",
  env: "mobile",
  currentScriptInfo: host.__lxScriptInfo,
};
globalThis.__lxExports = {
  __lxInit: function () {
    if (__lxState.inited) {
      return {inited: __lxState.inited, updateAlert: __lxState.updateAlert};
    }
    return new Promise(function (resolve) {
      __lxState.initWaiters.push(function (inited) {
        resolve({inited: inited, updateAlert: __lxState.updateAlert});
      });
    });
  },
  __lxRequest: function (source, action, info) {
    if (typeof __lxState.handler !== "function") {
      throw new Error("音源脚本未注册 request 处理器");
    }
    return __lxState.handler({source: source, action: action, info: info});
  },
};
`

type lxMusicInstance struct {
	scriptID  string
	hash      string
	vm        *goja.Runtime
	exports   *goja.Object
	info      map[string]any
	createdAt time.Time
}

type lxMusicEngine struct {
	mu      sync.Mutex
	owner   *nativeEngine
	ctx     context.Context
	sources map[string]*lxMusicInstance
	timers  int64
}

func newLxMusicEngine(owner *nativeEngine) *lxMusicEngine {
	return &lxMusicEngine{owner: owner, sources: map[string]*lxMusicInstance{}}
}

func (engine *nativeEngine) lxMusic() *lxMusicEngine {
	engine.lxMu.Lock()
	defer engine.lxMu.Unlock()
	if engine.lx == nil {
		engine.lx = newLxMusicEngine(engine)
	}
	return engine.lx
}

func (engine *nativeEngine) nativeLxInit(ctx context.Context, input nativeInput) (any, error) {
	return engine.lxMusic().init(ctx, input.LxScriptID, input.LxScript)
}

func (engine *nativeEngine) nativeLxRequest(ctx context.Context, input nativeInput) (any, error) {
	value, err := engine.lxMusic().request(
		ctx,
		input.LxScriptID,
		input.LxScript,
		input.LxPlatform,
		input.LxAction,
		input.LxInfo,
	)
	if err != nil {
		return nil, err
	}
	return map[string]any{"value": value}, nil
}

func (m *lxMusicEngine) init(ctx context.Context, scriptID, script string) (map[string]any, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.ctx = ctx
	instance, err := m.instanceLocked(scriptID, script)
	if err != nil {
		return nil, err
	}
	value, err := lxCallInit(instance)
	if err != nil {
		return nil, err
	}
	if value == nil || goja.IsUndefined(value) || goja.IsNull(value) {
		return map[string]any{}, nil
	}
	if result, ok := value.Export().(map[string]any); ok {
		return result, nil
	}
	return map[string]any{"inited": value.Export()}, nil
}

func (m *lxMusicEngine) request(
	ctx context.Context,
	scriptID, script, platform, action string,
	rawInfo json.RawMessage,
) (any, error) {
	if strings.TrimSpace(platform) == "" {
		return nil, errors.New("缺少音乐平台")
	}
	if strings.TrimSpace(action) == "" {
		return nil, errors.New("缺少音源动作")
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	m.ctx = ctx
	instance, err := m.instanceLocked(scriptID, script)
	if err != nil {
		return nil, err
	}
	if _, err := lxCallInit(instance); err != nil {
		return nil, err
	}
	info := any(map[string]any{})
	if len(rawInfo) > 0 {
		if err := json.Unmarshal(rawInfo, &info); err != nil {
			return nil, errors.New("音源请求参数无效")
		}
	}
	fnValue := instance.exports.Get("__lxRequest")
	fn, ok := goja.AssertFunction(fnValue)
	if !ok {
		return nil, errors.New("音源脚本未提供请求处理器")
	}
	value, err := fn(
		goja.Undefined(),
		instance.vm.ToValue(platform),
		instance.vm.ToValue(action),
		instance.vm.ToValue(info),
	)
	if err != nil {
		return nil, err
	}
	value, err = lxResolve(instance.vm, value)
	if err != nil {
		return nil, err
	}
	if value == nil || goja.IsUndefined(value) || goja.IsNull(value) {
		return nil, nil
	}
	return value.Export(), nil
}

func lxCallInit(instance *lxMusicInstance) (goja.Value, error) {
	fnValue := instance.exports.Get("__lxInit")
	fn, ok := goja.AssertFunction(fnValue)
	if !ok {
		return nil, errors.New("音源脚本未提供初始化函数")
	}
	value, err := fn(goja.Undefined())
	if err != nil {
		return nil, err
	}
	return lxResolve(instance.vm, value)
}

func lxResolve(vm *goja.Runtime, value goja.Value) (goja.Value, error) {
	if value == nil {
		return goja.Undefined(), nil
	}
	if promise, ok := value.Export().(*goja.Promise); ok {
		switch promise.State() {
		case goja.PromiseStateFulfilled:
			return promise.Result(), nil
		case goja.PromiseStateRejected:
			reason := promise.Result()
			if reason != nil && !goja.IsUndefined(reason) && !goja.IsNull(reason) {
				return nil, errors.New(reason.String())
			}
			return nil, errors.New("音源脚本执行失败")
		default:
			return nil, errors.New("音源脚本的异步操作没有完成")
		}
	}
	return value, nil
}

func (m *lxMusicEngine) instanceLocked(scriptID, script string) (*lxMusicInstance, error) {
	script = strings.TrimSpace(script)
	if script == "" {
		return nil, errors.New("音源脚本为空")
	}
	digest := sha256.Sum256([]byte(script))
	hash := hex.EncodeToString(digest[:])
	key := strings.TrimSpace(scriptID)
	if key == "" {
		key = "lx_" + hash[:16]
	}
	if existing := m.sources[key]; existing != nil && existing.hash == hash &&
		time.Since(existing.createdAt) < lxMusicCacheTTL {
		return existing, nil
	}
	instance, err := m.buildInstance(key, hash, script)
	if err != nil {
		return nil, err
	}
	m.sources[key] = instance
	if len(m.sources) > lxMusicCacheLimit {
		var oldestKey string
		var oldest time.Time
		for name, item := range m.sources {
			if name == key {
				continue
			}
			if oldestKey == "" || item.createdAt.Before(oldest) {
				oldestKey = name
				oldest = item.createdAt
			}
		}
		if oldestKey != "" {
			delete(m.sources, oldestKey)
		}
	}
	return instance, nil
}

func (m *lxMusicEngine) buildInstance(sourceID, hash, script string) (*lxMusicInstance, error) {
	vm := goja.New()
	_ = installRuntimeGlobals(vm)
	_ = installByteArrayHelpers(vm)
	info := map[string]any{}
	for key, value := range lxScriptHeader(script) {
		info[key] = value
	}
	info["id"] = sourceID
	info["rawScript"] = script
	host := vm.NewObject()
	if err := lxInstallHost(vm, host, m, info); err != nil {
		return nil, err
	}
	if err := vm.Set("host", host); err != nil {
		return nil, err
	}
	if _, err := vm.RunProgram(lxMusicShimProgram); err != nil {
		return nil, err
	}
	if _, err := vm.RunString(script); err != nil {
		return nil, err
	}
	exported := vm.Get("__lxExports")
	if exported == nil || goja.IsUndefined(exported) || goja.IsNull(exported) {
		return nil, errors.New("音源脚本没有初始化落雪环境")
	}
	instance := &lxMusicInstance{
		scriptID:  sourceID,
		hash:      hash,
		vm:        vm,
		exports:   exported.ToObject(vm),
		info:      info,
		createdAt: time.Now(),
	}
	return instance, nil
}

func lxInstallHost(
	vm *goja.Runtime,
	host *goja.Object,
	engine *lxMusicEngine,
	info map[string]any,
) error {
	set := func(name string, value any) error { return host.Set(name, value) }
	bytesArg := func(value goja.Value) []byte { return lxBytesOf(vm, value) }
	if err := set("utf8Encode", func(text string) goja.Value {
		return lxBytesValue(vm, []byte(text))
	}); err != nil {
		return err
	}
	if err := set("utf8Decode", func(value goja.Value) string {
		return strings.ToValidUTF8(string(bytesArg(value)), "\uFFFD")
	}); err != nil {
		return err
	}
	if err := set("base64Encode", func(value goja.Value) string {
		return base64.StdEncoding.EncodeToString(bytesArg(value))
	}); err != nil {
		return err
	}
	if err := set("base64Decode", func(text string) (goja.Value, error) {
		data, err := base64.StdEncoding.DecodeString(strings.TrimSpace(text))
		if err != nil {
			return goja.Undefined(), errors.New("base64 内容无效")
		}
		return lxBytesValue(vm, data), nil
	}); err != nil {
		return err
	}
	if err := set("hexEncode", func(value goja.Value) string {
		return hex.EncodeToString(bytesArg(value))
	}); err != nil {
		return err
	}
	if err := set("hexDecode", func(text string) (goja.Value, error) {
		data, err := hex.DecodeString(strings.TrimSpace(text))
		if err != nil {
			return goja.Undefined(), errors.New("十六进制内容无效")
		}
		return lxBytesValue(vm, data), nil
	}); err != nil {
		return err
	}
	if err := set("resolveUrl", func(base, ref string) (string, error) {
		baseURL, err := url.Parse(base)
		if err != nil {
			return "", errors.New("地址无效")
		}
		refURL, err := url.Parse(ref)
		if err != nil {
			return "", errors.New("地址无效")
		}
		return baseURL.ResolveReference(refURL).String(), nil
	}); err != nil {
		return err
	}
	if err := set("parseUrl", func(href string) (map[string]any, error) {
		parsed, err := url.Parse(href)
		if err != nil {
			return nil, errors.New("地址无效")
		}
		return map[string]any{
			"href":     parsed.String(),
			"scheme":   parsed.Scheme,
			"host":     parsed.Host,
			"hostname": parsed.Hostname(),
			"port":     parsed.Port(),
			"path":     parsed.Path,
			"query":    parsed.RawQuery,
			"fragment": parsed.Fragment,
		}, nil
	}); err != nil {
		return err
	}
	if err := set("__lxLog", func(call goja.FunctionCall) goja.Value {
		return goja.Undefined()
	}); err != nil {
		return err
	}
	if err := set("__lxScriptInfo", vm.ToValue(info)); err != nil {
		return err
	}
	if err := set("__lxSetTimer", func(call goja.FunctionCall) goja.Value {
		if len(call.Arguments) < 3 {
			return vm.ToValue(0)
		}
		callback := call.Arguments[2]
		if fn, ok := goja.AssertFunction(callback); ok {
			_, _ = fn(goja.Undefined())
		}
		engine.timers++
		return vm.ToValue(engine.timers)
	}); err != nil {
		return err
	}
	if err := set("__lxClearTimer", func(call goja.FunctionCall) goja.Value {
		return goja.Undefined()
	}); err != nil {
		return err
	}
	if err := set("__lxFetch", func(call goja.FunctionCall) goja.Value {
		if len(call.Arguments) < 2 {
			panic(vm.NewGoError(errors.New("网络请求参数无效")))
		}
		value, err := engine.fetch(vm, call.Arguments[0], call.Arguments[1])
		if err != nil {
			panic(vm.NewGoError(err))
		}
		return value
	}); err != nil {
		return err
	}
	if err := set("__lxMd5", func(value goja.Value) string {
		sum := md5.Sum(bytesArg(value))
		return hex.EncodeToString(sum[:])
	}); err != nil {
		return err
	}
	if err := set("__lxRandomBytes", func(size int) (goja.Value, error) {
		if size < 0 {
			size = 0
		}
		if size > 4096 {
			size = 4096
		}
		data := make([]byte, size)
		if _, err := rand.Read(data); err != nil {
			return goja.Undefined(), err
		}
		return lxBytesValue(vm, data), nil
	}); err != nil {
		return err
	}
	if err := set("__lxAesEncrypt", func(
		data goja.Value, mode string, key goja.Value, iv goja.Value,
	) (goja.Value, error) {
		result, err := lxAesEncrypt(bytesArg(data), mode, bytesArg(key), bytesArg(iv))
		if err != nil {
			return goja.Undefined(), err
		}
		return lxBytesValue(vm, result), nil
	}); err != nil {
		return err
	}
	if err := set("__lxRsaEncrypt", func(data goja.Value, key string) (goja.Value, error) {
		result, err := lxRSAEncrypt(bytesArg(data), key)
		if err != nil {
			return goja.Undefined(), err
		}
		return lxBytesValue(vm, result), nil
	}); err != nil {
		return err
	}
	return nil
}

func (m *lxMusicEngine) fetch(vm *goja.Runtime, request, callback goja.Value) (goja.Value, error) {
	result := vm.NewObject()
	_ = result.Set("status", 0)
	_ = result.Set("statusMessage", "")
	_ = result.Set("headers", map[string]string{})
	_ = result.Set("body", lxBytesValue(vm, nil))
	if request == nil || goja.IsUndefined(request) || goja.IsNull(request) {
		_ = result.Set("error", "网络请求参数无效")
		return lxCallFetchCallback(vm, callback, result)
	}
	object := request.ToObject(vm)
	address := strings.TrimSpace(object.Get("url").String())
	if address == "" {
		_ = result.Set("error", "网络请求地址为空")
		return lxCallFetchCallback(vm, callback, result)
	}
	method := strings.ToUpper(strings.TrimSpace(object.Get("method").String()))
	if method == "" {
		method = http.MethodGet
	}
	headers := map[string]string{}
	if rawHeaders := object.Get("headers"); rawHeaders != nil &&
		!goja.IsNull(rawHeaders) && !goja.IsUndefined(rawHeaders) {
		if values, ok := rawHeaders.Export().(map[string]any); ok {
			for key, value := range values {
				headers[key] = fmt.Sprint(value)
			}
		} else if values, ok := rawHeaders.Export().(map[string]string); ok {
			for key, value := range values {
				headers[key] = value
			}
		}
	}
	var body []byte
	if rawBody := object.Get("body"); rawBody != nil &&
		!goja.IsNull(rawBody) && !goja.IsUndefined(rawBody) {
		body = lxBytesOf(vm, rawBody)
	}
	timeout := time.Duration(object.Get("timeoutMs").ToInteger()) * time.Millisecond
	if timeout < time.Second {
		timeout = 15 * time.Second
	}
	if timeout > lxMusicFetchTime {
		timeout = lxMusicFetchTime
	}
	ctx := m.ctx
	if ctx == nil {
		ctx = context.Background()
	}
	ctx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	var reader io.Reader
	if len(body) > 0 {
		reader = bytes.NewReader(body)
	}
	req, err := http.NewRequestWithContext(ctx, method, address, reader)
	if err != nil {
		_ = result.Set("error", "网络请求地址无效")
		return lxCallFetchCallback(vm, callback, result)
	}
	for key, value := range headers {
		req.Header.Set(key, value)
	}
	if req.Header.Get("User-Agent") == "" {
		req.Header.Set("User-Agent", "Mozilla/5.0 (Windows NT 10.0; WOW64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/69.0.3497.100 Safari/537.36")
	}
	if req.Header.Get("Accept") == "" {
		req.Header.Set("Accept", "application/json")
	}
	client := http.DefaultClient
	if m.owner != nil && m.owner.downloader != nil && m.owner.downloader.client != nil {
		client = m.owner.downloader.client
	}
	response, err := client.Do(req)
	if err != nil {
		_ = result.Set("error", err.Error())
		return lxCallFetchCallback(vm, callback, result)
	}
	defer response.Body.Close()
	data, err := io.ReadAll(io.LimitReader(response.Body, lxMusicFetchBytes+1))
	if err != nil {
		_ = result.Set("error", err.Error())
		return lxCallFetchCallback(vm, callback, result)
	}
	if len(data) > lxMusicFetchBytes {
		_ = result.Set("error", "网络响应过大")
		return lxCallFetchCallback(vm, callback, result)
	}
	responseHeaders := map[string]string{}
	for key, values := range response.Header {
		responseHeaders[strings.ToLower(key)] = strings.Join(values, ", ")
	}
	_ = result.Set("status", response.StatusCode)
	_ = result.Set("statusMessage", response.Status)
	_ = result.Set("headers", responseHeaders)
	_ = result.Set("body", lxBytesValue(vm, data))
	return lxCallFetchCallback(vm, callback, result)
}

func lxCallFetchCallback(vm *goja.Runtime, callback goja.Value, result *goja.Object) (goja.Value, error) {
	fn, ok := goja.AssertFunction(callback)
	if !ok {
		return goja.Undefined(), nil
	}
	if _, err := fn(goja.Undefined(), result); err != nil {
		return goja.Undefined(), err
	}
	return goja.Undefined(), nil
}

func lxScriptHeader(script string) map[string]string {
	text := strings.TrimLeftFunc(strings.TrimPrefix(script, "\uFEFF"), unicode.IsSpace)
	start := strings.Index(text, "/*")
	if start < 0 {
		return map[string]string{}
	}
	end := strings.Index(text[start+2:], "*/")
	if end < 0 {
		return map[string]string{}
	}
	block := text[start+2 : start+2+end]
	values := map[string]string{}
	for _, line := range strings.Split(block, "\n") {
		line = strings.TrimSpace(strings.TrimLeft(line, "*# \t\r"))
		if !strings.HasPrefix(line, "@") {
			continue
		}
		parts := strings.Fields(line)
		if len(parts) < 2 {
			continue
		}
		key := strings.ToLower(strings.TrimPrefix(parts[0], "@"))
		value := strings.TrimSpace(strings.TrimPrefix(line, parts[0]))
		if key != "" && value != "" {
			values[key] = value
		}
	}
	return values
}

func lxBytesOf(vm *goja.Runtime, value goja.Value) []byte {
	if value == nil || goja.IsNull(value) || goja.IsUndefined(value) {
		return nil
	}
	if text, ok := value.Export().(string); ok {
		return []byte(text)
	}
	var data []byte
	if err := vm.ExportTo(value, &data); err == nil {
		return append([]byte(nil), data...)
	}
	if object, ok := value.(*goja.Object); ok {
		length := int(object.Get("length").ToInteger())
		if length > 0 && length <= lxMusicFetchBytes {
			out := make([]byte, length)
			for index := range out {
				out[index] = byte(object.Get(strconv.Itoa(index)).ToInteger())
			}
			return out
		}
	}
	return []byte(value.String())
}

func lxBytesValue(vm *goja.Runtime, data []byte) goja.Value {
	value, err := vm.New(vm.Get("Uint8Array"), vm.ToValue(vm.NewArrayBuffer(data)))
	if err != nil {
		panic(err)
	}
	return value
}

func lxAesEncrypt(data []byte, mode string, key, iv []byte) ([]byte, error) {
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, errors.New("AES 密钥长度无效")
	}
	lower := strings.ToLower(mode)
	if strings.Contains(lower, "ecb") {
		// 官方落雪移动端用 AES/ECB/NoPadding，脚本自己补块；这里不能擅自补
		// PKCS#7，否则密文与官方宿主、源站解密的预期不一致。
		if len(data)%block.BlockSize() != 0 {
			return nil, errors.New("AES ECB 数据长度必须是块大小的整数倍")
		}
		out := append([]byte(nil), data...)
		for offset := 0; offset < len(out); offset += block.BlockSize() {
			block.Encrypt(out[offset:offset+block.BlockSize()], out[offset:offset+block.BlockSize()])
		}
		return out, nil
	}
	padded := modulePadPKCS7(data, block.BlockSize())
	if len(iv) != block.BlockSize() {
		return nil, errors.New("AES 向量长度无效")
	}
	out := append([]byte(nil), padded...)
	cipher.NewCBCEncrypter(block, iv).CryptBlocks(out, out)
	return out, nil
}

func lxRSAEncrypt(data []byte, keyText string) ([]byte, error) {
	trimmed := strings.TrimSpace(keyText)
	if trimmed == "" {
		return nil, errors.New("RSA 公钥为空")
	}
	if block, _ := pem.Decode([]byte(trimmed)); block != nil {
		if public, err := x509.ParsePKIXPublicKey(block.Bytes); err == nil {
			if rsaKey, ok := public.(*rsa.PublicKey); ok {
				return lxRSAEncryptRaw(rsaKey, data)
			}
		}
		if rsaKey, err := x509.ParsePKCS1PublicKey(block.Bytes); err == nil {
			return lxRSAEncryptRaw(rsaKey, data)
		}
		return nil, errors.New("RSA 公钥格式无效")
	}
	der, err := base64.StdEncoding.DecodeString(trimmed)
	if err != nil {
		der = []byte(trimmed)
	}
	if public, err := x509.ParsePKIXPublicKey(der); err == nil {
		if rsaKey, ok := public.(*rsa.PublicKey); ok {
			return lxRSAEncryptRaw(rsaKey, data)
		}
	}
	if rsaKey, err := x509.ParsePKCS1PublicKey(der); err == nil {
		return lxRSAEncryptRaw(rsaKey, data)
	}
	return nil, errors.New("RSA 公钥格式无效")
}

// 官方移动端 preload 使用的是 RSA/ECB/NoPadding：脚本传入的数据可能已经
// 按模长补齐。这里按同样的裸 RSA 方式加密，短数据左侧补 0，避免 PKCS#1 v1.5
// 填充导致与落雪宿主产生完全不同的密文。
func lxRSAEncryptRaw(public *rsa.PublicKey, data []byte) ([]byte, error) {
	if public == nil || public.N == nil {
		return nil, errors.New("RSA 公钥格式无效")
	}
	size := (public.N.BitLen() + 7) / 8
	if len(data) > size {
		return nil, errors.New("RSA 明文过长")
	}
	block := make([]byte, size)
	copy(block[size-len(data):], data)
	encrypted := new(big.Int).Exp(
		new(big.Int).SetBytes(block),
		big.NewInt(int64(public.E)),
		public.N,
	).Bytes()
	out := make([]byte, size)
	copy(out[size-len(encrypted):], encrypted)
	return out, nil
}
