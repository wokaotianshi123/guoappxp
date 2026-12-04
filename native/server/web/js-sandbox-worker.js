'use strict';

// JS 沙箱 Worker（本地服务版）。
//
// 浏览器本身就是 JS 引擎，脚本直接在 Worker 里跑，主线程只负责三件事：
// 把 fetch 转给服务端代发、把保存下来的游客设备号传进来、把脚本抛的错显示出来。
// 与 Flutter 端 catpaw_js_runtime.dart 的 shim 保持同一套语义：
//   - fetch 返回 {status, ok, headers, text(), json()}；
//   - 脚本抛错时把 message / code 原样带回；
//   - html.parse 提供 find/text/attr 三个最小能力。

var spider = null;
var fetchSeq = 0;
var fetchWaiters = new Map();
var evalSeq = 0;

var DEVICE_KEY = 'duoapp:jsSandbox:device';

// ---------------------------------------------------------------- HGhub（HPP 1.0）

// 与 App 端 HppSandboxAdapter 同一套判据：行首 `export default`
// （`function (hg)` 与 `hg =>` 两种工厂写法都算）或行首 `export const meta`。
// 普通 CatPaw 脚本（含内置红果源）没有行首 export，[adaptScript] 原样返回。
var HPP_DEFAULT_EXPORT_HEAD = /(^|[\r\n])[ \t]*export\s+default\b/;
var HPP_META_EXPORT = /(^|[\r\n])[ \t]*export\s+const\s+meta\b/;
var HPP_DEFAULT_EXPORT = /(^|[\r\n])[ \t]*export\s+default\s+/g;
var HPP_NAMED_EXPORT = /(^|[\r\n])[ \t]*export\s+(?=(?:const|let|var|function|class|async)\b)/g;
var HPP_PRELUDE_URL = '/web/hpp-prelude.js';
var hppPreludeLoaded = false;

// ---------------------------------------------------------------- HGhubX（hg.json）

// 与 App 端 HgxSourcePackage 落盘格式一致：包本体在下面两个注释标记之间。
// 适配层和 App 共用同一份 assets/sources/hgx_prelude.js（web 下是副本）。
var HGX_JSON_START = '/*HGX-JSON-START*/';
var HGX_JSON_END = '/*HGX-JSON-END*/';
var HGX_PRELUDE_URL = '/web/hgx-prelude.js';
var hgxPreludeLoaded = false;

function looksLikeHgx(script) {
  return script.indexOf(HGX_JSON_START) >= 0 && script.indexOf('var __hgxMeta') >= 0;
}

function hgxPackageOf(script) {
  var start = script.indexOf(HGX_JSON_START);
  var end = script.indexOf(HGX_JSON_END);
  if (start < 0 || end <= start) return null;
  try {
    var pkg = JSON.parse(script.slice(start + HGX_JSON_START.length, end));
    if (!pkg || typeof pkg !== 'object') return null;
    if (!pkg.manifest || typeof pkg.manifest !== 'object') return null;
    if (typeof pkg.code !== 'string' || !pkg.code.trim()) return null;
    return pkg;
  } catch (error) {
    return null;
  }
}

function ensureHgxPrelude() {
  if (hgxPreludeLoaded) return;
  importScripts(HGX_PRELUDE_URL);
  if (typeof __hgxMount !== 'function' || typeof __hgxCreateHost !== 'function') {
    throw new Error('HGhubX 适配层没有加载成功');
  }
  hgxPreludeLoaded = true;
}

/// 每次装载换一颗种子：插件拿它做握手随机数，避免多台设备拿到同一串。
function hgxEntropy() {
  try {
    var bytes = new Uint8Array(32);
    crypto.getRandomValues(bytes);
    var text = '';
    for (var i = 0; i < bytes.length; i++) text += String.fromCharCode(bytes[i]);
    return btoa(text).replace(/=+$/, '');
  } catch (error) {
    return String(Math.random()).slice(2) + String(Date.now());
  }
}

