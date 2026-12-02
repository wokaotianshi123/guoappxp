  // ---------------------------------------------------------------- 沙箱缺失的浏览器全局
  //
  // JavascriptCore / QuickJS 只提供 ECMAScript 内建对象，插件里常用的 URL、
  // URLSearchParams、atob/btoa、setTimeout 都不存在（26 个插件直接用 `new URL`）。
  // 这里在**外层作用域**声明，插件源码因此能像在浏览器里一样直接引用。
  //
  // 写法统一为 `var X = 原生 || 垫片`：不能写 `if (!X) { var X = … }`，
  // 因为 var 会提升，条件不成立时反而把原生值盖成 undefined。

  var __hppUrlShim = (function () {
    function isArray(value) {
      return Object.prototype.toString.call(value) === '[object Array]';
    }

    function trim(text) {
      return String(text).replace(/^[\s\u0000-\u001f]+/, '').replace(/[\s\u0000-\u001f]+$/, '');
    }

    function encodePart(value) {
      return encodeURIComponent(String(value)).replace(/%20/g, '+');
    }

    function decodePart(value) {
      var text = String(value).replace(/\+/g, ' ');
      try {
        return decodeURIComponent(text);
      } catch (error) {
        return text;
      }
    }

    function Params(input) {
      this._list = [];
      this._onChange = null;
      if (input == null) return;
      if (input && input._list) {
        for (var i = 0; i < input._list.length; i++) this._list.push([input._list[i][0], input._list[i][1]]);
        return;
      }
      var text = String(input);
      if (text.charAt(0) === '?') text = text.slice(1);
      if (!text) return;
      var parts = text.split('&');
      for (var j = 0; j < parts.length; j++) {
        if (!parts[j]) continue;
        var index = parts[j].indexOf('=');
        var name = index < 0 ? parts[j] : parts[j].slice(0, index);
        var value = index < 0 ? '' : parts[j].slice(index + 1);
        this._list.push([decodePart(name), decodePart(value)]);
      }
    }

    Params.prototype._changed = function () {
      if (typeof this._onChange === 'function') this._onChange();
    };

    Params.prototype.append = function (name, value) {
      this._list.push([String(name), String(value)]);
      this._changed();
    };

    Params.prototype.delete = function (name) {
      var key = String(name);
      var kept = [];
      for (var i = 0; i < this._list.length; i++) {
        if (this._list[i][0] !== key) kept.push(this._list[i]);
      }
      this._list = kept;
      this._changed();
    };

    Params.prototype.get = function (name) {
      var key = String(name);
      for (var i = 0; i < this._list.length; i++) {
        if (this._list[i][0] === key) return this._list[i][1];
      }
      return null;
    };

    Params.prototype.getAll = function (name) {
      var key = String(name);
      var out = [];
      for (var i = 0; i < this._list.length; i++) {
        if (this._list[i][0] === key) out.push(this._list[i][1]);
      }
      return out;
    };

    Params.prototype.has = function (name) {
      return this.get(name) !== null;
    };

    Params.prototype.set = function (name, value) {
      var key = String(name);
      var text = String(value);
      var updated = false;
      var out = [];
      for (var i = 0; i < this._list.length; i++) {
        if (this._list[i][0] !== key) {
          out.push(this._list[i]);
        } else if (!updated) {
          out.push([key, text]);
          updated = true;
        }
      }
      if (!updated) out.push([key, text]);
      this._list = out;
      this._changed();
    };

    Params.prototype.sort = function () {
      this._list.sort(function (left, right) {
        return left[0] < right[0] ? -1 : left[0] > right[0] ? 1 : 0;
      });
      this._changed();
    };

    Params.prototype.forEach = function (callback, thisArg) {
      for (var i = 0; i < this._list.length; i++) {
        callback.call(thisArg, this._list[i][1], this._list[i][0], this);
      }
    };

    Params.prototype.keys = function () {
      var out = [];
      for (var i = 0; i < this._list.length; i++) out.push(this._list[i][0]);
      return out;
    };

    Params.prototype.values = function () {
      var out = [];
      for (var i = 0; i < this._list.length; i++) out.push(this._list[i][1]);
      return out;
    };

    Params.prototype.entries = function () {
      var out = [];
      for (var i = 0; i < this._list.length; i++) out.push([this._list[i][0], this._list[i][1]]);
      return out;
    };

    Params.prototype.toString = function () {
      var out = [];
      for (var i = 0; i < this._list.length; i++) {
        out.push(encodePart(this._list[i][0]) + '=' + encodePart(this._list[i][1]));
      }
      return out.join('&');
    };

    var ABSOLUTE = /^([a-zA-Z][a-zA-Z0-9+.\-]*):(?:\/\/([^\/?#]*))?([^?#]*)(?:\?([^#]*))?(?:#([\s\S]*))?$/;

    function normalizePath(path) {
      if (!path) return '';
      // RFC 3986 5.2.4 remove_dot_segments：保留空段（`//x//y` 不能压成 `/x/y`）。
      var input = path;
      var output = '';
      while (input.length) {
        if (input.slice(0, 3) === '../') {
          input = input.slice(3);
        } else if (input.slice(0, 2) === './') {
          input = input.slice(2);
        } else if (input.slice(0, 3) === '/./') {
          input = '/' + input.slice(3);
        } else if (input === '/.') {
          input = '/';
        } else if (input.slice(0, 4) === '/../') {
          input = '/' + input.slice(4);
          output = output.replace(/\/?[^\/]*$/, '');
        } else if (input === '/..') {
          input = '/';
          output = output.replace(/\/?[^\/]*$/, '');
        } else if (input === '.' || input === '..') {
          input = '';
        } else {
          var match = /^\/?[^\/]*/.exec(input);
          output += match[0];
          input = input.slice(match[0].length);
        }
      }
      return output;
    }

    function splitAuthority(authority, parts) {
      var text = authority || '';
      var at = text.lastIndexOf('@');
      if (at >= 0) {
        var userinfo = text.slice(0, at);
        text = text.slice(at + 1);
        var colon = userinfo.indexOf(':');
        parts.username = colon < 0 ? userinfo : userinfo.slice(0, colon);
        parts.password = colon < 0 ? '' : userinfo.slice(colon + 1);
      }
      if (text.charAt(0) === '[') {
        var close = text.indexOf(']');
        parts.hostname = (close < 0 ? text : text.slice(0, close + 1)).toLowerCase();
        var rest = close < 0 ? '' : text.slice(close + 1);
        parts.port = rest.charAt(0) === ':' ? rest.slice(1) : '';
        return;
      }
      var index = text.lastIndexOf(':');
      parts.hostname = (index < 0 ? text : text.slice(0, index)).toLowerCase();
      parts.port = index < 0 ? '' : text.slice(index + 1);
    }

    function parseAbsolute(text, parts) {
      var match = ABSOLUTE.exec(text);
      if (!match) return null;
      parts.protocol = String(match[1]).toLowerCase();
      parts.hasAuthority = match[2] != null;
      if (parts.hasAuthority) splitAuthority(match[2], parts);
      parts.pathname = normalizePath(match[3] || (parts.hasAuthority ? '/' : ''));
      parts.search = match[4] == null ? '' : '?' + match[4];
      parts.hash = match[5] == null ? '' : '#' + match[5];
      return parts;
    }

    // RFC 3986 5.3：把相对引用拼到基准地址上。
    function resolveReference(base, reference) {
      var out = {};
      if (reference === '') {
        // 空引用是「同一文档」：保留查询串，丢掉片段。
        var same = copy(base);
        same.hash = '';
        return same;
      }
      if (reference.charAt(0) === '#') {
        out = copy(base);
        out.hash = reference;
        return out;
      }
      var ref = parseReference(reference);
      if (ref.protocol) {
        out = ref;
        out.pathname = normalizePath(ref.pathname);
        return out;
      }
      out = copy(base);
      if (ref.hasAuthority) {
        out.hasAuthority = true;
        out.username = ref.username;
        out.password = ref.password;
        out.hostname = ref.hostname;
        out.port = ref.port;
        out.pathname = normalizePath(ref.pathname);
        out.search = ref.search;
        out.hash = ref.hash;
        return out;
      }
      out.hash = ref.hash;
      if (ref.pathname) {
        out.pathname = ref.pathname.charAt(0) === '/'
          ? normalizePath(ref.pathname)
          : normalizePath(directoryOf(base.pathname) + ref.pathname);
        out.search = ref.search;
        return out;
      }
      out.search = ref.search ? ref.search : base.search;
      return out;
    }

    function directoryOf(path) {
      var index = path.lastIndexOf('/');
      return index < 0 ? '' : path.slice(0, index + 1);
    }

    function mergePath(base, pathname) {
      var out = copy(base);
      out.pathname = pathname;
      return out;
    }

    function copy(source) {
      return {
        protocol: source.protocol,
        hasAuthority: source.hasAuthority,
        username: source.username,
        password: source.password,
        hostname: source.hostname,
        port: source.port,
        pathname: source.pathname,
        search: source.search,
        hash: source.hash,
      };
    }

    function parseReference(reference) {
      var out = {
        protocol: '',
        hasAuthority: false,
        username: '',
        password: '',
        hostname: '',
        port: '',
        pathname: '',
        search: '',
        hash: '',
      };
      var rest = reference;
      var scheme = /^([a-zA-Z][a-zA-Z0-9+.\-]*):/.exec(rest);
      if (scheme) {
        out.protocol = String(scheme[1]).toLowerCase();
        rest = rest.slice(scheme[0].length);
      }
      if (rest.slice(0, 2) === '//') {
        out.hasAuthority = true;
        rest = rest.slice(2);
        var end = rest.search(/[\/?#]/);
        var authority = end < 0 ? rest : rest.slice(0, end);
        rest = end < 0 ? '' : rest.slice(end);
        splitAuthority(authority, out);
      }
      var hash = rest.indexOf('#');
      if (hash >= 0) {
        out.hash = rest.slice(hash);
        rest = rest.slice(0, hash);
      }
      var query = rest.indexOf('?');
      if (query >= 0) {
        out.search = rest.slice(query);
        rest = rest.slice(0, query);
      }
      out.pathname = rest;
      return out;
    }

    var DEFAULT_PORTS = { http: '80', https: '443', ws: '80', wss: '443' };

    function Url(input, base) {
      if (!(this instanceof Url)) return new Url(input, base);
      if (input && input._parts) input = input.href;
      var text = trim(input == null ? '' : input);
      var parts = null;
      var isAbsolute = /^[a-zA-Z][a-zA-Z0-9+.\-]*:/.test(text);
      if (isAbsolute) {
        parts = parseAbsolute(text, blankParts());
      } else if (base != null) {
        var baseUrl = base && base._parts ? base : new Url(base);
        parts = parseAbsolute(baseUrl.href, blankParts());
        if (!parts) throw new TypeError('Invalid base URL: ' + String(base));
        var resolved = resolveReference(parts, text);
        parts = parseAbsolute(formatParts(resolved), blankParts());
      }
      if (!parts) throw new TypeError('Invalid URL: ' + String(input));
      if (parts.port && DEFAULT_PORTS[parts.protocol] === parts.port) parts.port = '';
      this._parts = parts;
      this._params = null;
    }

    function blankParts() {
      return {
        protocol: '',
        hasAuthority: false,
        username: '',
        password: '',
        hostname: '',
        port: '',
        pathname: '',
        search: '',
        hash: '',
      };
    }

    function formatParts(parts) {
      var out = parts.protocol + ':';
      if (parts.hasAuthority) {
        out += '//';
        if (parts.username || parts.password) {
          out += parts.username;
          if (parts.password) out += ':' + parts.password;
          out += '@';
        }
        out += parts.hostname;
        if (parts.port) out += ':' + parts.port;
      }
      out += parts.pathname || (parts.hasAuthority ? '/' : '');
      out += parts.search || '';
      out += parts.hash || '';
      return out;
    }

    function define(name, read, write) {
      Object.defineProperty(Url.prototype, name, {
        configurable: true,
        enumerable: true,
        get: read,
        set: write,
      });
    }

    define('href', function () {
      return formatParts(this._parts);
    }, function (value) {
      var next = new Url(value);
      this._parts = next._parts;
      this._params = null;
    });

    define('protocol', function () {
      return this._parts.protocol + ':';
    }, function (value) {
      this._parts.protocol = String(value).replace(/:$/, '').toLowerCase();
    });

    define('username', function () {
      return this._parts.username;
    }, function (value) {
      this._parts.username = String(value);
    });

    define('password', function () {
      return this._parts.password;
    }, function (value) {
      this._parts.password = String(value);
    });

    define('hostname', function () {
      return this._parts.hostname;
    }, function (value) {
      this._parts.hostname = String(value);
    });

    define('port', function () {
      return this._parts.port;
    }, function (value) {
      this._parts.port = String(value);
    });

    define('host', function () {
      return this._parts.port ? this._parts.hostname + ':' + this._parts.port : this._parts.hostname;
    }, function (value) {
      splitAuthority(String(value), this._parts);
    });

    define('pathname', function () {
      return this._parts.pathname;
    }, function (value) {
      this._parts.pathname = normalizePath(String(value));
    });

    define('search', function () {
      // 与浏览器一致：只有 '?' 时 search 取空串，但 href 仍保留 '?'。
      return this._parts.search === '?' ? '' : this._parts.search;
    }, function (value) {
      var text = String(value);
      this._parts.search = !text || text === '?' ? '' : (text.charAt(0) === '?' ? text : '?' + text);
      this._params = null;
    });

    define('hash', function () {
      return this._parts.hash === '#' ? '' : this._parts.hash;
    }, function (value) {
      var text = String(value);
      this._parts.hash = !text || text === '#' ? '' : (text.charAt(0) === '#' ? text : '#' + text);
    });

    define('origin', function () {
      var parts = this._parts;
      if (!parts.hasAuthority || (parts.protocol !== 'http' && parts.protocol !== 'https')) return 'null';
      return parts.protocol + '://' + (parts.port ? parts.hostname + ':' + parts.port : parts.hostname);
    }, function () {});

    define('searchParams', function () {
      var self = this;
      if (!this._params) {
        this._params = new Params(this._parts.search);
        this._params._onChange = function () {
          var text = self._params.toString();
          self._parts.search = text ? '?' + text : '';
        };
      }
      return this._params;
    }, function () {});

    Url.prototype.toString = function () {
      return this.href;
    };

    Url.prototype.toJSON = function () {
      return this.href;
    };

    var B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';

    function base64EncodeBytes(bytes) {
      var out = '';
      for (var i = 0; i < bytes.length; i += 3) {
        var a = bytes[i] & 0xff;
        var b = i + 1 < bytes.length ? bytes[i + 1] & 0xff : 0;
        var c = i + 2 < bytes.length ? bytes[i + 2] & 0xff : 0;
        out += B64.charAt(a >> 2);
        out += B64.charAt(((a & 3) << 4) | (b >> 4));
        out += i + 1 < bytes.length ? B64.charAt(((b & 15) << 2) | (c >> 6)) : '=';
        out += i + 2 < bytes.length ? B64.charAt(c & 63) : '=';
      }
      return out;
    }

    function base64DecodeBytes(text) {
      var clean = String(text).replace(/[^A-Za-z0-9+\/=]/g, '');
      var out = [];
      for (var i = 0; i < clean.length; i += 4) {
        var n1 = B64.indexOf(clean.charAt(i));
        var n2 = B64.indexOf(clean.charAt(i + 1));
        var n3 = B64.indexOf(clean.charAt(i + 2));
        var n4 = B64.indexOf(clean.charAt(i + 3));
        if (n1 < 0 || n2 < 0) break;
        out.push(((n1 << 2) | (n2 >> 4)) & 0xff);
        if (n3 >= 0) out.push(((n2 & 15) << 4 | (n3 >> 2)) & 0xff);
        if (n4 >= 0) out.push(((n3 & 3) << 6 | n4) & 0xff);
      }
      return out;
    }

    function atobImpl(input) {
      var text = String(input).replace(/[\s\r\n\t]/g, '').replace(/-/g, '+').replace(/_/g, '/');
      while (text.length % 4) text += '=';
      var bytes = base64DecodeBytes(text);
      var out = '';
      for (var i = 0; i < bytes.length; i++) out += String.fromCharCode(bytes[i]);
      return out;
    }

    function btoaImpl(input) {
      var text = String(input);
      var bytes = [];
      for (var i = 0; i < text.length; i++) {
        var code = text.charCodeAt(i);
        if (code > 255) throw new Error('btoa 只接受 Latin-1 字符');
        bytes.push(code);
      }
      return base64EncodeBytes(bytes);
    }

    return {
      URL: Url,
      URLSearchParams: Params,
      atob: atobImpl,
      btoa: btoaImpl,
    };
  })();

  var URL = (typeof globalThis !== 'undefined' && typeof globalThis.URL === 'function')
    ? globalThis.URL
    : __hppUrlShim.URL;
  var URLSearchParams = (typeof globalThis !== 'undefined' && typeof globalThis.URLSearchParams === 'function')
    ? globalThis.URLSearchParams
    : __hppUrlShim.URLSearchParams;

  var atob = (typeof globalThis !== 'undefined' && typeof globalThis.atob === 'function')
    ? globalThis.atob
    : __hppUrlShim.atob;

  var btoa = (typeof globalThis !== 'undefined' && typeof globalThis.btoa === 'function')
    ? globalThis.btoa
    : __hppUrlShim.btoa;

  // 沙箱没有事件循环，定时器只能「立即兑现」：用微任务排队，避免同步递归过深。
  var __hppTimerSeq = 0;
  var __hppTimers = {};

  var setTimeout = (typeof globalThis !== 'undefined' && typeof globalThis.setTimeout === 'function')
    ? globalThis.setTimeout
    : function (handler) {
      var id = ++__hppTimerSeq;
      __hppTimers[id] = true;
      Promise.resolve().then(function () {
        if (!__hppTimers[id]) return;
        delete __hppTimers[id];
        if (typeof handler === 'function') handler();
      });
      return id;
    };

  var clearTimeout = (typeof globalThis !== 'undefined' && typeof globalThis.clearTimeout === 'function')
    ? globalThis.clearTimeout
    : function (id) {
      delete __hppTimers[id];
    };

  var setInterval = (typeof globalThis !== 'undefined' && typeof globalThis.setInterval === 'function')
    ? globalThis.setInterval
    : function (handler) {
      return setTimeout(handler);
    };

  var clearInterval = (typeof globalThis !== 'undefined' && typeof globalThis.clearInterval === 'function')
    ? globalThis.clearInterval
    : clearTimeout;

  var queueMicrotask = (typeof globalThis !== 'undefined' && typeof globalThis.queueMicrotask === 'function')
    ? globalThis.queueMicrotask
    : function (handler) {
      Promise.resolve().then(handler);
    };

var __hppMount = (function () {
  'use strict';

  // ---------------------------------------------------------------- 基础工具

  var B64CHARS = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  var HEXCHARS = '0123456789abcdef';

  function utf8Encode(text) {
    var s = String(text == null ? '' : text);
    var out = [];
    for (var i = 0; i < s.length; i++) {
      var c = s.charCodeAt(i);
      if (c < 0x80) out.push(c);
      else if (c < 0x800) out.push(0xc0 | (c >> 6), 0x80 | (c & 63));
      else if (c >= 0xd800 && c <= 0xdbff && i + 1 < s.length) {
        var d = s.charCodeAt(i + 1);
        if (d >= 0xdc00 && d <= 0xdfff) {
          c = 0x10000 + ((c - 0xd800) << 10) + (d - 0xdc00);
          i++;
          out.push(0xf0 | (c >> 18), 0x80 | ((c >> 12) & 63), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63));
        } else {
          out.push(0xef, 0xbf, 0xbd);
        }
      } else if (c >= 0xdc00 && c <= 0xdfff) {
        out.push(0xef, 0xbf, 0xbd);
      } else {
        out.push(0xe0 | (c >> 12), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63));
      }
    }
    return new Uint8Array(out);
  }

  function utf8Decode(bytes) {
    var b = toBytes(bytes);
    var out = '';
    var i = 0;
    while (i < b.length) {
      var c = b[i++];
      if (c < 0x80) {
        out += String.fromCharCode(c);
      } else if (c >= 0xc0 && c < 0xe0 && i < b.length) {
        out += String.fromCharCode(((c & 31) << 6) | (b[i++] & 63));
      } else if (c >= 0xe0 && c < 0xf0 && i + 1 < b.length) {
        out += String.fromCharCode(((c & 15) << 12) | ((b[i] & 63) << 6) | (b[i + 1] & 63));
        i += 2;
      } else if (c >= 0xf0 && c < 0xf8 && i + 2 < b.length) {
        var cp = ((c & 7) << 18) | ((b[i] & 63) << 12) | ((b[i + 1] & 63) << 6) | (b[i + 2] & 63);
        i += 3;
        cp -= 0x10000;
        out += String.fromCharCode(0xd800 + (cp >> 10), 0xdc00 + (cp & 1023));
      } else {
        out += '\ufffd';
      }
    }
    return out;
  }

  function toBytes(value) {
    if (value == null) return new Uint8Array(0);
    if (value instanceof Uint8Array) return value;
    if (typeof value === 'string') return utf8Encode(value);
    if (value && value.buffer instanceof ArrayBuffer) return new Uint8Array(value.buffer, value.byteOffset || 0, value.byteLength);
    if (typeof value.length === 'number') {
      var out = new Uint8Array(value.length);
      for (var i = 0; i < value.length; i++) out[i] = value[i] & 0xff;
      return out;
    }
    return utf8Encode(String(value));
  }

  function latin1FromBytes(bytes) {
    var b = toBytes(bytes);
    var out = '';
    for (var i = 0; i < b.length; i += 8192) {
      out += String.fromCharCode.apply(null, Array.prototype.slice.call(b, i, Math.min(b.length, i + 8192)));
    }
    return out;
  }

  function bytesFromLatin1(text) {
    var s = String(text == null ? '' : text);
    var out = new Uint8Array(s.length);
    for (var i = 0; i < s.length; i++) out[i] = s.charCodeAt(i) & 0xff;
    return out;
  }

  function base64Encode(value, options) {
    var bytes = typeof value === 'string' ? utf8Encode(value) : toBytes(value);
    var out = '';
    var i;
    for (i = 0; i + 2 < bytes.length; i += 3) {
      var n = (bytes[i] << 16) | (bytes[i + 1] << 8) | bytes[i + 2];
      out += B64CHARS[(n >> 18) & 63] + B64CHARS[(n >> 12) & 63] + B64CHARS[(n >> 6) & 63] + B64CHARS[n & 63];
    }
    var rest = bytes.length - i;
    if (rest === 1) {
      var one = bytes[i] << 16;
      out += B64CHARS[(one >> 18) & 63] + B64CHARS[(one >> 12) & 63] + '==';
    } else if (rest === 2) {
      var two = (bytes[i] << 16) | (bytes[i + 1] << 8);
      out += B64CHARS[(two >> 18) & 63] + B64CHARS[(two >> 12) & 63] + B64CHARS[(two >> 6) & 63] + '=';
    }
    var urlSafe = options && options.urlSafe;
    var pad = !(options && options.pad === false);
    if (urlSafe) out = out.replace(/\+/g, '-').replace(/\//g, '_');
    if (!pad) out = out.replace(/=+$/, '');
    return out;
  }

  function base64Decode(text) {
    var s = String(text == null ? '' : text).replace(/[\r\n\s]/g, '').replace(/-/g, '+').replace(/_/g, '/');
    if (!s) return new Uint8Array(0);
    while (s.length % 4 !== 0) s += '=';
    var out = [];
    for (var i = 0; i < s.length; i += 4) {
      var c0 = B64CHARS.indexOf(s.charAt(i));
      var c1 = B64CHARS.indexOf(s.charAt(i + 1));
      var c2 = B64CHARS.indexOf(s.charAt(i + 2));
      var c3 = B64CHARS.indexOf(s.charAt(i + 3));
      if (c0 < 0 || c1 < 0) break;
      out.push(((c0 << 2) | (c1 >> 4)) & 0xff);
      if (c2 >= 0) out.push(((c1 << 4) | (c2 >> 2)) & 0xff);
      if (c3 >= 0) out.push(((c2 << 6) | c3) & 0xff);
    }
    return new Uint8Array(out);
  }

  function hexEncode(value) {
    var bytes = typeof value === 'string' ? utf8Encode(value) : toBytes(value);
    var out = '';
    for (var i = 0; i < bytes.length; i++) {
      out += HEXCHARS.charAt((bytes[i] >> 4) & 15) + HEXCHARS.charAt(bytes[i] & 15);
    }
    return out;
  }

  function hexDecode(text) {
    var s = String(text == null ? '' : text).replace(/[^0-9a-fA-F]/g, '');
    if (s.length % 2 === 1) s = s.slice(0, -1);
    var out = new Uint8Array(s.length / 2);
    for (var i = 0; i < out.length; i++) out[i] = parseInt(s.substr(i * 2, 2), 16);
    return out;
  }

  var randomSeed = new Date().getTime() & 0xffffffff;

  function nextRandom() {
    randomSeed = (randomSeed * 1103515245 + 12345) & 0x7fffffff;
    return randomSeed / 0x7fffffff;
  }

  function randomBytes(size) {
    var n = Math.max(0, Math.min(65536, size | 0));
    var out = new Uint8Array(n);
    for (var i = 0; i < n; i++) out[i] = Math.floor(nextRandom() * 256) & 0xff;
    return out;
  }

  function randomUUID() {
    var bytes = randomBytes(16);
    bytes[6] = (bytes[6] & 15) | 64;
    bytes[8] = (bytes[8] & 63) | 128;
    var hex = hexEncode(bytes);
    return hex.slice(0, 8) + '-' + hex.slice(8, 12) + '-' + hex.slice(12, 16) + '-' + hex.slice(16, 20) + '-' + hex.slice(20);
  }

  // ---------------------------------------------------------------- 摘要算法

  function rotl(x, n) { return (x << n) | (x >>> (32 - n)); }
  function rotr(x, n) { return (x >>> n) | (x << (32 - n)); }

  // MD5（RFC 1321）：常量表 + 循环实现
  var MD5_K = [
    -680876936, -389564586, 606105819, -1044525330, -176418897, 1200080426, -1473231341, -45705983,
    1770035416, -1958414417, -42063, -1990404162, 1804603682, -40341101, -1502002290, 1236535329,
    -165796510, -1069501632, 643717713, -373897302, -701558691, 38016083, -660478335, -405537848,
    568446438, -1019803690, -187363961, 1163531501, -1444681467, -51403784, 1735328473, -1926607734,
    -378558, -2022574463, 1839030562, -35309556, -1530992060, 1272893353, -155497632, -1094730640,
    681279174, -358537222, -722521979, 76029189, -640364487, -421815835, 530742520, -995338651,
    -198630844, 1126891415, -1416354905, -57434055, 1700485571, -1894986606, -1051523, -2054922799,
    1873313359, -30611744, -1560198380, 1309151649, -145523070, -1120210379, 718787259, -343485551
  ];
  var MD5_S = [
    7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
    5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
    4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
    6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21
  ];

  function md5(data) {
    var bytes = toBytes(data);
    var length = bytes.length;
    var padded = new Uint8Array((((length + 8) >> 6) + 1) << 6);
    padded.set(bytes);
    padded[length] = 0x80;
    var bits = length * 8;
    var total = padded.length;
    var lo = bits >>> 0;
    var hi = Math.floor(bits / 4294967296);
    for (var i = 0; i < 4; i++) {
      padded[total - 8 + i] = (lo >>> (8 * i)) & 0xff;
      padded[total - 4 + i] = (hi >>> (8 * i)) & 0xff;
    }
    var a0 = 0x67452301, b0 = 0xefcdab89, c0 = 0x98badcfe, d0 = 0x10325476;
    var M = new Array(16);
    for (var offset = 0; offset < total; offset += 64) {
      for (var j = 0; j < 16; j++) {
        var o = offset + j * 4;
        M[j] = (padded[o] | (padded[o + 1] << 8) | (padded[o + 2] << 16) | (padded[o + 3] << 24)) | 0;
      }
      var a = a0, b = b0, c = c0, d = d0;
      for (var index = 0; index < 64; index++) {
        var f, g;
        if (index < 16) {
          f = (b & c) | (~b & d);
          g = index;
        } else if (index < 32) {
          f = (d & b) | (~d & c);
          g = (5 * index + 1) & 15;
        } else if (index < 48) {
          f = b ^ c ^ d;
          g = (3 * index + 5) & 15;
        } else {
          f = c ^ (b | ~d);
          g = (7 * index) & 15;
        }
        var prev = d;
        d = c;
        c = b;
        var sum = (a + f + MD5_K[index] + M[g]) | 0;
        b = (b + ((sum << MD5_S[index]) | (sum >>> (32 - MD5_S[index])))) | 0;
        a = prev;
      }
      a0 = (a0 + a) | 0;
      b0 = (b0 + b) | 0;
      c0 = (c0 + c) | 0;
      d0 = (d0 + d) | 0;
    }
    var out = new Uint8Array(16);
    var words = [a0, b0, c0, d0];
    for (var w = 0; w < 4; w++) {
      for (var k = 0; k < 4; k++) out[w * 4 + k] = (words[w] >>> (8 * k)) & 0xff;
    }
    return out;
  }

  function sha1(data) {
    var bytes = toBytes(data);
    var length = bytes.length;
    var padded = new Uint8Array((((length + 8) >> 6) + 1) << 6);
    padded.set(bytes);
    padded[length] = 0x80;
    var bits = length * 8;
    for (var i = 0; i < 4; i++) padded[padded.length - 4 + i] = (bits >>> (8 * (3 - i))) & 0xff;
    var h = [0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0];
    var w = new Array(80);
    for (var offset = 0; offset < padded.length; offset += 64) {
      for (var j = 0; j < 16; j++) {
        w[j] = (padded[offset + j * 4] << 24) | (padded[offset + j * 4 + 1] << 16) | (padded[offset + j * 4 + 2] << 8) | padded[offset + j * 4 + 3];
      }
      for (var t = 16; t < 80; t++) w[t] = rotl(w[t - 3] ^ w[t - 8] ^ w[t - 14] ^ w[t - 16], 1);
      var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4];
      for (var step = 0; step < 80; step++) {
        var f, kk;
        if (step < 20) { f = (b & c) | (~b & d); kk = 0x5a827999; }
        else if (step < 40) { f = b ^ c ^ d; kk = 0x6ed9eba1; }
        else if (step < 60) { f = (b & c) | (b & d) | (c & d); kk = 0x8f1bbcdc; }
        else { f = b ^ c ^ d; kk = 0xca62c1d6; }
        var temp = (rotl(a, 5) + f + e + kk + w[step]) | 0;
        e = d;
        d = c;
        c = rotl(b, 30);
        b = a;
        a = temp;
      }
      h[0] = (h[0] + a) | 0;
      h[1] = (h[1] + b) | 0;
      h[2] = (h[2] + c) | 0;
      h[3] = (h[3] + d) | 0;
      h[4] = (h[4] + e) | 0;
    }
    var out = new Uint8Array(20);
    for (var index = 0; index < 5; index++) {
      for (var k2 = 0; k2 < 4; k2++) out[index * 4 + k2] = (h[index] >>> (8 * (3 - k2))) & 0xff;
    }
    return out;
  }

  var SHA256_K = [
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
  ];

  function sha256(data) {
    var bytes = toBytes(data);
    var length = bytes.length;
    var padded = new Uint8Array((((length + 8) >> 6) + 1) << 6);
    padded.set(bytes);
    padded[length] = 0x80;
    var bits = length * 8;
    for (var i = 0; i < 8; i++) {
      var shift = 8 * (7 - i);
      padded[padded.length - 8 + i] = shift >= 32 ? Math.floor(bits / Math.pow(2, shift)) & 0xff : (bits >>> shift) & 0xff;
    }
    var h = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19];
    var w = new Array(64);
    for (var offset = 0; offset < padded.length; offset += 64) {
      for (var j = 0; j < 16; j++) {
        w[j] = (padded[offset + j * 4] << 24) | (padded[offset + j * 4 + 1] << 16) | (padded[offset + j * 4 + 2] << 8) | padded[offset + j * 4 + 3];
      }
      for (var t = 16; t < 64; t++) {
        var s0 = rotr(w[t - 15], 7) ^ rotr(w[t - 15], 18) ^ (w[t - 15] >>> 3);
        var s1 = rotr(w[t - 2], 17) ^ rotr(w[t - 2], 19) ^ (w[t - 2] >>> 10);
        w[t] = (w[t - 16] + s0 + w[t - 7] + s1) | 0;
      }
      var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7];
      for (var step = 0; step < 64; step++) {
        var S1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
        var ch = (e & f) ^ (~e & g);
        var temp1 = (hh + S1 + ch + SHA256_K[step] + w[step]) | 0;
        var S0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
        var maj = (a & b) ^ (a & c) ^ (b & c);
        var temp2 = (S0 + maj) | 0;
        hh = g;
        g = f;
        f = e;
        e = (d + temp1) | 0;
        d = c;
        c = b;
        b = a;
        a = (temp1 + temp2) | 0;
      }
      h[0] = (h[0] + a) | 0;
      h[1] = (h[1] + b) | 0;
      h[2] = (h[2] + c) | 0;
      h[3] = (h[3] + d) | 0;
      h[4] = (h[4] + e) | 0;
      h[5] = (h[5] + f) | 0;
      h[6] = (h[6] + g) | 0;
      h[7] = (h[7] + hh) | 0;
    }
    var out = new Uint8Array(32);
    for (var index = 0; index < 8; index++) {
      for (var k3 = 0; k3 < 4; k3++) out[index * 4 + k3] = (h[index] >>> (8 * (3 - k3))) & 0xff;
    }
    return out;
  }

  function digest(algorithm, data) {
    switch (String(algorithm || '').toLowerCase()) {
      case 'md5': return md5(data);
      case 'sha1': return sha1(data);
      case 'sha256': return sha256(data);
      default: throw pluginError('UNSUPPORTED', '暂不支持的摘要算法 ' + algorithm);
    }
  }

  function hmac(algorithm, key, data) {
    var blockSize = 64;
    var k = toBytes(key);
    if (k.length > blockSize) k = digest(algorithm, k);
    var padded = new Uint8Array(blockSize);
    padded.set(k);
    var inner = new Uint8Array(blockSize + toBytes(data).length);
    var outer = new Uint8Array(blockSize);
    for (var i = 0; i < blockSize; i++) {
      inner[i] = padded[i] ^ 0x36;
      outer[i] = padded[i] ^ 0x5c;
    }
    inner.set(toBytes(data), blockSize);
    var innerHash = digest(algorithm, inner);
    var combined = new Uint8Array(blockSize + innerHash.length);
    combined.set(outer);
    combined.set(innerHash, blockSize);
    return digest(algorithm, combined);
  }

  // ---------------------------------------------------------------- AES

  var AES_SBOX = null, AES_INV_SBOX = null;

  // 用 GF(2^8) 对数表求逆元再套用仿射变换，避免逐位生成时位宽失控
  function rotl8(value, n) {
    var v = value & 0xff;
    return ((v << n) | (v >>> (8 - n))) & 0xff;
  }

  function buildAesTables() {
    if (AES_SBOX) return;
    AES_SBOX = new Array(256);
    AES_INV_SBOX = new Array(256);
    var exp = new Array(512);
    var log = new Array(256);
    var value = 1;
    for (var i = 0; i < 255; i++) {
      exp[i] = value;
      log[value] = i;
      value = gmul(value, 3);
    }
    for (var k = 0; k < 255; k++) exp[255 + k] = exp[k];
    for (var a = 0; a < 256; a++) {
      var inv = a === 0 ? 0 : exp[(255 - log[a]) % 255];
      var s = (inv ^ rotl8(inv, 1) ^ rotl8(inv, 2) ^ rotl8(inv, 3) ^ rotl8(inv, 4) ^ 0x63) & 0xff;
      AES_SBOX[a] = s;
      AES_INV_SBOX[s] = a;
    }
    AES_SBOX[0] = 0x63;
    AES_INV_SBOX[0x63] = 0;
  }

  function gmul(a, b) {
    var p = 0;
    for (var i = 0; i < 8; i++) {
      if (b & 1) p ^= a;
      var hi = a & 0x80;
      a = (a << 1) & 0xff;
      if (hi) a ^= 0x1b;
      b >>= 1;
    }
    return p;
  }

  function aesExpandKey(key) {
    buildAesTables();
    var nk = key.length / 4;
    var rounds = nk + 6;
    var w = new Array(4 * (rounds + 1));
    for (var i = 0; i < nk; i++) w[i] = [key[4 * i], key[4 * i + 1], key[4 * i + 2], key[4 * i + 3]];
    var rcon = 1;
    for (var idx = nk; idx < 4 * (rounds + 1); idx++) {
      var temp = w[idx - 1].slice();
      if (idx % nk === 0) {
        temp = [AES_SBOX[temp[1]] ^ rcon, AES_SBOX[temp[2]], AES_SBOX[temp[3]], AES_SBOX[temp[0]]];
        rcon = gmul(rcon, 2);
      } else if (nk > 6 && idx % nk === 4) {
        temp = [AES_SBOX[temp[0]], AES_SBOX[temp[1]], AES_SBOX[temp[2]], AES_SBOX[temp[3]]];
      }
      w[idx] = [w[idx - nk][0] ^ temp[0], w[idx - nk][1] ^ temp[1], w[idx - nk][2] ^ temp[2], w[idx - nk][3] ^ temp[3]];
    }
    return { words: w, rounds: rounds };
  }

  function aesBlockEncrypt(expanded, block) {
    var state = block.slice();
    var words = expanded.words;
    addRoundKey(state, words, 0);
    for (var round = 1; round < expanded.rounds; round++) {
      subBytes(state, AES_SBOX);
      shiftRows(state);
      mixColumns(state);
      addRoundKey(state, words, round);
    }
    subBytes(state, AES_SBOX);
    shiftRows(state);
    addRoundKey(state, words, expanded.rounds);
    return state;
  }

  function aesBlockDecrypt(expanded, block) {
    var state = block.slice();
    var words = expanded.words;
    addRoundKey(state, words, expanded.rounds);
    for (var round = expanded.rounds - 1; round >= 1; round--) {
      invShiftRows(state);
      subBytes(state, AES_INV_SBOX);
      addRoundKey(state, words, round);
      invMixColumns(state);
    }
    invShiftRows(state);
    subBytes(state, AES_INV_SBOX);
    addRoundKey(state, words, 0);
    return state;
  }

  function addRoundKey(state, words, round) {
    for (var c = 0; c < 4; c++) {
      var word = words[round * 4 + c];
      state[c * 4] ^= word[0];
      state[c * 4 + 1] ^= word[1];
      state[c * 4 + 2] ^= word[2];
      state[c * 4 + 3] ^= word[3];
    }
  }

  function subBytes(state, box) {
    for (var i = 0; i < 16; i++) state[i] = box[state[i]];
  }

  function shiftRows(state) {
    var copy = state.slice();
    for (var r = 1; r < 4; r++) {
      for (var c = 0; c < 4; c++) state[c * 4 + r] = copy[((c + r) % 4) * 4 + r];
    }
  }

  function invShiftRows(state) {
    var copy = state.slice();
    for (var r = 1; r < 4; r++) {
      for (var c = 0; c < 4; c++) state[((c + r) % 4) * 4 + r] = copy[c * 4 + r];
    }
  }

  function mixColumns(state) {
    for (var c = 0; c < 4; c++) {
      var a0 = state[c * 4], a1 = state[c * 4 + 1], a2 = state[c * 4 + 2], a3 = state[c * 4 + 3];
      state[c * 4] = gmul(a0, 2) ^ gmul(a1, 3) ^ a2 ^ a3;
      state[c * 4 + 1] = a0 ^ gmul(a1, 2) ^ gmul(a2, 3) ^ a3;
      state[c * 4 + 2] = a0 ^ a1 ^ gmul(a2, 2) ^ gmul(a3, 3);
      state[c * 4 + 3] = gmul(a0, 3) ^ a1 ^ a2 ^ gmul(a3, 2);
    }
  }

  function invMixColumns(state) {
    for (var c = 0; c < 4; c++) {
      var a0 = state[c * 4], a1 = state[c * 4 + 1], a2 = state[c * 4 + 2], a3 = state[c * 4 + 3];
      state[c * 4] = gmul(a0, 14) ^ gmul(a1, 11) ^ gmul(a2, 13) ^ gmul(a3, 9);
      state[c * 4 + 1] = gmul(a0, 9) ^ gmul(a1, 14) ^ gmul(a2, 11) ^ gmul(a3, 13);
      state[c * 4 + 2] = gmul(a0, 13) ^ gmul(a1, 9) ^ gmul(a2, 14) ^ gmul(a3, 11);
      state[c * 4 + 3] = gmul(a0, 11) ^ gmul(a1, 13) ^ gmul(a2, 9) ^ gmul(a3, 14);
    }
  }

  function padPkcs7(bytes, size) {
    var padding = size - (bytes.length % size);
    var out = new Uint8Array(bytes.length + padding);
    out.set(bytes);
    for (var i = bytes.length; i < out.length; i++) out[i] = padding;
    return out;
  }

  function unpadPkcs7(bytes) {
    if (!bytes.length) return bytes;
    var padding = bytes[bytes.length - 1];
    if (padding <= 0 || padding > 16 || padding > bytes.length) return bytes;
    for (var i = bytes.length - padding; i < bytes.length; i++) if (bytes[i] !== padding) return bytes;
    return bytes.slice(0, bytes.length - padding);
  }

  function aesEncrypt(params, data) {
    var mode = String(params.mode || 'cbc').toLowerCase();
    var key = toBytes(params.key);
    var expanded = aesExpandKey(key);
    var plain = toBytes(data);
    if ((params.padding || 'pkcs7') !== 'none') plain = padPkcs7(plain, 16);
    var out = new Uint8Array(plain.length);
    if (mode === 'cbc') {
      var iv = toBytes(params.iv);
      var prev = iv.slice();
      for (var offset = 0; offset < plain.length; offset += 16) {
        for (var i = 0; i < 16; i++) prev[i] ^= plain[offset + i];
        var enc = aesBlockEncrypt(expanded, Array.prototype.slice.call(prev));
        out.set(enc, offset);
        prev = enc;
      }
      return out;
    }
    if (mode === 'ecb') {
      for (var at = 0; at < plain.length; at += 16) {
        out.set(aesBlockEncrypt(expanded, Array.prototype.slice.call(plain.subarray(at, at + 16))), at);
      }
      return out;
    }
    throw pluginError('UNSUPPORTED', '暂不支持的 AES 模式 ' + mode);
  }

  function aesDecrypt(params, data) {
    var mode = String(params.mode || 'cbc').toLowerCase();
    var key = toBytes(params.key);
    var expanded = aesExpandKey(key);
    var cipherBytes = toBytes(data);
    if (cipherBytes.length % 16 !== 0) throw pluginError('INVALID_ARGUMENT', 'AES 密文长度无效');
    var out = new Uint8Array(cipherBytes.length);
    if (mode === 'cbc') {
      var prev = toBytes(params.iv);
      for (var offset = 0; offset < cipherBytes.length; offset += 16) {
        var block = Array.prototype.slice.call(cipherBytes.subarray(offset, offset + 16));
        var dec = aesBlockDecrypt(expanded, block);
        for (var i = 0; i < 16; i++) out[offset + i] = dec[i] ^ prev[i];
        prev = block;
      }
    } else if (mode === 'ecb') {
      for (var at = 0; at < cipherBytes.length; at += 16) {
        out.set(aesBlockDecrypt(expanded, Array.prototype.slice.call(cipherBytes.subarray(at, at + 16))), at);
      }
    } else {
      throw pluginError('UNSUPPORTED', '暂不支持的 AES 模式 ' + mode);
    }
    if ((params.padding || 'pkcs7') !== 'none') return unpadPkcs7(out);
    return out;
  }

  // ---------------------------------------------------------------- HTML

  var VOID_TAGS = { area: 1, base: 1, br: 1, col: 1, embed: 1, hr: 1, img: 1, input: 1, link: 1, meta: 1, param: 1, source: 1, track: 1, wbr: 1 };
  var RAW_TAGS = { script: 1, style: 1, textarea: 1, title: 1 };

  function decodeEntities(text) {
    if (text.indexOf('&') < 0) return text;
    return text.replace(/&(#x?[0-9a-fA-F]+|[a-zA-Z][a-zA-Z0-9]+);/g, function (match, body) {
      if (body.charAt(0) === '#') {
        var code = body.charAt(1).toLowerCase() === 'x' ? parseInt(body.substr(2), 16) : parseInt(body.substr(1), 10);
        return isNaN(code) ? match : String.fromCharCode(code);
      }
      var map = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: '\u00a0' };
      return map[body.toLowerCase()] != null ? map[body.toLowerCase()] : match;
    });
  }

  function element(tag, attrs, parent) {
    return { tag: tag, attrs: attrs || {}, children: [], parent: parent || null, text: '' };
  }

  function parseHtmlText(text) {
    var root = element('#document', {}, null);
    var stack = [root];
    var source = String(text == null ? '' : text);
    var i = 0, len = source.length;

    function appendText(value) {
      if (!value) return;
      var parent = stack[stack.length - 1];
      parent.children.push({ tag: '#text', attrs: {}, children: [], parent: parent, text: decodeEntities(value) });
    }

    while (i < len) {
      var lt = source.indexOf('<', i);
      if (lt < 0) { appendText(source.slice(i)); break; }
      if (lt > i) appendText(source.slice(i, lt));
      if (source.substr(lt, 4) === '<!--') {
        var endComment = source.indexOf('-->', lt + 4);
        i = endComment < 0 ? len : endComment + 3;
        continue;
      }
      if (source.charAt(lt + 1) === '!') {
        var endDecl = source.indexOf('>', lt);
        i = endDecl < 0 ? len : endDecl + 1;
        continue;
      }
      var closing = source.charAt(lt + 1) === '/';
      var gt = source.indexOf('>', lt + 1);
      if (gt < 0) { appendText(source.slice(lt)); break; }
      var inside = source.slice(lt + 1, gt);
      if (closing) {
        var closeName = inside.replace(/^\s*\/\s*/, '').trim().toLowerCase().split(/\s+/)[0];
        for (var d = stack.length - 1; d > 0; d--) {
          if (stack[d].tag === closeName) { stack.length = d; break; }
        }
        i = gt + 1;
        continue;
      }
      var selfClosing = /\/\s*$/.test(inside);
      var match = /^([a-zA-Z][a-zA-Z0-9:_-]*)([\s\S]*)$/.exec(inside);
      if (!match) { appendText(source.slice(lt, gt + 1)); i = gt + 1; continue; }
      var tag = match[1].toLowerCase();
      var attrs = {};
      var attrText = match[2].replace(/\/\s*$/, '');
      var attrRe = /([^\s=\/>]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'\x60=<>]+)))?/g;
      var found;
      while ((found = attrRe.exec(attrText))) {
        var name = found[1].toLowerCase();
        var value = found[2] != null ? found[2] : found[3] != null ? found[3] : found[4] != null ? found[4] : '';
        if (name.charAt(0) !== '/') attrs[name] = decodeEntities(value);
      }
      var node = element(tag, attrs, stack[stack.length - 1]);
      stack[stack.length - 1].children.push(node);
      i = gt + 1;
      if (VOID_TAGS[tag] || selfClosing) continue;
      if (RAW_TAGS[tag]) {
        var lower = source.toLowerCase();
        var closeAt = lower.indexOf('</' + tag, i);
        var content = closeAt < 0 ? source.slice(i) : source.slice(i, closeAt);
        if (content) node.children.push({ tag: '#text', attrs: {}, children: [], parent: node, text: content });
        if (closeAt < 0) { i = len; } else {
          var rawEnd = source.indexOf('>', closeAt);
          i = rawEnd < 0 ? len : rawEnd + 1;
        }
        continue;
      }
      stack.push(node);
    }
    return root;
  }

  function elementChildren(node) {
    var out = [];
    for (var i = 0; i < node.children.length; i++) if (node.children[i].tag !== '#text') out.push(node.children[i]);
    return out;
  }

  function textOf(node) {
    if (node.tag === '#text') return node.text;
    var out = '';
    for (var i = 0; i < node.children.length; i++) out += textOf(node.children[i]);
    return out;
  }

  function collapse(text) {
    return String(text == null ? '' : text).replace(/\s+/g, ' ').replace(/^ | $/g, '');
  }

  function escapeHtml(text) {
    return String(text == null ? '' : text).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
  }

  function innerHtml(node) {
    var out = '';
    for (var i = 0; i < node.children.length; i++) out += outerHtml(node.children[i]);
    return out;
  }

  function outerHtml(node) {
    if (node.tag === '#text') return escapeHtml(node.text);
    var attrs = '';
    for (var key in node.attrs) {
      if (Object.prototype.hasOwnProperty.call(node.attrs, key)) attrs += ' ' + key + '="' + String(node.attrs[key]).replace(/"/g, '&quot;') + '"';
    }
    if (VOID_TAGS[node.tag]) return '<' + node.tag + attrs + '>';
    return '<' + node.tag + attrs + '>' + innerHtml(node) + '</' + node.tag + '>';
  }

  function splitOutside(text, separator) {
    var out = [], current = '', depth = 0, quote = null;
    for (var i = 0; i < text.length; i++) {
      var ch = text.charAt(i);
      if (quote) { current += ch; if (ch === quote) quote = null; continue; }
      if (ch === '"' || ch === "'") { quote = ch; current += ch; continue; }
      if (ch === '[' || ch === '(') depth++;
      else if (ch === ']' || ch === ')') depth--;
      if (ch === separator && depth === 0) { out.push(current); current = ''; } else current += ch;
    }
    out.push(current);
    return out;
  }

  function readIdentifier(text, index) {
    var start = index;
    while (index < text.length && /[a-zA-Z0-9_\-\\]/.test(text.charAt(index))) index++;
    return { value: text.slice(start, index).replace(/\\(.)/g, '$1'), index: index };
  }

  function parseCompound(text) {
    var out = { tag: '', classes: [], id: '', attrs: [], pseudos: [] };
    var s = text, i = 0;
    if (s.charAt(0) === '*') { out.tag = '*'; i = 1; }
    else if (/[a-zA-Z]/.test(s.charAt(0))) {
      var tagRead = readIdentifier(s, 0);
      out.tag = tagRead.value.toLowerCase();
      i = tagRead.index;
    }
    while (i < s.length) {
      var ch = s.charAt(i);
      if (ch === '#') {
        var idRead = readIdentifier(s, i + 1);
        out.id = idRead.value;
        i = idRead.index;
      } else if (ch === '.') {
        var classRead = readIdentifier(s, i + 1);
        out.classes.push(classRead.value);
        i = classRead.index;
      } else if (ch === '[') {
        var depth = 1, start = ++i, quote = null;
        while (i < s.length && depth > 0) {
          var c = s.charAt(i);
          if (quote) { if (c === quote) quote = null; }
          else if (c === '"' || c === "'") quote = c;
          else if (c === '[') depth++;
          else if (c === ']') depth--;
          i++;
        }
        out.attrs.push(s.slice(start, i - 1).trim());
      } else if (ch === ':') {
        var nameRead = readIdentifier(s, i + 1);
        var argument = '';
        i = nameRead.index;
        if (s.charAt(i) === '(') {
          var d2 = 1, argStart = ++i, quote2 = null;
          while (i < s.length && d2 > 0) {
            var c2 = s.charAt(i);
            if (quote2) { if (c2 === quote2) quote2 = null; }
            else if (c2 === '"' || c2 === "'") quote2 = c2;
            else if (c2 === '(') d2++;
            else if (c2 === ')') d2--;
            i++;
          }
          argument = s.slice(argStart, i - 1);
        }
        out.pseudos.push({ name: nameRead.value.toLowerCase(), arg: argument });
      } else i++;
    }
    return out;
  }

  function parseSelector(selector) {
    var groups = [];
    var raw = splitOutside(String(selector || ''), ',');
    for (var g = 0; g < raw.length; g++) {
      var text = raw[g].trim();
      if (!text) continue;
      var parts = [], current = '', pending = ' ', quote = null, depth = 0;
      var flush = function () {
        if (current) { parts.push({ comb: pending, c: parseCompound(current) }); current = ''; pending = ' '; }
      };
      for (var i = 0; i < text.length; i++) {
        var ch = text.charAt(i);
        if (quote) { current += ch; if (ch === quote) quote = null; continue; }
        if (ch === '"' || ch === "'") { quote = ch; current += ch; continue; }
        if (ch === '[' || ch === '(') depth++;
        else if (ch === ']' || ch === ')') depth--;
        if (depth === 0 && (ch === '>' || ch === '+' || ch === '~')) { flush(); pending = ch; continue; }
        if (depth === 0 && /\s/.test(ch)) { flush(); continue; }
        current += ch;
      }
      flush();
      if (parts.length) groups.push(parts);
    }
    return groups;
  }

  function nthMatch(argument, position, count) {
    var t = String(argument || '').replace(/\s+/g, '').toLowerCase();
    var a = 0, b = 0, m;
    if (t === 'odd') { a = 2; b = 1; }
    else if (t === 'even') { a = 2; b = 0; }
    else if ((m = /^([+-]?\d*)n([+-]?\d+)?$/.exec(t))) {
      a = m[1] === '' || m[1] === '+' ? 1 : m[1] === '-' ? -1 : parseInt(m[1], 10);
      b = m[2] ? parseInt(m[2], 10) : 0;
    } else if (/^[+-]?\d+$/.test(t)) b = parseInt(t, 10);
    else return position === count;
    if (a === 0) return position === b;
    var diff = position - b;
    return diff % a === 0 && diff / a >= 0;
  }

  function matchAttr(node, expression) {
    var m = /^([^\s~^$*|!=]+)\s*(?:([~^$*|!]?=)\s*(?:"([^"]*)"|'([^']*)'|([^\s\]]+)))?\s*(i)?$/.exec(expression);
    if (!m) return false;
    var name = m[1].toLowerCase();
    var op = m[2];
    var value = m[3] != null ? m[3] : m[4] != null ? m[4] : m[5] != null ? m[5] : '';
    var present = Object.prototype.hasOwnProperty.call(node.attrs, name);
    if (!op) return present;
    if (!present) return op === '!=';
    var actual = String(node.attrs[name]);
    if (m[6]) { actual = actual.toLowerCase(); value = value.toLowerCase(); }
    switch (op) {
      case '=': return actual === value;
      case '!=': return actual !== value;
      case '~=': return (' ' + actual + ' ').indexOf(' ' + value + ' ') >= 0;
      case '^=': return actual.indexOf(value) === 0;
      case '$=': return value.length <= actual.length && actual.slice(actual.length - value.length) === value;
      case '*=': return actual.indexOf(value) >= 0;
      case '|=': return actual === value || actual.indexOf(value + '-') === 0;
      default: return false;
    }
  }

  function matchCompound(node, compound) {
    if (!node || node.tag === '#text' || node.tag === '#document') return false;
    if (compound.tag && compound.tag !== '*' && node.tag !== compound.tag) return false;
    if (compound.id && node.attrs.id !== compound.id) return false;
    var classes = String(node.attrs['class'] || '').split(/\s+/);
    for (var i = 0; i < compound.classes.length; i++) {
      if (classes.indexOf(compound.classes[i]) < 0) return false;
    }
    for (i = 0; i < compound.attrs.length; i++) if (!matchAttr(node, compound.attrs[i])) return false;
    for (i = 0; i < compound.pseudos.length; i++) {
      var pseudo = compound.pseudos[i];
      var siblings = elementChildren(node.parent || { children: [] });
      if (pseudo.name === 'first-child') {
        if (siblings[0] !== node) return false;
      } else if (pseudo.name === 'last-child') {
        if (siblings[siblings.length - 1] !== node) return false;
      } else if (pseudo.name === 'nth-child') {
        if (!nthMatch(pseudo.arg, siblings.indexOf(node) + 1, siblings.length)) return false;
      } else if (pseudo.name === 'not') {
        if (matchCompound(node, parseCompound(pseudo.arg.trim()))) return false;
      } else if (pseudo.name === 'has') {
        if (!selectAll(node, pseudo.arg).length) return false;
      } else if (pseudo.name === 'contains') {
        if (textOf(node).indexOf(pseudo.arg.replace(/^["']|["']$/g, '')) < 0) return false;
      } else if (pseudo.name === 'empty') {
        if (elementChildren(node).length) return false;
      }
    }
    return true;
  }

  function previousElement(node) {
    var siblings = elementChildren(node.parent || { children: [] });
    var index = siblings.indexOf(node);
    return index > 0 ? siblings[index - 1] : null;
  }

  function matchesGroup(node, group) {
    var index = group.length - 1;
    if (!matchCompound(node, group[index].c)) return false;
    var comb = group[index].comb, current = node;
    index--;
    while (index >= 0) {
      var part = group[index];
      if (comb === '>') {
        current = current.parent;
        if (!current || current.tag === '#document' || !matchCompound(current, part.c)) return false;
      } else if (comb === ' ') {
        do { current = current.parent; } while (current && current.tag !== '#document' && !matchCompound(current, part.c));
        if (!current || current.tag === '#document') return false;
      } else if (comb === '+') {
        current = previousElement(current);
        if (!current || !matchCompound(current, part.c)) return false;
      } else if (comb === '~') {
        var found = null;
        var siblings = elementChildren(current.parent || { children: [] });
        for (var i = siblings.indexOf(current) - 1; i >= 0; i--) {
          if (matchCompound(siblings[i], part.c)) { found = siblings[i]; break; }
        }
        if (!found) return false;
        current = found;
      }
      comb = part.comb;
      index--;
    }
    return true;
  }

  function selectAll(context, selector) {
    var groups = parseSelector(selector);
    if (!groups.length) return [];
    var out = [];
    (function walk(node) {
      for (var i = 0; i < node.children.length; i++) {
        var child = node.children[i];
        if (child.tag === '#text') continue;
        for (var g = 0; g < groups.length; g++) {
          if (matchesGroup(child, groups[g])) { out.push(child); break; }
        }
        walk(child);
      }
    })(context);
    return out;
  }

  function makeNode(node) {
    return {
      tag: node.tag,
      select: function (selector) { return selectAll(node, selector).map(makeNode); },
      first: function (selector) {
        var rows = selectAll(node, selector);
        return rows.length ? makeNode(rows[0]) : null;
      },
      text: function () {
        if (node.tag === 'script' || node.tag === 'style') return textOf(node);
        return collapse(textOf(node));
      },
      ownText: function () {
        var out = '';
        for (var i = 0; i < node.children.length; i++) {
          if (node.children[i].tag === '#text') out += node.children[i].text;
        }
        return collapse(out);
      },
      attr: function (name) {
        var key = String(name == null ? '' : name).toLowerCase();
        return node.attrs && Object.prototype.hasOwnProperty.call(node.attrs, key) ? String(node.attrs[key]) : null;
      },
      attrs: function () {
        var out = {};
        for (var key in node.attrs) if (Object.prototype.hasOwnProperty.call(node.attrs, key)) out[key] = String(node.attrs[key]);
        return out;
      },
      html: function () { return innerHtml(node); },
      outerHtml: function () { return node.tag === '#document' ? innerHtml(node) : outerHtml(node); },
      parent: function () { return node.parent && node.parent.tag !== '#text' ? makeNode(node.parent) : null; },
      children: function () { return elementChildren(node).map(makeNode); },
    };
  }

  // ---------------------------------------------------------------- 错误与状态

  function pluginError(code, message, options) {
    var error = new Error(message || code);
    error.name = 'PluginError';
    error.code = code;
    error.message = message || code;
    error.retryable = options && options.retryable != null ? options.retryable : !/^(AUTH_|NOT_FOUND|CONTENT_LOCKED|UPSTREAM_CHANGED|INVALID_ARGUMENT|INTERNAL|RATE_LIMITED|UNSUPPORTED|CANCELLED)/.test(code);
    if (options && options.retryAfterSec != null) error.retryAfterSec = options.retryAfterSec;
    if (options && options.details !== undefined) error.details = options.details;
    return error;
  }

  function callContext() {
    return {
      requestId: 'hpp-' + Math.floor(nextRandom() * 1e9),
      deadline: null,
      signal: { aborted: false, addEventListener: function () {}, removeEventListener: function () {} },
    };
  }

  function settingsDefaults(meta) {
    var out = {};
    var list = meta && meta.settings;
    if (Object.prototype.toString.call(list) === '[object Array]') {
      for (var i = 0; i < list.length; i++) {
        var item = list[i] || {};
        if (item.key) out[item.key] = item.default;
      }
    }
    return out;
  }

  // ---------------------------------------------------------------- hg 实现

  function createHg(meta, state) {
    var headerDefaults = meta && meta.defaultHeaders && typeof meta.defaultHeaders === 'object' ? meta.defaultHeaders : {};

    function normalizeUrl(base, path) {
      var text = String(path == null ? '' : path);
      if (/^https?:\/\//i.test(text)) return text;
      if (!base) return text;
      var root = String(base).replace(/\/+$/, '');
      if (text.charAt(0) !== '/') text = '/' + text;
      return root + text;
    }

    function endpointCurrent() {
      return state.endpoint || null;
    }

    var endpoint = {
      get current() { return endpointCurrent(); },
      url: function (path) {
        var current = endpointCurrent();
        if (!current) throw pluginError('UNSUPPORTED', '该来源没有声明站点线路');
        return normalizeUrl(current.url, path);
      },
    };

    function cookieKey(address) {
      var match = /^https?:\/\/([^\/?#]+)/i.exec(String(address || ''));
      return match ? match[1].toLowerCase() : '';
    }

    function cookieHeader(address) {
      var key = cookieKey(address);
      var jar = state.cookies[key];
      if (!jar) return '';
      var parts = [];
      for (var name in jar) if (Object.prototype.hasOwnProperty.call(jar, name)) parts.push(name + '=' + jar[name]);
      return parts.join('; ');
    }

    function storeCookies(address, headers) {
      if (!headers) return;
      var key = cookieKey(address);
      if (!key) return;
      var raw = headers['set-cookie'] || headers['Set-Cookie'];
      if (!raw) return;
      var lines = Object.prototype.toString.call(raw) === '[object Array]' ? raw : String(raw).split(/,(?=[^;]+=)/);
      var jar = state.cookies[key] || (state.cookies[key] = {});
      for (var i = 0; i < lines.length; i++) {
        var line = String(lines[i] || '');
        var pair = line.split(';')[0];
        var index = pair.indexOf('=');
        if (index <= 0) continue;
        jar[pair.slice(0, index).trim()] = pair.slice(index + 1).trim();
      }
    }

    function appendQuery(url, query) {
      if (!query) return url;
      var parts = [];
      for (var name in query) {
        if (!Object.prototype.hasOwnProperty.call(query, name)) continue;
        var value = query[name];
        if (value === undefined || value === null) continue;
        parts.push(encodeURIComponent(name) + '=' + encodeURIComponent(String(value)));
      }
      if (!parts.length) return url;
      return url + (url.indexOf('?') >= 0 ? '&' : '?') + parts.join('&');
    }

    function encodeForm(form) {
      var parts = [];
      for (var name in form) {
        if (!Object.prototype.hasOwnProperty.call(form, name)) continue;
        var value = form[name];
        if (value === undefined || value === null) continue;
        parts.push(encodeURIComponent(name) + '=' + encodeURIComponent(String(value)));
      }
      return parts.join('&');
    }

    function requestBody(body, headers) {
      if (body === undefined || body === null) return '';
      if (typeof body === 'string') return body;
      if (body instanceof Uint8Array || Object.prototype.toString.call(body) === '[object Uint8Array]') return latin1FromBytes(body);
      if (Object.prototype.toString.call(body) === '[object Array]') return latin1FromBytes(body);
      if (body.json !== undefined) {
        if (!headers['Content-Type'] && !headers['content-type']) headers['Content-Type'] = 'application/json';
        return JSON.stringify(body.json);
      }
      if (body.form) {
        if (!headers['Content-Type'] && !headers['content-type']) headers['Content-Type'] = 'application/x-www-form-urlencoded';
        return encodeForm(body.form);
      }
      return String(body);
    }

    function nativeFetch(url, options) {
      return Promise.resolve().then(function () {
        return fetch(url, options);
      }).then(function (response) {
        if (response && typeof response.text === 'function') {
          return response.text().then(function (text) {
            var headers = {};
            if (response.headers && typeof response.headers.forEach === 'function') {
              response.headers.forEach(function (value, key) { headers[String(key).toLowerCase()] = value; });
            } else if (response.headers) {
              for (var key in response.headers) headers[String(key).toLowerCase()] = response.headers[key];
            }
            return {
              status: typeof response.status === 'number' ? response.status : 0,
              url: response.url || url,
              headers: headers,
              body: text == null ? '' : String(text),
            };
          });
        }
        var plain = response || {};
        var plainHeaders = {};
        if (plain.headers) {
          for (var name in plain.headers) plainHeaders[String(name).toLowerCase()] = plain.headers[name];
        }
        return {
          status: typeof plain.status === 'number' ? plain.status : 0,
          url: plain.url || url,
          headers: plainHeaders,
          body: plain.body == null ? '' : String(plain.body),
        };
      });
    }

    function httpFetch(request) {
      var options = request || {};
      var method = String(options.method || 'GET').toUpperCase();
      var url = appendQuery(String(options.url || ''), options.query);
      if (!/^https?:\/\//i.test(url)) throw pluginError('INVALID_ARGUMENT', '请求地址无效');
      var headers = {};
      for (var name in headerDefaults) {
        if (Object.prototype.hasOwnProperty.call(headerDefaults, name)) headers[name] = String(headerDefaults[name]);
      }
      if (options.headers) {
        for (var key in options.headers) {
          if (Object.prototype.hasOwnProperty.call(options.headers, key)) headers[key] = String(options.headers[key]);
        }
      }
      if (options.credentials !== 'omit') {
        var cookie = cookieHeader(url);
        if (cookie && !headers['Cookie'] && !headers['cookie']) headers['Cookie'] = cookie;
      }
      var body = method === 'GET' || method === 'HEAD' ? '' : requestBody(options.body, headers);
      var timeoutMs = Math.max(1000, Math.min(30000, Number(options.timeoutMs) || 15000));
      return nativeFetch(url, {
        method: method,
        headers: headers,
        body: body || undefined,
        timeoutMs: timeoutMs,
        redirect: options.redirect || 'follow',
      }).then(function (response) {
        storeCookies(url, response.headers);
        var type = options.responseType || 'text';
        var data;
        if (type === 'json') {
          try {
            data = response.body ? JSON.parse(response.body) : null;
          } catch (error) {
            throw pluginError('UPSTREAM_CHANGED', '接口返回的不是合法 JSON');
          }
        } else if (type === 'bytes') {
          data = bytesFromLatin1(response.body);
        } else {
          data = response.body;
        }
        return {
          status: response.status,
          ok: response.status >= 200 && response.status < 300,
          url: response.url || url,
          headers: response.headers || {},
          setCookies: [],
          data: data,
          fromCache: false,
        };
      }).catch(function (error) {
        if (error && error.code) throw error;
        var message = error && error.message ? String(error.message) : String(error);
        if (/CANCELLED|cancelled/i.test(message)) throw pluginError('CANCELLED', '请求已取消');
        throw pluginError('NETWORK', '网络请求失败：' + message);
      });
    }

    function storageKey(key) {
      return String(key == null ? '' : key);
    }

    function storageGet(key) {
      var entry = state.storage[storageKey(key)];
      if (!entry) return Promise.resolve(undefined);
      if (entry.expires && entry.expires <= Date.now()) {
        delete state.storage[storageKey(key)];
        return Promise.resolve(undefined);
      }
      return Promise.resolve(entry.value);
    }

    function storageSet(key, value, options) {
      var ttl = options && options.ttlSec ? Number(options.ttlSec) : 0;
      state.storage[storageKey(key)] = { value: value, expires: ttl > 0 ? Date.now() + ttl * 1000 : 0 };
      return Promise.resolve();
    }

    return {
      PluginError: pluginError,
      env: {
        protocol: '1.0.0',
        app: { name: 'guoapp', version: '1.0.0' },
        plugin: { id: String(meta && meta.id || ''), version: String(meta && meta.version || '1.0.0') },
        platform: 'android',
        locale: 'zh-CN',
        features: [],
        media: { codecs: ['h264'], formats: ['hls', 'progressive'] },
      },
      endpoint: endpoint,
      http: { fetch: httpFetch },
      cookies: {
        get: function (params) {
          var address = params && params.url;
          var key = cookieKey(address);
          var jar = state.cookies[key] || {};
          var rows = [];
          for (var name in jar) if (Object.prototype.hasOwnProperty.call(jar, name)) rows.push({ name: name, value: jar[name] });
          return Promise.resolve(rows);
        },
        set: function (params) {
          var address = params && params.url;
          var cookie = params && params.cookie;
          if (cookie && cookie.name) {
            var key = cookieKey(address);
            var jar = state.cookies[key] || (state.cookies[key] = {});
            jar[cookie.name] = cookie.value == null ? '' : String(cookie.value);
          }
          return Promise.resolve();
        },
        clear: function (params) {
          var address = params && params.url;
          if (address) delete state.cookies[cookieKey(address)];
          else state.cookies = {};
          return Promise.resolve();
        },
      },
      storage: {
        get: storageGet,
        set: storageSet,
        delete: function (key) { delete state.storage[storageKey(key)]; return Promise.resolve(); },
        keys: function (prefix) {
          var out = [], head = prefix ? String(prefix) : '';
          for (var key in state.storage) {
            if (Object.prototype.hasOwnProperty.call(state.storage, key) && key.indexOf(head) === 0) out.push(key);
          }
          return Promise.resolve(out);
        },
        clear: function () { state.storage = {}; return Promise.resolve(); },
      },
      crypto: {
        digest: digest,
        hmac: hmac,
        aesEncrypt: aesEncrypt,
        aesDecrypt: aesDecrypt,
        randomBytes: randomBytes,
        randomUUID: randomUUID,
        rsaEncrypt: function () { throw pluginError('UNSUPPORTED', '暂不支持 RSA 加密'); },
      },
      codec: {
        base64Encode: base64Encode,
        base64Decode: base64Decode,
        hexEncode: hexEncode,
        hexDecode: hexDecode,
        utf8Encode: utf8Encode,
        utf8Decode: utf8Decode,
        decodeText: function (data) { return utf8Decode(data); },
      },
      html: {
        parse: function (html) { return makeNode(parseHtmlText(html)); },
      },
      settings: {
        get: function (key) { return state.settings[key]; },
        getAll: function () { return state.settings; },
      },
      log: {
        debug: function () {}, info: function () {}, warn: function () {}, error: function () {},
      },
      webview: {
        open: function () { return Promise.reject(pluginError('UNSUPPORTED', '网页登录暂不支持')); },
      },
    };
  }

  // ---------------------------------------------------------------- 与宿主对接

  function packId(payload) {
    try {
      return 'hpp_' + base64Encode(JSON.stringify(payload), { urlSafe: true, pad: false });
    } catch (error) {
      return '';
    }
  }

  function unpackId(text) {
    var raw = String(text == null ? '' : text).trim();
    if (raw.indexOf('hpp_') !== 0) return null;
    try {
      var json = utf8Decode(base64Decode(raw.slice(4)));
      var payload = JSON.parse(json);
      return payload && typeof payload === 'object' ? payload : null;
    } catch (error) {
      return null;
    }
  }

  function coverOf(value) {
    if (!value) return '';
    if (typeof value === 'string') return value;
    if (typeof value === 'object' && value.url) return String(value.url);
    return '';
  }

  function sanitizeLabel(text) {
    return String(text == null ? '' : text).replace(/[$#]/g, ' ').replace(/\s+/g, ' ').trim();
  }

  function mount(meta, factory) {
    var state = {
      plugin: null,
      endpoint: null,
      cookies: {},
      storage: {},
      // HPP 的分页是游标式：第一页不传游标，后续页用上一页的 next。
      cursors: {},
      settings: settingsDefaults(meta),
    };
    // 分类 / 首页分区只取一次：既省请求，也让「分类 ID 兜底」有据可依。
    var categoriesCache = { promise: null };
    var sectionsCache = { promise: null };
    var hg = createHg(meta, state);
    var readyPromise = null;

    function ready() {
      if (!readyPromise) {
        readyPromise = Promise.resolve().then(function () {
          return factory(hg);
        }).then(function (plugin) {
          state.plugin = plugin || {};
          return state.plugin;
        }).then(function (plugin) {
          if (plugin.endpoints && typeof plugin.endpoints.list === 'function') {
            return Promise.resolve(plugin.endpoints.list({ refresh: false }, callContext())).then(function (rows) {
              var list = rows && rows.items ? rows.items : rows;
              if (Object.prototype.toString.call(list) === '[object Array]' && list.length) {
                var first = list[0] || {};
                if (first.url) state.endpoint = { id: String(first.id || 'main'), label: String(first.label || ''), url: String(first.url) };
              }
              return plugin;
            }).catch(function () { return plugin; });
          }
          return plugin;
        });
      }
      return readyPromise;
    }

    function withPlugin(run) {
      return ready().then(function (plugin) { return run(plugin); });
    }

    // 把沙箱的页码翻成 HPP 的游标：第 1 页不带游标，往后沿用上一页的 next。
    function cursorFor(key, page) {
      if (page <= 1) {
        delete state.cursors[key];
        return undefined;
      }
      var chain = state.cursors[key];
      if (chain && chain.page === page - 1 && chain.next) return chain.next;
      // 跳页或链条断了（比如换分类后再回来），只能从第一页重来。
      delete state.cursors[key];
      return undefined;
    }

    function rememberCursor(key, page, next) {
      if (next) state.cursors[key] = { page: page, next: next };
      else delete state.cursors[key];
    }

    function cached(slot, loader) {
      if (!slot.promise) {
        slot.promise = Promise.resolve().then(loader).then(function (value) {
          return value;
        }, function (error) {
          // 失败不缓存，下次进页面还能重试。
          slot.promise = null;
          throw error;
        });
      }
      return slot.promise;
    }

    // 分类可能是树形：父节点（如 avjb 的「精选」、xx9 的 p: 分组）只作分组，
    // 直接按父节点取列表会得到空数组。这里拍平成叶子，父节点不再单独成页签。
    function flattenCategories(rows) {
      var out = [];
      function walk(list) {
        for (var i = 0; i < list.length; i++) {
          var row = list[i] || {};
          var children = row.children;
          if (Object.prototype.toString.call(children) === '[object Array]' && children.length) {
            walk(children);
            continue;
          }
          if (row.id == null || row.id === '') continue;
          out.push(row);
        }
      }
      walk(rows);
      return out;
    }

    function categoriesOf(plugin) {
      return cached(categoriesCache, function () {
        if (!(plugin.catalog && typeof plugin.catalog.getCategories === 'function')) return [];
        return Promise.resolve(plugin.catalog.getCategories({}, callContext())).then(function (rows) {
          var list = rows && rows.items ? rows.items : rows;
          if (Object.prototype.toString.call(list) !== '[object Array]') return [];
          return flattenCategories(list);
        });
      });
    }

    function sectionsOf(plugin) {
      return cached(sectionsCache, function () {
        if (!(plugin.home && typeof plugin.home.getSections === 'function')) return [];
        return Promise.resolve(plugin.home.getSections({}, callContext())).then(function (page) {
          return pageOf(page).items;
        });
      });
    }

    // 应用会在分类前插一个「全部」页签，它的 id 是空串。直接把空串传给插件，
    // dapian / kanmovie 这类会判「分类 ID 无效」。这里退回插件的第一个分类。
    function pickId(rows, tid) {
      var wanted = String(tid == null ? '' : tid).trim();
      if (wanted) {
        for (var i = 0; i < rows.length; i++) {
          if (rows[i] && String(rows[i].id) === wanted) return wanted;
        }
      }
      if (rows.length && rows[0] && rows[0].id != null) return String(rows[0].id);
      return wanted;
    }

    function pageOf(result) {
      var page = result || {};
      var items = Object.prototype.toString.call(page.items) === '[object Array]' ? page.items : [];
      return { items: items, next: page.next == null ? null : page.next };
    }

    function listRows(items) {
      var rows = [];
      for (var i = 0; i < items.length; i++) {
        var item = items[i];
        if (!item || item.id == null || !item.title) continue;
        var row = {
          vod_id: String(item.id),
          vod_name: String(item.title),
        };
        var cover = coverOf(item.cover);
        if (cover) row.vod_pic = cover;
        if (item.description) row.vod_content = String(item.description);
        if (item.tags && item.tags.length) row.vod_tag = item.tags.slice(0, 10).join(',');
        if (item.score) row.vod_score = String(item.score);
        if (item.badge) row.vod_remarks = String(item.badge);
        if (item.episodeCount) row.vod_episodes = item.episodeCount;
        if (item.type) row.vod_category = '';
        rows.push(row);
      }
      return rows;
    }

    var spider = {
      meta: {
        id: String(meta && meta.id ? meta.id : 'hpp'),
        name: String(meta && meta.name ? meta.name : 'HGhub 源'),
        version: String(meta && meta.version ? meta.version : '1.0.0'),
        author: String(meta && meta.author ? meta.author : ''),
        description: String(meta && meta.description ? meta.description : ''),
        type: 'video',
        features: ['search', 'categories'],
      },

      home: function () {
        return withPlugin(function (plugin) {
          if (plugin.catalog && typeof plugin.catalog.getCategories === 'function') {
            return categoriesOf(plugin).then(function (rows) {
              var classes = [];
              for (var i = 0; i < rows.length; i++) {
                var row = rows[i] || {};
                if (!row.id) continue;
                classes.push({ type_id: String(row.id), type_name: String(row.label || row.name || row.id) });
              }
              return { class: classes, filters: {} };
            });
          }
          if (plugin.home && typeof plugin.home.getSections === 'function') {
            return sectionsOf(plugin).then(function (items) {
              var classes = [];
              for (var i = 0; i < items.length; i++) {
                var section = items[i] || {};
                if (!section.id) continue;
                classes.push({ type_id: String(section.id), type_name: String(section.title || section.id) });
              }
              return { class: classes, filters: {} };
            });
          }
          return { class: [], filters: {} };
        });
      },

      category: function (tid, page) {
        var current = Math.max(1, parseInt(page, 10) || 1);
        return withPlugin(function (plugin) {
          if (plugin.catalog && typeof plugin.catalog.list === 'function') {
            return categoriesOf(plugin).then(function (rows) {
              var id = pickId(rows, tid);
              var listKey = 'c:' + id;
              var listCursor = cursorFor(listKey, current);
              return Promise.resolve(plugin.catalog.list({ categoryId: id, cursor: listCursor, limit: 30 }, callContext())).then(function (result) {
                var pageData = pageOf(result);
                rememberCursor(listKey, current, pageData.next);
                return {
                  list: listRows(pageData.items),
                  page: current,
                  pagecount: pageData.next ? current + 1 : current,
                  limit: 30,
                };
              });
            });
          }
          if (plugin.home && typeof plugin.home.listSection === 'function') {
            return sectionsOf(plugin).then(function (rows) {
              var id = pickId(rows, tid);
              var sectionKey = 'h:' + id;
              var sectionCursor = cursorFor(sectionKey, current);
              return Promise.resolve(plugin.home.listSection({ sectionId: id, cursor: sectionCursor, limit: 30 }, callContext())).then(function (result) {
                var pageData = pageOf(result);
                rememberCursor(sectionKey, current, pageData.next);
                return {
                  list: listRows(pageData.items),
                  page: current,
                  pagecount: pageData.next ? current + 1 : current,
                  limit: 30,
                };
              });
            });
          }
          return { list: [], page: current, pagecount: current, limit: 30 };
        });
      },

      search: function (keyword, quick, page) {
        var current = Math.max(1, parseInt(page, 10) || 1);
        var query = String(keyword == null ? '' : keyword).trim();
        if (!query) return { list: [], page: current, pagecount: current };
        return withPlugin(function (plugin) {
          if (!plugin.search || typeof plugin.search.search !== 'function') {
            return { list: [], page: current, pagecount: current };
          }
          var searchKey = 's:' + query;
          var searchCursor = cursorFor(searchKey, current);
          return Promise.resolve(plugin.search.search({ query: query, cursor: searchCursor, limit: 30 }, callContext())).then(function (result) {
            var pageData = pageOf(result);
            rememberCursor(searchKey, current, pageData.next);
            return {
              list: listRows(pageData.items),
              page: current,
              pagecount: pageData.next ? current + 1 : current,
              limit: 30,
            };
          });
        });
      },

      detail: function (id) {
        var mediaId = String(id == null ? '' : id);
        return withPlugin(function (plugin) {
          if (!plugin.media || typeof plugin.media.getDetail !== 'function') {
            throw pluginError('UNSUPPORTED', '该来源没有详情能力');
          }
          return Promise.resolve(plugin.media.getDetail({ id: mediaId }, callContext())).then(function (detail) {
            var item = detail || {};
            var playlists = Object.prototype.toString.call(item.playlists) === '[object Array]' ? item.playlists : [];
            var froms = [], urls = [], count = 0;
            for (var i = 0; i < playlists.length; i++) {
              var playlist = playlists[i] || {};
              var episodes = Object.prototype.toString.call(playlist.episodes) === '[object Array]' ? playlist.episodes : [];
              var parts = [];
              for (var j = 0; j < episodes.length; j++) {
                var episode = episodes[j] || {};
                if (episode.id == null) continue;
                var label = sanitizeLabel(episode.label || episode.title || String(episode.index || j + 1));
                var packed = packId({ m: String(item.id != null ? item.id : mediaId), p: String(playlist.id || ''), e: String(episode.id) });
                if (!packed) continue;
                parts.push(label + '$' + packed);
              }
              if (!parts.length) continue;
              froms.push(sanitizeLabel(playlist.label || ('线路 ' + (froms.length + 1))));
              urls.push(parts.join('#'));
              count += parts.length;
            }
            if (!urls.length) throw pluginError('CONTENT_LOCKED', '这个来源没有返回可播放的分集');
            var vod = {
              vod_id: String(item.id != null ? item.id : mediaId),
              vod_name: String(item.title || mediaId),
              vod_content: String(item.description || ''),
              vod_play_from: froms.join('$$$'),
              vod_play_url: urls.join('$$$'),
              vod_episodes: count,
            };
            var cover = coverOf(item.cover);
            if (cover) vod.vod_pic = cover;
            if (item.tags && item.tags.length) vod.vod_tag = item.tags.slice(0, 10).join(',');
            if (item.score) vod.vod_score = String(item.score);
            return { vod: vod };
          });
        });
      },

      play: function (flag, id) {
        var payload = unpackId(id);
        if (!payload) {
          return Promise.reject(pluginError('INVALID_ARGUMENT', '播放参数已失效，请重新打开详情'));
        }
        return withPlugin(function (plugin) {
          if (!plugin.media || typeof plugin.media.resolvePlayback !== 'function') {
            throw pluginError('UNSUPPORTED', '该来源没有播放能力');
          }
          return Promise.resolve(plugin.media.resolvePlayback({
            mediaId: String(payload.m || ''),
            episodeId: String(payload.e || ''),
            playlistId: payload.p ? String(payload.p) : undefined,
            reason: 'play',
            codecs: ['h264'],
          }, callContext())).then(function (info) {
            var streams = info && Object.prototype.toString.call(info.streams) === '[object Array]' ? info.streams : [];
            var stream = null;
            for (var i = 0; i < streams.length; i++) {
              var row = streams[i] || {};
              if (!row.url) continue;
              if (!row.kind || row.kind === 'media') { stream = row; break; }
            }
            if (!stream) {
              for (var j = 0; j < streams.length; j++) {
                if (streams[j] && streams[j].kind === 'page') {
                  throw pluginError('UNSUPPORTED', '该线路只能在网页里播放，沙箱暂不支持');
                }
                if (streams[j] && streams[j].kind === 'external') {
                  throw pluginError('CONTENT_LOCKED', '该线路需要跳转到外部应用播放');
                }
              }
              throw pluginError('CONTENT_LOCKED', '这个来源暂时没有可播放的地址');
            }
            var header = {};
            if (stream.headers) {
              for (var name in stream.headers) if (Object.prototype.hasOwnProperty.call(stream.headers, name)) header[name] = String(stream.headers[name]);
            }
            return {
              parse: 0,
              url: String(stream.url),
              header: header,
              quality: Number(stream.height) || 0,
              qualities: Number(stream.height) ? [Number(stream.height)] : [],
              expiresAt: Number(info.expiresAt) || 0,
              danmakuId: '',
            };
          });
        });
      },
    };

    return spider;
  }

  return mount;
})();