var HGX_TRANSFORM_URL = '/web/hgx-async-transform.js';
var hgxTransformLoaded = false;

function ensureHgxTransform() {
  if (hgxTransformLoaded) return;
  importScripts(HGX_TRANSFORM_URL);
  if (typeof __hgxApplyAsyncTransform !== 'function') {
    throw new Error('HGhubX 异步改写器没有加载成功');
  }
  hgxTransformLoaded = true;
}

/// 插件是同步写法（`const resp = host.fetch(...); resp.headers[...]`），
/// 而适配层的 `hostFetch` 是 async。不改写就直接跑，`resp` 是个 Promise，
/// 插件的每一处 `resp.status` / `resp.headers` 都读到 undefined——报错是
/// `Cannot read properties of undefined (reading 'x-hg-public-json')`。
/// 这里用与 App 端 Dart 版逐条对应的改写器，把会发请求的函数改成 async
/// 并在调用点补 await。改写结果按源码缓存，同一源反复装载不重复算。
var hgxRewriteCache = { key: null, value: '' };

function hgxRewrite(code) {
  if (hgxRewriteCache.key === code) return hgxRewriteCache.value;
  ensureHgxTransform();
  var rewritten;
  try {
    rewritten = __hgxApplyAsyncTransform(code);
  } catch (error) {
    throw new Error('这个 HGhubX 源包无法转换：' + __hgxTransformErrorText(error));
  }
  hgxRewriteCache.key = code;
  hgxRewriteCache.value = rewritten;
  return rewritten;
}

/// HGhubX 是 CommonJS 插件：装好 host、改写后执行源码、把 module.exports
/// 挂成 spider。`__hgxMount` 自己会把 async 方法的 Promise 兑现，同步也认。
function adaptHgxScript(pkg) {
  ensureHgxPrelude();
  var manifestJson = JSON.stringify(pkg.manifest);
  return [
    'globalThis.__hgxEntropy = ' + JSON.stringify(hgxEntropy()) + ';',
    'var __hgxBootHost = __hgxCreateHost(' + manifestJson + ');',
    'var __hgxBootModule = { exports: {} };',
    '(function (module, exports, host) {',
    hgxRewrite(pkg.code),
    '})(__hgxBootModule, __hgxBootModule.exports, __hgxBootHost);',
    'var __hgxBootSource = (__hgxBootModule.exports && Object.keys(__hgxBootModule.exports).length)',
    '  ? __hgxBootModule.exports',
    '  : (globalThis.source || __hgxBootModule.exports);',
    'globalThis.spider = __hgxMount(' + manifestJson + ', __hgxBootSource);',
  ].join('\n');
}

function looksLikeHpp(script) {
  return HPP_DEFAULT_EXPORT_HEAD.test(script) || HPP_META_EXPORT.test(script);
}

/// 去掉 ES Module 导出语法：`export default` 落到 `__hppFactory`。
function stripModuleSyntax(script) {
  return script
    .replace(HPP_DEFAULT_EXPORT, function (match, head) {
      return head + 'var __hppFactory = ';
    })
    .replace(HPP_NAMED_EXPORT, function (match, head) {
      return head;
    });
}

/// 把适配层装进 Worker 全局作用域。它只补浏览器全局（Worker 里本来就有
/// URL / atob / 定时器，取自原生）并实现 hg.* 宿主 API，插件源码一字不改。
function ensureHppPrelude() {
  if (hppPreludeLoaded) return;
  importScripts(HPP_PRELUDE_URL);
  hppPreludeLoaded = true;
}

/// HPP 插件改写成一整段可 `new Function` 求值的源码：导出语法还原成变量，
/// 末尾把适配好的 spider 挂到全局，交给 [boot] 的返回语句取。
function adaptScript(script) {
  if (!looksLikeHpp(script)) return script;
  ensureHppPrelude();
  if (typeof __hppMount !== 'function') {
    throw new Error('HGhub 适配层没有加载成功');
  }
  return (
    stripModuleSyntax(script) +
    '\n;if (typeof __hppFactory !== "function") {' +
    ' throw new Error("HGhub 插件缺少 export default 能力工厂"); }' +
    '\n;globalThis.spider = __hppMount(' +
    'typeof meta === "undefined" ? null : meta, __hppFactory);'
  );
}

self.onmessage = function (event) {
  var data = event.data || {};
  switch (data.type) {
    case 'init':
      boot(data.script || '', data.device || '');
      break;
    case 'call':
      invoke(data.id, data.method || '', data.args || []);
      break;
    case 'fetchResult':
      settleFetch(data);
      break;
  }
};

function post(message) {
  self.postMessage(message);
}

function bootFail(message) {
  post({ type: 'ready', ok: false, error: message });
}

function boot(script, device) {
  try {
    installConsole();
    installHtml();
    installFetch();
    installDevice(device);
    if (!script.trim()) {
      bootFail('脚本内容为空');
      return;
    }
    // 用 Function 包一层：脚本里的 const / var 留在函数作用域，
    // 不会和本文件自己的变量撞名，也能拿到闭包里的 spider。
    // HGhubX 源包先还原成 CommonJS 插件并挂上 spider，HPP 插件就地改写成
    // CatPaw spider，普通脚本原样进入。
    var source;
    if (looksLikeHgx(script)) {
      var pkg = hgxPackageOf(script);
      if (!pkg) throw new Error('这个 HGhubX 源包已损坏，请重新导入 hg.json');
      source = adaptHgxScript(pkg);
    } else {
      source = adaptScript(script);
    }
    var factory = new Function(
      source +
        '\n;return (typeof spider !== "undefined" && spider) || ' +
        '(typeof module !== "undefined" && module.exports) || null;',
    );
    spider = factory();
    if (!spider || typeof spider !== 'object') {
      bootFail('脚本没有导出 spider 对象');
      return;
    }
    post({
      type: 'ready',
      ok: true,
      meta: safeMeta(spider.meta),
    });
  } catch (error) {
    bootFail(error && error.message ? error.message : String(error));
  }
}

function safeMeta(meta) {
  if (!meta || typeof meta !== 'object') return {};
  return {
    id: meta.id ? String(meta.id) : '',
    name: meta.name ? String(meta.name) : '',
    version: meta.version ? String(meta.version) : '',
    description: meta.description ? String(meta.description) : '',
    author: meta.author ? String(meta.author) : '',
    features: Array.isArray(meta.features) ? meta.features.map(String) : [],
  };
}

/// 统一调用入口。返回值必须能结构化克隆：脚本里带函数 / Map 的对象由
/// 主线程按需再取，这里先 JSON 化一次，保证跨线程不会抛 DataCloneError。
function invoke(id, method, args) {
  if (!spider) {
    post({ type: 'result', id: id, ok: false, error: '脚本尚未加载', code: 'NOT_READY' });
    return;
  }
  var target = spider[method];
  if (typeof target !== 'function') {
    post({
      type: 'result',
      id: id,
      ok: false,
      error: '当前脚本没有实现 ' + method,
      code: 'MISSING_METHOD',
    });
    return;
  }
  Promise.resolve()
    .then(function () {
      return target.apply(spider, args);
    })
    .then(function (value) {
      post({ type: 'result', id: id, ok: true, value: cloneable(value) });
    })
    .catch(function (error) {
      post({
        type: 'result',
        id: id,
        ok: false,
        error: error && error.message ? String(error.message) : String(error),
        code: error && error.code ? String(error.code) : 'JS_EXECUTION',
      });
    });
}

/// JSON 往返一次，去掉 goja/引擎之间的差异对象（Map、函数、undefined）。
function cloneable(value) {
  if (value === undefined || value === null) return null;
  try {
    return JSON.parse(JSON.stringify(value));
  } catch (error) {
    return null;
  }
}

function installConsole() {
  var noop = function () {};
  self.console = { log: noop, warn: noop, error: noop, info: noop, debug: noop };
}

function installDevice(device) {
  self.__native_save_device = function (json) {
    if (!json || typeof json !== 'string') return;
    try {
      self.localStorage && self.localStorage.setItem(DEVICE_KEY, json);
    } catch (error) {
      // Worker 里没有 localStorage，交给主线程存。
    }
    post({ type: 'device', json: json });
  };
  if (device) {
    try {
      globalThis.__hongguoCachedDevice = JSON.parse(device);
    } catch (error) {
      // 存下来的设备号损坏就当没有，脚本会重新注册。
    }
  }
}

// ---------------------------------------------------------------- fetch

function installFetch() {
  self.fetch = function (url, options) {
    var opts = options || {};
    var id = ++fetchSeq;
    var body = opts.body;
    if (body && typeof body !== 'string') {
      try {
        body = JSON.stringify(body);
      } catch (error) {
        body = '';
      }
    }
    return new Promise(function (resolve, reject) {
      fetchWaiters.set(id, { resolve: resolve, reject: reject });
      post({
        type: 'fetch',
        id: id,
        url: String(url),
        method: (opts.method || 'GET').toUpperCase(),
        headers: opts.headers || {},
        body: body || '',
        timeoutMs: opts.timeoutMs || 15000,
      });
    });
  };
}

function settleFetch(data) {
  var waiter = fetchWaiters.get(data.id);
  if (!waiter) return;
  fetchWaiters.delete(data.id);
  var status = typeof data.status === 'number' ? data.status : 0;
  var body = data.body == null ? '' : String(data.body);
  if (!status && data.error) {
    var failure = new Error(data.errorDetail || '网络请求失败');
    failure.code = data.error;
    waiter.reject(failure);
    return;
  }
  // 服务端把响应头原样带回（Go 侧是 Content-Type 这种规范大小写），
  // 但脚本普遍按 fetch 的习惯读小写键或 headers.get('content-type')。
  // 这里统一转成小写，并补一个 Headers 风格的 get，避免红果这类脚本
  // 因为读不到 content-type 把可用片源判成 MEDIA_TYPE_INVALID。
  var rawHeaders = data.headers || {};
  var headers = {};
  Object.keys(rawHeaders).forEach(function (key) {
    headers[String(key).toLowerCase()] = rawHeaders[key] == null ? '' : String(rawHeaders[key]);
  });
  Object.defineProperty(headers, 'get', {
    value: function (name) {
      var key = String(name == null ? '' : name).toLowerCase();
      return Object.prototype.hasOwnProperty.call(headers, key) ? headers[key] : null;
    },
    enumerable: false,
  });
  waiter.resolve({
    status: status,
    ok: status >= 200 && status < 300,
    headers: headers,
    body: body,
    text: function () {
      return Promise.resolve(body);
    },
    json: function () {
      try {
        return Promise.resolve(JSON.parse(body));
      } catch (error) {
        return Promise.resolve({});
      }
    },
  });
}

// ---------------------------------------------------------------- html

/// 最小 HTML 解析器：只实现脚本常用的 find / text / attr。
/// 与 Dart 端注入的 html shim 同一套选择器子集（tag、.class、#id、后代）。
function installHtml() {
  var voidTags = {
    area: 1, base: 1, br: 1, col: 1, embed: 1, hr: 1, img: 1,
    input: 1, link: 1, meta: 1, param: 1, source: 1, track: 1, wbr: 1,
  };

  function Node(tag, attrs) {
    this.tag = (tag || '').toLowerCase();
    this.attrs = attrs || {};
    this.children = [];
    this.texts = [];
  }

  Node.prototype.text = function () {
    var parts = [];
    (function collect(node) {
      for (var i = 0; i < node.texts.length; i++) {
        if (node.texts[i]) parts.push(node.texts[i]);
      }
      for (var j = 0; j < node.children.length; j++) collect(node.children[j]);
    })(this);
    return parts.join(' ').replace(/\s+/g, ' ').trim();
  };

  Node.prototype.attr = function (name) {
    return name ? this.attrs[String(name).toLowerCase()] || '' : '';
  };

  function parseAttrs(raw) {
    var attrs = {};
    if (!raw) return attrs;
    var pattern = /([a-zA-Z0-9_\-:]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+)))?/g;
    var match;
    while ((match = pattern.exec(raw)) !== null) {
      var value = match[2] !== undefined ? match[2] : match[3] !== undefined ? match[3] : match[4] !== undefined ? match[4] : '';
      attrs[match[1].toLowerCase()] = value;
    }
    return attrs;
  }

  function matchSingle(node, selector) {
    if (!selector || !node.tag) return false;
    if (selector === '*') return true;
    var id = selector.indexOf('#');
    var dot = selector.indexOf('.');
    if (id === 0) return (node.attrs.id || '') === selector.slice(1);
    if (dot === 0) return String(node.attrs.class || '').split(/\s+/).indexOf(selector.slice(1)) !== -1;
    var tag = selector;
    var cls = '';
    if (dot > 0) {
      tag = selector.slice(0, dot);
      cls = selector.slice(dot + 1);
    }
    var idValue = '';
    if (id > 0) {
      tag = selector.slice(0, id);
      idValue = selector.slice(id + 1);
    }
    if (node.tag !== tag.toLowerCase()) return false;
    if (idValue && (node.attrs.id || '') !== idValue) return false;
    if (cls && String(node.attrs.class || '').split(/\s+/).indexOf(cls) === -1) return false;
    return true;
  }

  function findIn(roots, selector) {
    if (!selector) return wrap([]);
    var current = roots.slice();
    selector.trim().split(/\s+/).forEach(function (part) {
      var next = [];
      current.forEach(function (root) {
        (function walk(node, isRoot) {
          if (!isRoot && matchSingle(node, part) && next.indexOf(node) === -1) next.push(node);
          node.children.forEach(function (child) {
            walk(child, false);
          });
        })(root, true);
      });
      current = next;
    });
    return wrap(current);
  }

  function wrap(nodes) {
    return {
      length: nodes.length,
      text: function () {
        return nodes
          .map(function (node) {
            return node.text();
          })
          .join(' ')
          .replace(/\s+/g, ' ')
          .trim();
      },
      attr: function (name) {
        return nodes.length ? nodes[0].attr(name) : '';
      },
      find: function (selector) {
        return findIn(nodes, selector);
      },
      eq: function (index) {
        return wrap(index >= 0 && index < nodes.length ? [nodes[index]] : []);
      },
      first: function () {
        return wrap(nodes.slice(0, 1));
      },
    };
  }

  function parse(html) {
    var root = new Node('root', {});
    var current = root;
    var clean = String(html || '')
      .replace(/<!--[\s\S]*?-->/g, '')
      .replace(/<script[\s\S]*?<\/script>/gi, '')
      .replace(/<style[\s\S]*?<\/style>/gi, '');
    var pattern = /<(\/)?([a-zA-Z0-9_\-]+)([^>]*)>|([^<]+)/g;
    var match;
    while ((match = pattern.exec(clean)) !== null) {
      var closing = !!match[1];
      var tag = match[2];
      var rawAttrs = match[3];
      var text = match[4];
      if (text) {
        var trimmed = text.trim();
        if (trimmed) current.texts.push(trimmed);
        continue;
      }
      if (!tag) continue;
      var lower = tag.toLowerCase();
      if (closing) {
        var cursor = current;
        while (cursor && cursor !== root && cursor.tag !== lower) {
          cursor = cursor.parent;
        }
        if (cursor && cursor !== root) current = cursor.parent || root;
        continue;
      }
      var node = new Node(lower, parseAttrs(rawAttrs));
      node.parent = current;
      current.children.push(node);
      if (!voidTags[lower] && !(rawAttrs && rawAttrs.trim().slice(-1) === '/')) {
        current = node;
      }
    }
    return wrap([root]);
  }

  self.html = { parse: parse };
}
