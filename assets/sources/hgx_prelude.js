// HGhubX v1（hghubx 源包）在 JS 沙箱里的宿主实现。
//
// 沙箱只认 CatPaw 的 `spider` 契约（`meta/home/category/detail/play/search`，
// 返回 `vod_*` 字段）。HGhubX 插件是 CommonJS：`module.exports = { home, search,
// detail, playback, … }`，通过 `host.fetch / host.htmlQuery / host.crypto /
// host.storage` 访问上游，返回 `{items, pagination}` 这类结构化数据。
//
// 这里补两件事：
//
// 1. `host` 对象——把沙箱已有能力（Dart 侧代发的 fetch、纯前端 HTML 解析、
//    内存存储）按 HGhubX v1 的入参/返回形状包一层；加密部分（P-256 ECDH +
//    HKDF-SHA256 + AES-256-GCM）在沙箱内实现，Host 不需要参与。
// 2. `__hgxMount`——把插件的能力命名空间翻译成 `spider`：分类来自
//    `manifest.catalog`，卡片映射成 `vod_*`，分集编号用 `<影片ID>_<集号>`
//    传给 `play`。
//
// 语言级别：只用 `var` / `function` / `async`，不依赖模板字符串与 BigInt
// 之类的语法糖（应用内嵌的 QuickJS 精简构建没有 BigInt），QuickJS 与
// JavaScriptCore 都能跑。

// ---------------------------------------------------------------- 编码

var __HGX_B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
var __HGX_HEX = '0123456789abcdef';

function __hgxUtf8Encode(text) {
  var s = String(text == null ? '' : text);
  var out = [];
  for (var i = 0; i < s.length; i++) {
    var c = s.charCodeAt(i);
    if (c < 0x80) {
      out.push(c);
    } else if (c < 0x800) {
      out.push(0xc0 | (c >> 6), 0x80 | (c & 63));
    } else if (c >= 0xd800 && c <= 0xdbff && i + 1 < s.length) {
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

function __hgxToBytes(value) {
  if (value == null) return new Uint8Array(0);
  if (value instanceof Uint8Array) return value;
  if (typeof value === 'string') return __hgxUtf8Encode(value);
  if (value && value.buffer instanceof ArrayBuffer) {
    return new Uint8Array(value.buffer, value.byteOffset || 0, value.byteLength);
  }
  if (typeof value.length === 'number') {
    var out = new Uint8Array(value.length);
    for (var i = 0; i < value.length; i++) out[i] = value[i] & 0xff;
    return out;
  }
  return __hgxUtf8Encode(String(value));
}

function __hgxUtf8Decode(value) {
  var b = __hgxToBytes(value);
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

function __hgxB64Encode(value, urlSafe, pad) {
  var bytes = typeof value === 'string' ? __hgxUtf8Encode(value) : __hgxToBytes(value);
  var out = '';
  var i = 0;
  for (; i + 2 < bytes.length; i += 3) {
    var n = (bytes[i] << 16) | (bytes[i + 1] << 8) | bytes[i + 2];
    out += __HGX_B64[(n >> 18) & 63] + __HGX_B64[(n >> 12) & 63] + __HGX_B64[(n >> 6) & 63] + __HGX_B64[n & 63];
  }
  var rest = bytes.length - i;
  if (rest === 1) {
    var one = bytes[i] << 16;
    out += __HGX_B64[(one >> 18) & 63] + __HGX_B64[(one >> 12) & 63] + '==';
  } else if (rest === 2) {
    var two = (bytes[i] << 16) | (bytes[i + 1] << 8);
    out += __HGX_B64[(two >> 18) & 63] + __HGX_B64[(two >> 12) & 63] + __HGX_B64[(two >> 6) & 63] + '=';
  }
  if (urlSafe) out = out.replace(/\+/g, '-').replace(/\//g, '_');
  if (pad === false) out = out.replace(/=+$/, '');
  return out;
}

function __hgxB64Decode(text) {
  var s = String(text == null ? '' : text).replace(/[\r\n\s]/g, '').replace(/-/g, '+').replace(/_/g, '/');
  if (!s) return new Uint8Array(0);
  while (s.length % 4 !== 0) s += '=';
  var out = [];
  for (var i = 0; i < s.length; i += 4) {
    var c0 = __HGX_B64.indexOf(s.charAt(i));
    var c1 = __HGX_B64.indexOf(s.charAt(i + 1));
    var c2 = __HGX_B64.indexOf(s.charAt(i + 2));
    var c3 = __HGX_B64.indexOf(s.charAt(i + 3));
    if (c0 < 0 || c1 < 0) break;
    out.push(((c0 << 2) | (c1 >> 4)) & 0xff);
    if (c2 >= 0) out.push(((c1 << 4) | (c2 >> 2)) & 0xff);
    if (c3 >= 0) out.push(((c2 << 6) | c3) & 0xff);
  }
  return new Uint8Array(out);
}

function __hgxHexEncode(value) {
  var bytes = typeof value === 'string' ? __hgxUtf8Encode(value) : __hgxToBytes(value);
  var out = '';
  for (var i = 0; i < bytes.length; i++) {
    out += __HGX_HEX.charAt((bytes[i] >> 4) & 15) + __HGX_HEX.charAt(bytes[i] & 15);
  }
  return out;
}

function __hgxHexDecode(text) {
  var s = String(text == null ? '' : text).replace(/[^0-9a-fA-F]/g, '');
  if (s.length % 2 === 1) s = s.slice(0, -1);
  var out = new Uint8Array(s.length / 2);
  for (var i = 0; i < out.length; i++) out[i] = parseInt(s.substr(i * 2, 2), 16);
  return out;
}

// ---------------------------------------------------------------- 随机数

// 宿主每次调用前会把一段新的熵写进 __hgxEntropy；用 SHA-256 做一次
// 混合，避免只靠 Math.random 生成 ECDH 私钥。
var __hgxRandomPool = null;

function __hgxSeed() {
  var material = '';
  try {
    material = String(globalThis.__hgxEntropy || '');
  } catch (_) {
    material = '';
  }
  var salt = String(Date.now()) + ':' + String(Math.random()) + ':' + material;
  var mixed = __hgxSha256(__hgxUtf8Encode(salt));
  var bytes = new Uint8Array(32);
  for (var i = 0; i < 32; i++) bytes[i] = mixed[i] ^ (Math.floor(Math.random() * 256) & 0xff);
  __hgxRandomPool = bytes;
  __hgxRandomPos = 0;
}

var __hgxRandomPos = 32;

function __hgxRandomBytes(size) {
  var n = Math.max(0, Math.min(65536, size | 0));
  var out = new Uint8Array(n);
  for (var i = 0; i < n; i++) {
    if (__hgxRandomPool == null || __hgxRandomPos >= 32) {
      __hgxSeed();
    }
    out[i] = __hgxRandomPool[__hgxRandomPos++];
  }
  return out;
}

// ---------------------------------------------------------------- 摘要

function __hgxRotr(x, n) {
  return (x >>> n) | (x << (32 - n));
}

var __HGX_SHA256_K = [
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
];

function __hgxSha256(value) {
  var bytes = __hgxToBytes(value);
  var length = bytes.length;
  var padded = new Uint8Array((((length + 8) >> 6) + 1) << 6);
  padded.set(bytes);
  padded[length] = 0x80;
  var bits = length * 8;
  for (var i = 0; i < 8; i++) {
    var shift = 8 * (7 - i);
    padded[padded.length - 8 + i] = shift >= 32
      ? Math.floor(bits / Math.pow(2, shift)) & 0xff
      : (bits >>> shift) & 0xff;
  }
  var h = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19];
  var w = new Array(64);
  for (var offset = 0; offset < padded.length; offset += 64) {
    for (var j = 0; j < 16; j++) {
      w[j] = (padded[offset + j * 4] << 24) | (padded[offset + j * 4 + 1] << 16) |
        (padded[offset + j * 4 + 2] << 8) | padded[offset + j * 4 + 3];
    }
    for (var t = 16; t < 64; t++) {
      var s0 = __hgxRotr(w[t - 15], 7) ^ __hgxRotr(w[t - 15], 18) ^ (w[t - 15] >>> 3);
      var s1 = __hgxRotr(w[t - 2], 17) ^ __hgxRotr(w[t - 2], 19) ^ (w[t - 2] >>> 10);
      w[t] = (w[t - 16] + s0 + w[t - 7] + s1) | 0;
    }
    var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7];
    for (var step = 0; step < 64; step++) {
      var S1 = __hgxRotr(e, 6) ^ __hgxRotr(e, 11) ^ __hgxRotr(e, 25);
      var ch = (e & f) ^ (~e & g);
      var temp1 = (hh + S1 + ch + __HGX_SHA256_K[step] + w[step]) | 0;
      var S0 = __hgxRotr(a, 2) ^ __hgxRotr(a, 13) ^ __hgxRotr(a, 22);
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
    for (var k = 0; k < 4; k++) out[index * 4 + k] = (h[index] >>> (8 * (3 - k))) & 0xff;
  }
  return out;
}

function __hgxHmacSha256(key, data) {
  var k = __hgxToBytes(key);
  if (k.length > 64) k = __hgxSha256(k);
  var padded = new Uint8Array(64);
  padded.set(k);
  var body = __hgxToBytes(data);
  var inner = new Uint8Array(64 + body.length);
  var outer = new Uint8Array(64);
  for (var i = 0; i < 64; i++) {
    inner[i] = padded[i] ^ 0x36;
    outer[i] = padded[i] ^ 0x5c;
  }
  inner.set(body, 64);
  var innerHash = __hgxSha256(inner);
  var combined = new Uint8Array(64 + innerHash.length);
  combined.set(outer);
  combined.set(innerHash, 64);
  return __hgxSha256(combined);
}

// HKDF-SHA256（RFC 5869）：extract 用 salt，expand 用 info，输出 32 字节。
function __hgxHkdf32(salt, ikm, info) {
  var prk = __hgxHmacSha256(salt, ikm);
  var infoBytes = __hgxUtf8Encode(info);
  var block = new Uint8Array(infoBytes.length + 1);
  block.set(infoBytes, 0);
  block[infoBytes.length] = 1;
  return __hgxHmacSha256(prk, block);
}

// ---------------------------------------------------------------- AES-GCM

var __HGX_SBOX = null;

function __hgxAesMul(a, b) {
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

function __hgxAesInit() {
  if (__HGX_SBOX) return;
  __HGX_SBOX = new Array(256);
  var exp = new Array(512);
  var log = new Array(256);
  var value = 1;
  for (var i = 0; i < 255; i++) {
    exp[i] = value;
    log[value] = i;
    value = __hgxAesMul(value, 3);
  }
  for (var k = 0; k < 255; k++) exp[255 + k] = exp[k];
  for (var a = 0; a < 256; a++) {
    var inv = a === 0 ? 0 : exp[(255 - log[a]) % 255];
    var s = inv;
    for (var r = 1; r <= 4; r++) {
      s ^= ((inv << r) | (inv >>> (8 - r))) & 0xff;
    }
    __HGX_SBOX[a] = (s ^ 0x63) & 0xff;
  }
  __HGX_SBOX[0] = 0x63;
}

function __hgxAesExpand(key) {
  __hgxAesInit();
  var nk = key.length / 4;
  var rounds = nk + 6;
  var words = new Array(4 * (rounds + 1));
  var i;
  for (i = 0; i < nk; i++) words[i] = [key[4 * i], key[4 * i + 1], key[4 * i + 2], key[4 * i + 3]];
  var rcon = 1;
  for (var idx = nk; idx < 4 * (rounds + 1); idx++) {
    var temp = words[idx - 1].slice();
    if (idx % nk === 0) {
      temp = [
        __HGX_SBOX[temp[1]] ^ rcon,
        __HGX_SBOX[temp[2]],
        __HGX_SBOX[temp[3]],
        __HGX_SBOX[temp[0]],
      ];
      rcon = __hgxAesMul(rcon, 2);
    } else if (nk > 6 && idx % nk === 4) {
      temp = [__HGX_SBOX[temp[0]], __HGX_SBOX[temp[1]], __HGX_SBOX[temp[2]], __HGX_SBOX[temp[3]]];
    }
    words[idx] = [
      words[idx - nk][0] ^ temp[0],
      words[idx - nk][1] ^ temp[1],
      words[idx - nk][2] ^ temp[2],
      words[idx - nk][3] ^ temp[3],
    ];
  }
  return { words: words, rounds: rounds };
}

function __hgxAesEncryptBlock(expanded, block) {
  var state = block.slice();
  var words = expanded.words;
  var round, c, i;
  for (c = 0; c < 4; c++) {
    var w0 = words[c];
    state[c * 4] ^= w0[0];
    state[c * 4 + 1] ^= w0[1];
    state[c * 4 + 2] ^= w0[2];
    state[c * 4 + 3] ^= w0[3];
  }
  for (round = 1; round <= expanded.rounds; round++) {
    for (i = 0; i < 16; i++) state[i] = __HGX_SBOX[state[i]];
    var shifted = state.slice();
    for (var r = 1; r < 4; r++) {
      for (c = 0; c < 4; c++) state[c * 4 + r] = shifted[((c + r) % 4) * 4 + r];
    }
    if (round !== expanded.rounds) {
      for (c = 0; c < 4; c++) {
        var a0 = state[c * 4], a1 = state[c * 4 + 1], a2 = state[c * 4 + 2], a3 = state[c * 4 + 3];
        state[c * 4] = __hgxAesMul(a0, 2) ^ __hgxAesMul(a1, 3) ^ a2 ^ a3;
        state[c * 4 + 1] = a0 ^ __hgxAesMul(a1, 2) ^ __hgxAesMul(a2, 3) ^ a3;
        state[c * 4 + 2] = a0 ^ a1 ^ __hgxAesMul(a2, 2) ^ __hgxAesMul(a3, 3);
        state[c * 4 + 3] = __hgxAesMul(a0, 3) ^ a1 ^ a2 ^ __hgxAesMul(a3, 2);
      }
    }
    for (c = 0; c < 4; c++) {
      var w = words[round * 4 + c];
      state[c * 4] ^= w[0];
      state[c * 4 + 1] ^= w[1];
      state[c * 4 + 2] ^= w[2];
      state[c * 4 + 3] ^= w[3];
    }
  }
  return state;
}

// GCM 的计数器块是 4 个 32 位字，先摊平成 16 字节再走标准块加密。
function __hgxAesEncryptWords(expanded, words) {
  var block = new Array(16);
  for (var c = 0; c < 4; c++) {
    var w = words[c] >>> 0;
    block[c * 4] = (w >>> 24) & 0xff;
    block[c * 4 + 1] = (w >>> 16) & 0xff;
    block[c * 4 + 2] = (w >>> 8) & 0xff;
    block[c * 4 + 3] = w & 0xff;
  }
  return __hgxAesEncryptBlock(expanded, block);
}

// GF(2^128) 乘法：GCM 的认证就靠它。
// 128 位块用 4 个 32 位字表示（大端），不依赖 BigInt——应用内嵌的 JS 引擎
// 没有 BigInt 全局对象（QuickJS 精简构建），一碰就是 ReferenceError。

function __hgxWordsOf(bytes, offset) {
  return [
    (((bytes[offset] & 0xff) << 24) |
      ((bytes[offset + 1] & 0xff) << 16) |
      ((bytes[offset + 2] & 0xff) << 8) |
      (bytes[offset + 3] & 0xff)) >>> 0,
    (((bytes[offset + 4] & 0xff) << 24) |
      ((bytes[offset + 5] & 0xff) << 16) |
      ((bytes[offset + 6] & 0xff) << 8) |
      (bytes[offset + 7] & 0xff)) >>> 0,
    (((bytes[offset + 8] & 0xff) << 24) |
      ((bytes[offset + 9] & 0xff) << 16) |
      ((bytes[offset + 10] & 0xff) << 8) |
      (bytes[offset + 11] & 0xff)) >>> 0,
    (((bytes[offset + 12] & 0xff) << 24) |
      ((bytes[offset + 13] & 0xff) << 16) |
      ((bytes[offset + 14] & 0xff) << 8) |
      (bytes[offset + 15] & 0xff)) >>> 0,
  ];
}

function __hgxWordsToBytes(words, out, offset) {
  for (var i = 0; i < 4; i++) {
    var w = words[i];
    out[offset + i * 4] = (w >>> 24) & 0xff;
    out[offset + i * 4 + 1] = (w >>> 16) & 0xff;
    out[offset + i * 4 + 2] = (w >>> 8) & 0xff;
    out[offset + i * 4 + 3] = w & 0xff;
  }
}

function __hgxWordsXor(a, b) {
  return [
    (a[0] ^ b[0]) >>> 0,
    (a[1] ^ b[1]) >>> 0,
    (a[2] ^ b[2]) >>> 0,
    (a[3] ^ b[3]) >>> 0,
  ];
}

// 逐位乘法：R = 0xe1 << 120，等价于 x*0x87 的最高字节。
function __hgxGfMulWords(x, y) {
  var z0 = 0;
  var z1 = 0;
  var z2 = 0;
  var z3 = 0;
  var v0 = y[0] >>> 0;
  var v1 = y[1] >>> 0;
  var v2 = y[2] >>> 0;
  var v3 = y[3] >>> 0;
  for (var i = 0; i < 128; i++) {
    if ((x[i >> 5] >>> (31 - (i & 31))) & 1) {
      z0 ^= v0;
      z1 ^= v1;
      z2 ^= v2;
      z3 ^= v3;
    }
    var carryBit = v3 & 1;
    v3 = ((v3 >>> 1) | ((v2 & 1) << 31)) >>> 0;
    v2 = ((v2 >>> 1) | ((v1 & 1) << 31)) >>> 0;
    v1 = ((v1 >>> 1) | ((v0 & 1) << 31)) >>> 0;
    v0 = (v0 >>> 1) >>> 0;
    if (carryBit) v0 = (v0 ^ 0xe1000000) >>> 0;
  }
  return [z0 >>> 0, z1 >>> 0, z2 >>> 0, z3 >>> 0];
}

function __hgxGhash(hashSubKey, aad, cipher) {
  var y = [0, 0, 0, 0];
  var i;
  var j;
  var words;
  for (i = 0; i + 16 <= aad.length; i += 16) {
    y = __hgxGfMulWords(__hgxWordsXor(y, __hgxWordsOf(aad, i)), hashSubKey);
  }
  if (i < aad.length) {
    var padded = new Uint8Array(16);
    padded.set(aad.subarray(i));
    y = __hgxGfMulWords(__hgxWordsXor(y, __hgxWordsOf(padded, 0)), hashSubKey);
  }
  for (i = 0; i + 16 <= cipher.length; i += 16) {
    y = __hgxGfMulWords(__hgxWordsXor(y, __hgxWordsOf(cipher, i)), hashSubKey);
  }
  if (i < cipher.length) {
    var tail = new Uint8Array(16);
    tail.set(cipher.subarray(i));
    y = __hgxGfMulWords(__hgxWordsXor(y, __hgxWordsOf(tail, 0)), hashSubKey);
  }
  // 长度块：高 64 位是 AAD 位数，低 64 位是密文位数，各自右对齐。
  var lengths = new Uint8Array(16);
  var aadBits = aad.length * 8;
  var cipherBits = cipher.length * 8;
  for (j = 0; j < 4; j++) {
    lengths[7 - j] = (aadBits >>> (8 * j)) & 0xff;
    lengths[15 - j] = (cipherBits >>> (8 * j)) & 0xff;
  }
  y = __hgxGfMulWords(__hgxWordsXor(y, __hgxWordsOf(lengths, 0)), hashSubKey);
  return y;
}

function __hgxGcmCtr(expanded, nonceWords, counter, input) {
  var out = new Uint8Array(input.length);
  var offset = 0;
  var value = counter;
  while (offset < input.length) {
    var block = [nonceWords[0], nonceWords[1], nonceWords[2], value];
    var stream = __hgxAesEncryptWords(expanded, block);
    for (var i = 0; i < 16 && offset < input.length; i++, offset++) {
      out[offset] = input[offset] ^ stream[i];
    }
    value = (value + 1) >>> 0;
  }
  return out;
}

function __hgxGcmNonceWords(nonce) {
  return [
    (nonce[0] << 24) | (nonce[1] << 16) | (nonce[2] << 8) | nonce[3],
    (nonce[4] << 24) | (nonce[5] << 16) | (nonce[6] << 8) | nonce[7],
    (nonce[8] << 24) | (nonce[9] << 16) | (nonce[10] << 8) | nonce[11],
  ];
}

function __hgxAesGcmEncrypt(keyBytes, nonce, plain, aad) {
  if (nonce.length !== 12) throw new Error('AES-GCM Nonce 必须为 12 字节');
  var expanded = __hgxAesExpand(keyBytes);
  var nonceWords = __hgxGcmNonceWords(nonce);
  var hashKey = __hgxWordsOf(__hgxAesEncryptWords(expanded, [0, 0, 0, 0]), 0);
  var cipher = __hgxGcmCtr(expanded, nonceWords, 2, plain);
  var s = __hgxGhash(hashKey, aad || new Uint8Array(0), cipher);
  var j0 = __hgxAesEncryptWords(expanded, [nonceWords[0], nonceWords[1], nonceWords[2], 1]);
  var tag = new Uint8Array(16);
  __hgxWordsToBytes(__hgxWordsXor(s, __hgxWordsOf(j0, 0)), tag, 0);
  var out = new Uint8Array(cipher.length + 16);
  out.set(cipher);
  out.set(tag, cipher.length);
  return out;
}

function __hgxAesGcmDecrypt(keyBytes, nonce, data, aad) {
  if (nonce.length !== 12) throw new Error('AES-GCM Nonce 必须为 12 字节');
  if (data.length < 16) throw new Error('AES-GCM 密文长度无效');
  var expanded = __hgxAesExpand(keyBytes);
  var nonceWords = __hgxGcmNonceWords(nonce);
  var hashKey = __hgxWordsOf(__hgxAesEncryptWords(expanded, [0, 0, 0, 0]), 0);
  var cipher = data.subarray(0, data.length - 16);
  var s = __hgxGhash(hashKey, aad || new Uint8Array(0), cipher);
  var j0 = __hgxAesEncryptWords(expanded, [nonceWords[0], nonceWords[1], nonceWords[2], 1]);
  var tag = new Uint8Array(16);
  __hgxWordsToBytes(__hgxWordsXor(s, __hgxWordsOf(j0, 0)), tag, 0);
  var diff = 0;
  for (var i = 0; i < 16; i++) diff |= tag[i] ^ data[data.length - 16 + i];
  if (diff !== 0) throw new Error('AES-256-GCM 解密校验失败');
  return __hgxGcmCtr(expanded, nonceWords, 2, cipher);
}

// ---------------------------------------------------------------- P-256 ECDH
//
// 同样不能依赖 BigInt，所以用 15 位小块（little-endian，18 个，共 270 位）自己
// 实现模 p 运算。选 15 位是因为两个小块相乘再累加恰好不超过 2^30，
// 全程可以停在 int32 里用 `&` / `>>>` 处理进位——比用 `%` 取模快好几倍，
// 进位也不会丢精度。模乘用 Montgomery（REDC），不需要大数除法。

var __hgxCurve = null;

// 15 位一块，18 块共 270 位：装得下 256 位的 p，加法也进不了位。
// 热循环里一律写字面量（32767 / 15 / 32768）：QuickJS 里全局变量查找和
// 变量位移都会把这段拖慢一个数量级。

function __hgxZeroLimbs() {
  var out = new Array(18);
  for (var i = 0; i < 18; i++) out[i] = 0;
  return out;
}

function __hgxLimbsIsZero(a) {
  for (var i = 0; i < 18; i++) {
    if (a[i] !== 0) return false;
  }
  return true;
}

function __hgxLimbsCmp(a, b) {
  for (var i = 17; i >= 0; i--) {
    if (a[i] !== b[i]) return a[i] > b[i] ? 1 : -1;
  }
  return 0;
}

function __hgxBytesToLimbs(bytes, offset) {
  var out = __hgxZeroLimbs();
  var limb = 0;
  var shift = 0;
  for (var i = 31; i >= 0; i--) {
    var byte = bytes[offset + i] & 0xff;
    out[limb] |= (byte << shift) & 32767;
    if (shift > 7) out[limb + 1] |= byte >>> (15 - shift);
    shift += 8;
    if (shift >= 15) {
      shift -= 15;
      limb++;
    }
  }
  return out;
}

function __hgxLimbsToBytes(value) {
  var out = new Uint8Array(32);
  var acc = 0;
  var accBits = 0;
  var index = 31;
  for (var i = 0; i < 18; i++) {
    acc |= value[i] << accBits;
    accBits += 15;
    while (accBits >= 8) {
      out[index] = acc & 0xff;
      index--;
      acc = acc >>> 8;
      accBits -= 8;
    }
  }
  if (index >= 0) out[index] = acc & 0xff;
  return out;
}

function __hgxHexLimbs(hex) {
  var text = String(hex);
  while (text.length < 64) text = '0' + text;
  var bytes = new Uint8Array(32);
  for (var i = 0; i < 32; i++) bytes[i] = parseInt(text.substr(i * 2, 2), 16);
  return __hgxBytesToLimbs(bytes, 0);
}

function __hgxCurveInit() {
  if (__hgxCurve) return __hgxCurve;
  var p = __hgxHexLimbs('ffffffff00000001000000000000000000000000ffffffffffffffffffffffff');
  // n0inv = -p^-1 mod 2^15：牛顿迭代，每轮有效位数翻倍。
  var inv = 1;
  for (var k = 0; k < 4; k++) {
    var product = (p[0] * inv) & 32767;
    inv = (inv * (2 - product)) & 32767;
  }
  var n0inv = (32768 - inv) & 32767;
  var pMinusTwo = p.slice(0);
  pMinusTwo[0] = pMinusTwo[0] - 2;
  var curve = {
    p: p,
    n0inv: n0inv,
    pMinusTwo: pMinusTwo,
    n: __hgxHexLimbs('ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551'),
    gx: __hgxHexLimbs('6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296'),
    gy: __hgxHexLimbs('4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5'),
    zero: __hgxZeroLimbs(),
    one: __hgxHexLimbs('1'),
  };
  // toMont 里要用 p，先把 curve 挂上再算常量。
  __hgxCurve = curve;
  curve.oneM = __hgxToMont(curve.one);
  curve.gxM = __hgxToMont(curve.gx);
  curve.gyM = __hgxToMont(curve.gy);
  return curve;
}

function __hgxModAdd(a, b) {
  var c = __hgxCurveInit();
  var out = new Array(18);
  var carry = 0;
  var i;
  for (i = 0; i < 18; i++) {
    var sum = a[i] + b[i] + carry;
    out[i] = sum & 32767;
    carry = sum >>> 15;
  }
  // 两个小于 p 的数相加必定小于 2^257，装得进 270 位，carry 只可能是 0。
  if (__hgxLimbsCmp(out, c.p) >= 0) {
    var borrow = 0;
    for (i = 0; i < 18; i++) {
      var diff = out[i] - c.p[i] - borrow;
      if (diff < 0) {
        diff += 32768;
        borrow = 1;
      } else {
        borrow = 0;
      }
      out[i] = diff;
    }
  }
  return out;
}

function __hgxModSub(a, b) {
  var c = __hgxCurveInit();
  var out = new Array(18);
  var borrow = 0;
  var i;
  for (i = 0; i < 18; i++) {
    var diff = a[i] - b[i] - borrow;
    if (diff < 0) {
      diff += 32768;
      borrow = 1;
    } else {
      borrow = 0;
    }
    out[i] = diff;
  }
  if (borrow) {
    var carry = 0;
    for (i = 0; i < 18; i++) {
      var sum = out[i] + c.p[i] + carry;
      out[i] = sum & 32767;
      carry = sum >>> 15;
    }
  }
  return out;
}

function __hgxMulSmall(a, k) {
  var rest = k;
  var addend = a;
  var acc = null;
  while (rest > 0) {
    if (rest & 1) acc = acc === null ? addend : __hgxModAdd(acc, addend);
    rest = rest >> 1;
    if (rest > 0) addend = __hgxModAdd(addend, addend);
  }
  return acc === null ? __hgxZeroLimbs() : acc;
}

// 18 个小块的完整乘积（36 块）。每步最大值 32767 + 32767*32767 + 32767
// = 2^30 - 1，正好落在 int32 的舒适区。
function __hgxMulRaw(a, b) {
  var out = new Array(38);
  var i;
  var j;
  for (i = 0; i < 38; i++) out[i] = 0;
  for (i = 0; i < 18; i++) {
    var ai = a[i];
    if (ai === 0) continue;
    var carry = 0;
    for (j = 0; j < 18; j++) {
      var sum = out[i + j] + ai * b[j] + carry;
      out[i + j] = sum & 32767;
      carry = sum >>> 15;
    }
    out[i + 18] = carry;
  }
  return out;
}

function __hgxRedc(t) {
  var c = __hgxCurveInit();
  var p = c.p;
  var n0inv = c.n0inv;
  var i;
  var j;
  for (i = 0; i < 18; i++) {
    var m = (t[i] * n0inv) & 32767;
    if (m === 0) continue;
    var carry = 0;
    for (j = 0; j < 18; j++) {
      var sum = t[i + j] + m * p[j] + carry;
      t[i + j] = sum & 32767;
      carry = sum >>> 15;
    }
    var k = i + 18;
    while (carry > 0) {
      var up = t[k] + carry;
      t[k] = up & 32767;
      carry = up >>> 15;
      k++;
    }
  }
  var out = new Array(18);
  for (i = 0; i < 18; i++) out[i] = t[i + 18];
  if (__hgxLimbsCmp(out, p) >= 0) {
    var borrow = 0;
    for (i = 0; i < 18; i++) {
      var diff = out[i] - p[i] - borrow;
      if (diff < 0) {
        diff += 32768;
        borrow = 1;
      } else {
        borrow = 0;
      }
      out[i] = diff;
    }
  }
  return out;
}

function __hgxMontMul(a, b) {
  return __hgxRedc(__hgxMulRaw(a, b));
}

// 转进 Montgomery 域：乘 R = 2^270 相当于加倍 270 次。
function __hgxToMont(a) {
  var out = a.slice(0);
  for (var i = 0; i < 270; i++) out = __hgxModAdd(out, out);
  return out;
}

// 转出 Montgomery 域：乘的是普通 1（不是 oneM），结果才是 a * R^-1。
function __hgxFromMont(a) {
  return __hgxMontMul(a, __hgxCurveInit().one);
}

function __hgxMontPow(base, exp) {
  var result = __hgxCurveInit().oneM;
  var acc = base;
  for (var i = 0; i < 18; i++) {
    var word = exp[i];
    for (var bit = 0; bit < 15; bit++) {
      if ((word >> bit) & 1) result = __hgxMontMul(result, acc);
      acc = __hgxMontMul(acc, acc);
    }
  }
  return result;
}

function __hgxMontInv(value) {
  return __hgxMontPow(value, __hgxCurveInit().pMinusTwo);
}

// Jacobian 坐标：[X, Y, Z]，Z = 0 表示无穷远点。
function __hgxJacDouble(point) {
  var c = __hgxCurveInit();
  var X = point[0];
  var Y = point[1];
  var Z = point[2];
  if (__hgxLimbsIsZero(Z) || __hgxLimbsIsZero(Y)) return [c.zero, c.oneM, c.zero];
  var YY = __hgxMontMul(Y, Y);
  var S = __hgxMulSmall(__hgxMontMul(X, YY), 4);
  var ZZ = __hgxMontMul(Z, Z);
  var M = __hgxMulSmall(__hgxMontMul(__hgxModSub(X, ZZ), __hgxModAdd(X, ZZ)), 3);
  var X3 = __hgxModSub(__hgxMontMul(M, M), __hgxMulSmall(S, 2));
  var Y3 = __hgxModSub(__hgxMontMul(M, __hgxModSub(S, X3)), __hgxMulSmall(__hgxMontMul(YY, YY), 8));
  var Z3 = __hgxMulSmall(__hgxMontMul(Y, Z), 2);
  return [X3, Y3, Z3];
}

function __hgxJacAdd(left, right) {
  var c = __hgxCurveInit();
  if (__hgxLimbsIsZero(left[2])) return right;
  if (__hgxLimbsIsZero(right[2])) return left;
  var Z1Z1 = __hgxMontMul(left[2], left[2]);
  var Z2Z2 = __hgxMontMul(right[2], right[2]);
  var U1 = __hgxMontMul(left[0], Z2Z2);
  var U2 = __hgxMontMul(right[0], Z1Z1);
  var S1 = __hgxMontMul(__hgxMontMul(left[1], right[2]), Z2Z2);
  var S2 = __hgxMontMul(__hgxMontMul(right[1], left[2]), Z1Z1);
  if (__hgxLimbsCmp(U1, U2) === 0) {
    if (__hgxLimbsCmp(S1, S2) !== 0) return [c.zero, c.oneM, c.zero];
    return __hgxJacDouble(left);
  }
  var H = __hgxModSub(U2, U1);
  var R = __hgxModSub(S2, S1);
  var HH = __hgxMontMul(H, H);
  var HHH = __hgxMontMul(H, HH);
  var V = __hgxMontMul(U1, HH);
  var X3 = __hgxModSub(__hgxModSub(__hgxMontMul(R, R), HHH), __hgxMulSmall(V, 2));
  var Y3 = __hgxModSub(__hgxMontMul(R, __hgxModSub(V, X3)), __hgxMontMul(S1, HHH));
  var Z3 = __hgxMontMul(__hgxMontMul(H, left[2]), right[2]);
  return [X3, Y3, Z3];
}

function __hgxJacMul(scalarBytes, point) {
  var c = __hgxCurveInit();
  var result = [c.zero, c.oneM, c.zero];
  for (var i = 0; i < 32; i++) {
    var byte = scalarBytes[i] & 0xff;
    for (var bit = 7; bit >= 0; bit--) {
      if (!__hgxLimbsIsZero(result[2])) result = __hgxJacDouble(result);
      if ((byte >> bit) & 1) result = __hgxJacAdd(result, point);
    }
  }
  return result;
}

function __hgxJacToAffine(point) {
  var c = __hgxCurveInit();
  if (__hgxLimbsIsZero(point[2])) throw new Error('ECDH 计算得到无穷远点');
  var zInv = __hgxMontInv(point[2]);
  var zInv2 = __hgxMontMul(zInv, zInv);
  var x = __hgxFromMont(__hgxMontMul(point[0], zInv2));
  var y = __hgxFromMont(__hgxMontMul(__hgxMontMul(point[1], zInv2), zInv));
  return [x, y];
}

var __hgxEcdhHandles = {};
var __hgxEcdhSeq = 0;

function __hgxEcdhCreate() {
  var c = __hgxCurveInit();
  var privateBytes = null;
  for (var attempt = 0; attempt < 8; attempt++) {
    var candidate = __hgxRandomBytes(32);
    var limbs = __hgxBytesToLimbs(candidate, 0);
    if (!__hgxLimbsIsZero(limbs) && __hgxLimbsCmp(limbs, c.n) < 0) {
      privateBytes = candidate;
      break;
    }
  }
  if (privateBytes == null) throw new Error('生成 ECDH P-256 密钥失败');
  var point = __hgxJacToAffine(__hgxJacMul(privateBytes, [c.gxM, c.gyM, c.oneM]));
  var publicBytes = new Uint8Array(65);
  publicBytes[0] = 0x04;
  publicBytes.set(__hgxLimbsToBytes(point[0]), 1);
  publicBytes.set(__hgxLimbsToBytes(point[1]), 33);
  var handle = ++__hgxEcdhSeq;
  __hgxEcdhHandles[handle] = privateBytes;
  return {
    handle: handle,
    publicKeyB64Url: __hgxB64Encode(publicBytes, true, false),
    publicKeyB64: __hgxB64Encode(publicBytes, false, true),
  };
}

function __hgxEcdhDerive(handle, peerB64Url, saltB64Url, infos) {
  var c = __hgxCurveInit();
  var privateBytes = __hgxEcdhHandles[handle];
  if (privateBytes == null) throw new Error('ECDH handle 无效或已消费');
  delete __hgxEcdhHandles[handle];
  var peer = __hgxB64Decode(peerB64Url);
  if (peer.length !== 65 || peer[0] !== 0x04) throw new Error('对端公钥格式无效');
  var peerPoint = [
    __hgxToMont(__hgxBytesToLimbs(peer, 1)),
    __hgxToMont(__hgxBytesToLimbs(peer, 33)),
    c.oneM,
  ];
  var shared = __hgxJacToAffine(__hgxJacMul(privateBytes, peerPoint))[0];
  var salt = __hgxB64Decode(saltB64Url);
  var ikm = __hgxLimbsToBytes(shared);
  var list = infos || [];
  var keys = [];
  for (var i = 0; i < list.length; i++) {
    keys.push(__hgxB64Encode(__hgxHkdf32(salt, ikm, String(list[i])), false, true));
  }
  return keys;
}

// ---------------------------------------------------------------- HTML

var __HGX_VOID = {
  area: 1, base: 1, br: 1, col: 1, embed: 1, hr: 1, img: 1, input: 1,
  link: 1, meta: 1, param: 1, source: 1, track: 1, wbr: 1,
};
var __HGX_RAW = { script: 1, style: 1, textarea: 1, title: 1 };

function __hgxDecodeEntities(text) {
  if (text.indexOf('&') < 0) return text;
  return text.replace(/&(#x?[0-9a-fA-F]+|[a-zA-Z][a-zA-Z0-9]+);/g, function (match, body) {
    if (body.charAt(0) === '#') {
      var code = body.charAt(1).toLowerCase() === 'x'
        ? parseInt(body.substr(2), 16)
        : parseInt(body.substr(1), 10);
      return isNaN(code) ? match : String.fromCharCode(code);
    }
    var map = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: '\u00a0' };
    return map[body.toLowerCase()] != null ? map[body.toLowerCase()] : match;
  });
}

function __hgxElement(tag, attrs, parent) {
  return { tag: tag, attrs: attrs || {}, children: [], parent: parent || null, text: '' };
}

function __hgxParseHtml(source) {
  var root = __hgxElement('#document', {}, null);
  var stack = [root];
  var text = String(source == null ? '' : source);
  var i = 0;
  var len = text.length;
  var lower = text.toLowerCase();

  function appendText(value) {
    if (!value) return;
    var parent = stack[stack.length - 1];
    parent.children.push({
      tag: '#text', attrs: {}, children: [], parent: parent,
      text: __hgxDecodeEntities(value),
    });
  }

  while (i < len) {
    var lt = text.indexOf('<', i);
    if (lt < 0) {
      appendText(text.slice(i));
      break;
    }
    if (lt > i) appendText(text.slice(i, lt));
    if (text.substr(lt, 4) === '<!--') {
      var endComment = text.indexOf('-->', lt + 4);
      i = endComment < 0 ? len : endComment + 3;
      continue;
    }
    if (text.charAt(lt + 1) === '!') {
      var endDecl = text.indexOf('>', lt);
      i = endDecl < 0 ? len : endDecl + 1;
      continue;
    }
    var closing = text.charAt(lt + 1) === '/';
    var gt = text.indexOf('>', lt + 1);
    if (gt < 0) {
      appendText(text.slice(lt));
      break;
    }
    var inside = text.slice(lt + 1, gt);
    if (closing) {
      var closeName = inside.replace(/^\s*\/\s*/, '').trim().toLowerCase().split(/\s+/)[0];
      for (var d = stack.length - 1; d > 0; d--) {
        if (stack[d].tag === closeName) {
          stack.length = d;
          break;
        }
      }
      i = gt + 1;
      continue;
    }
    var selfClosing = /\/\s*$/.test(inside);
    var match = /^([a-zA-Z][a-zA-Z0-9:_-]*)([\s\S]*)$/.exec(inside);
    if (!match) {
      appendText(text.slice(lt, gt + 1));
      i = gt + 1;
      continue;
    }
    var tag = match[1].toLowerCase();
    var attrs = {};
    var attrText = match[2].replace(/\/\s*$/, '');
    var attrRe = /([^\s=\/>]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'\x60=<>]+)))?/g;
    var found;
    while ((found = attrRe.exec(attrText))) {
      var name = found[1].toLowerCase();
      var value = found[2] != null ? found[2] : found[3] != null ? found[3] : found[4] != null ? found[4] : '';
      if (name.charAt(0) !== '/') attrs[name] = __hgxDecodeEntities(value);
    }
    var node = __hgxElement(tag, attrs, stack[stack.length - 1]);
    stack[stack.length - 1].children.push(node);
    i = gt + 1;
    if (__HGX_VOID[tag] || selfClosing) continue;
    if (__HGX_RAW[tag]) {
      var closeAt = lower.indexOf('</' + tag, i);
      var content = closeAt < 0 ? text.slice(i) : text.slice(i, closeAt);
      if (content) {
        node.children.push({ tag: '#text', attrs: {}, children: [], parent: node, text: content });
      }
      if (closeAt < 0) {
        i = len;
      } else {
        var rawEnd = text.indexOf('>', closeAt);
        i = rawEnd < 0 ? len : rawEnd + 1;
      }
      continue;
    }
    stack.push(node);
  }
  return root;
}

function __hgxTextOf(node) {
  if (node.tag === '#text') return node.text;
  var out = '';
  for (var i = 0; i < node.children.length; i++) out += __hgxTextOf(node.children[i]);
  return out;
}

function __hgxInnerHtml(node) {
  var out = '';
  for (var i = 0; i < node.children.length; i++) out += __hgxOuterHtml(node.children[i]);
  return out;
}

function __hgxEscape(text) {
  return String(text == null ? '' : text).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
}

function __hgxOuterHtml(node) {
  if (node.tag === '#text') return __hgxEscape(node.text);
  var attrs = '';
  for (var key in node.attrs) {
    if (Object.prototype.hasOwnProperty.call(node.attrs, key)) {
      attrs += ' ' + key + '="' + String(node.attrs[key]).replace(/"/g, '&quot;') + '"';
    }
  }
  if (__HGX_VOID[node.tag]) return '<' + node.tag + attrs + '>';
  return '<' + node.tag + attrs + '>' + __hgxInnerHtml(node) + '</' + node.tag + '>';
}

function __hgxElementChildren(node) {
  var out = [];
  for (var i = 0; i < node.children.length; i++) {
    if (node.children[i].tag !== '#text') out.push(node.children[i]);
  }
  return out;
}

function __hgxSplitOutside(text, separator) {
  var out = [];
  var current = '';
  var depth = 0;
  var quote = null;
  for (var i = 0; i < text.length; i++) {
    var ch = text.charAt(i);
    if (quote) {
      current += ch;
      if (ch === quote) quote = null;
      continue;
    }
    if (ch === '"' || ch === "'") {
      quote = ch;
      current += ch;
      continue;
    }
    if (ch === '[' || ch === '(') depth++;
    else if (ch === ']' || ch === ')') depth--;
    if (ch === separator && depth === 0) {
      out.push(current);
      current = '';
    } else {
      current += ch;
    }
  }
  out.push(current);
  return out;
}

function __hgxReadIdentifier(text, index) {
  var start = index;
  while (index < text.length && /[a-zA-Z0-9_\-\\]/.test(text.charAt(index))) index++;
  return { value: text.slice(start, index).replace(/\\(.)/g, '$1'), index: index };
}

function __hgxParseCompound(text) {
  var out = { tag: '', classes: [], id: '', attrs: [], pseudos: [] };
  var s = text;
  var i = 0;
  if (s.charAt(0) === '*') {
    out.tag = '*';
    i = 1;
  } else if (/[a-zA-Z]/.test(s.charAt(0))) {
    var tagRead = __hgxReadIdentifier(s, 0);
    out.tag = tagRead.value.toLowerCase();
    i = tagRead.index;
  }
  while (i < s.length) {
    var ch = s.charAt(i);
    if (ch === '#') {
      var idRead = __hgxReadIdentifier(s, i + 1);
      out.id = idRead.value;
      i = idRead.index;
    } else if (ch === '.') {
      var classRead = __hgxReadIdentifier(s, i + 1);
      out.classes.push(classRead.value);
      i = classRead.index;
    } else if (ch === '[') {
      var depth = 1;
      var start = ++i;
      var quote = null;
      while (i < s.length && depth > 0) {
        var c = s.charAt(i);
        if (quote) {
          if (c === quote) quote = null;
        } else if (c === '"' || c === "'") {
          quote = c;
        } else if (c === '[') {
          depth++;
        } else if (c === ']') {
          depth--;
        }
        i++;
      }
      out.attrs.push(s.slice(start, i - 1).trim());
    } else if (ch === ':') {
      var nameRead = __hgxReadIdentifier(s, i + 1);
      var argument = '';
      i = nameRead.index;
      if (s.charAt(i) === '(') {
        var d2 = 1;
        var argStart = ++i;
        var quote2 = null;
        while (i < s.length && d2 > 0) {
          var c2 = s.charAt(i);
          if (quote2) {
            if (c2 === quote2) quote2 = null;
          } else if (c2 === '"' || c2 === "'") {
            quote2 = c2;
          } else if (c2 === '(') {
            d2++;
          } else if (c2 === ')') {
            d2--;
          }
          i++;
        }
        argument = s.slice(argStart, i - 1);
      }
      out.pseudos.push({ name: nameRead.value.toLowerCase(), arg: argument });
    } else {
      i++;
    }
  }
  return out;
}

function __hgxParseSelector(selector) {
  var groups = [];
  var raw = __hgxSplitOutside(String(selector || ''), ',');
  for (var g = 0; g < raw.length; g++) {
    var text = raw[g].trim();
    if (!text) continue;
    var parts = [];
    var current = '';
    var pending = ' ';
    var quote = null;
    var depth = 0;
    var flush = function () {
      if (current) {
        parts.push({ comb: pending, c: __hgxParseCompound(current) });
        current = '';
        pending = ' ';
      }
    };
    for (var i = 0; i < text.length; i++) {
      var ch = text.charAt(i);
      if (quote) {
        current += ch;
        if (ch === quote) quote = null;
        continue;
      }
      if (ch === '"' || ch === "'") {
        quote = ch;
        current += ch;
        continue;
      }
      if (ch === '[' || ch === '(') depth++;
      else if (ch === ']' || ch === ')') depth--;
      if (depth === 0 && (ch === '>' || ch === '+' || ch === '~')) {
        flush();
        pending = ch;
        continue;
      }
      if (depth === 0 && /\s/.test(ch)) {
        flush();
        continue;
      }
      current += ch;
    }
    flush();
    if (parts.length) groups.push(parts);
  }
  return groups;
}

function __hgxNthMatch(argument, position, count) {
  var t = String(argument || '').replace(/\s+/g, '').toLowerCase();
  var a = 0;
  var b = 0;
  var m;
  if (t === 'odd') {
    a = 2;
    b = 1;
  } else if (t === 'even') {
    a = 2;
    b = 0;
  } else if ((m = /^([+-]?\d*)n([+-]?\d+)?$/.exec(t))) {
    a = m[1] === '' || m[1] === '+' ? 1 : m[1] === '-' ? -1 : parseInt(m[1], 10);
    b = m[2] ? parseInt(m[2], 10) : 0;
  } else if (/^[+-]?\d+$/.test(t)) {
    b = parseInt(t, 10);
  } else {
    return position === count;
  }
  if (a === 0) return position === b;
  var diff = position - b;
  return diff % a === 0 && diff / a >= 0;
}

function __hgxMatchAttr(node, expression) {
  var m = /^([^\s~^$*|!=]+)\s*(?:([~^$*|!]?=)\s*(?:"([^"]*)"|'([^']*)'|([^\s\]]+)))?\s*(i)?$/.exec(expression);
  if (!m) return false;
  var name = m[1].toLowerCase();
  var op = m[2];
  var value = m[3] != null ? m[3] : m[4] != null ? m[4] : m[5] != null ? m[5] : '';
  var present = Object.prototype.hasOwnProperty.call(node.attrs, name);
  if (!op) return present;
  if (!present) return op === '!=';
  var actual = String(node.attrs[name]);
  if (m[6]) {
    actual = actual.toLowerCase();
    value = value.toLowerCase();
  }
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

function __hgxMatchCompound(node, compound) {
  if (!node || node.tag === '#text' || node.tag === '#document') return false;
  if (compound.tag && compound.tag !== '*' && node.tag !== compound.tag) return false;
  if (compound.id && node.attrs.id !== compound.id) return false;
  var classes = String(node.attrs['class'] || '').split(/\s+/);
  var i;
  for (i = 0; i < compound.classes.length; i++) {
    if (classes.indexOf(compound.classes[i]) < 0) return false;
  }
  for (i = 0; i < compound.attrs.length; i++) {
    if (!__hgxMatchAttr(node, compound.attrs[i])) return false;
  }
  for (i = 0; i < compound.pseudos.length; i++) {
    var pseudo = compound.pseudos[i];
    var siblings = __hgxElementChildren(node.parent || { children: [] });
    if (pseudo.name === 'first-child') {
      if (siblings[0] !== node) return false;
    } else if (pseudo.name === 'last-child') {
      if (siblings[siblings.length - 1] !== node) return false;
    } else if (pseudo.name === 'nth-child') {
      if (!__hgxNthMatch(pseudo.arg, siblings.indexOf(node) + 1, siblings.length)) return false;
    } else if (pseudo.name === 'not') {
      if (__hgxMatchCompound(node, __hgxParseCompound(pseudo.arg.trim()))) return false;
    } else if (pseudo.name === 'has') {
      if (!__hgxSelectAll(node, pseudo.arg).length) return false;
    } else if (pseudo.name === 'contains') {
      if (__hgxTextOf(node).indexOf(pseudo.arg.replace(/^["']|["']$/g, '')) < 0) return false;
    } else if (pseudo.name === 'empty') {
      if (__hgxElementChildren(node).length) return false;
    }
  }
  return true;
}

function __hgxPreviousElement(node) {
  var siblings = __hgxElementChildren(node.parent || { children: [] });
  var index = siblings.indexOf(node);
  return index > 0 ? siblings[index - 1] : null;
}

function __hgxMatchesGroup(node, group) {
  var index = group.length - 1;
  if (!__hgxMatchCompound(node, group[index].c)) return false;
  var comb = group[index].comb;
  var current = node;
  index--;
  while (index >= 0) {
    var part = group[index];
    if (comb === '>') {
      current = current.parent;
      if (!current || current.tag === '#document' || !__hgxMatchCompound(current, part.c)) return false;
    } else if (comb === ' ') {
      do {
        current = current.parent;
      } while (current && current.tag !== '#document' && !__hgxMatchCompound(current, part.c));
      if (!current || current.tag === '#document') return false;
    } else if (comb === '+') {
      current = __hgxPreviousElement(current);
      if (!current || !__hgxMatchCompound(current, part.c)) return false;
    } else if (comb === '~') {
      var found = null;
      var siblings = __hgxElementChildren(current.parent || { children: [] });
      for (var i = siblings.indexOf(current) - 1; i >= 0; i--) {
        if (__hgxMatchCompound(siblings[i], part.c)) {
          found = siblings[i];
          break;
        }
      }
      if (!found) return false;
      current = found;
    }
    comb = part.comb;
    index--;
  }
  return true;
}

function __hgxSelectAll(context, selector) {
  var groups = __hgxParseSelector(selector);
  if (!groups.length) return [];
  var out = [];
  (function walk(node) {
    for (var i = 0; i < node.children.length; i++) {
      var child = node.children[i];
      if (child.tag === '#text') continue;
      for (var g = 0; g < groups.length; g++) {
        if (__hgxMatchesGroup(child, groups[g])) {
          out.push(child);
          break;
        }
      }
      walk(child);
    }
  })(context);
  return out;
}

// ---------------------------------------------------------------- host

var __HGX_MAX_HTML = 2 * 1024 * 1024;
var __HGX_MAX_RESPONSE = 2 * 1024 * 1024;
var __HGX_MAX_RESULTS = 200;
var __HGX_FORBIDDEN = {
  host: 1, connection: 1, 'keep-alive': 1, 'transfer-encoding': 1,
  upgrade: 1, 'proxy-authorization': 1, cookie: 1,
};

function __hgxOriginOf(url) {
  var m = /^(https?):\/\/([^\/?#]+)/i.exec(String(url || ''));
  if (!m) return '';
  var host = m[2].toLowerCase();
  var colon = host.lastIndexOf(':');
  if (colon > 0 && host.indexOf(']') < 0) {
    var port = host.slice(colon + 1);
    if (port === '80' || port === '443') host = host.slice(0, colon);
  }
  return m[1].toLowerCase() + '://' + host;
}

function __hgxCreateHost(manifest) {
  var network = (manifest && manifest.network) || {};
  var origins = network.origins || [];
  var mediaOrigins = network.mediaOrigins || [];
  var publishOrigins = network.publishOrigins || [];
  var allowed = [];
  function addAllowed(list) {
    for (var i = 0; i < list.length; i++) {
      var origin = __hgxOriginOf(String(list[i] || ''));
      if (origin && allowed.indexOf(origin) < 0) allowed.push(origin);
    }
  }
  addAllowed(origins);
  addAllowed(mediaOrigins);
  addAllowed(publishOrigins);

  // 沙箱里没有持久化桥：把存储挂在上下文全局上，同一个 JS 上下文重新装载
  // 这个源时还能读到上次的握手会话（只省一次握手，不落盘）。
  var storeKey = '__hgxStorage:' + String((manifest && manifest.id) || '');
  var storeRoot = globalThis.__hgxStore;
  if (!storeRoot) {
    storeRoot = {};
    globalThis.__hgxStore = storeRoot;
  }
  if (!storeRoot[storeKey]) storeRoot[storeKey] = {};
  var storage = storeRoot[storeKey];
  var info = {
    sourceId: String((manifest && manifest.id) || ''),
    name: String((manifest && manifest.name) || ''),
    version: String((manifest && manifest.version) || ''),
    baseUrl: String(origins[0] || ''),
    origins: origins.slice(),
    mediaOrigins: mediaOrigins.slice(),
    publishOrigins: publishOrigins.slice(),
    limits: { maxHtmlBytes: __HGX_MAX_HTML, maxResponseBytes: 2 * 1024 * 1024, timeoutMs: 12000 },
  };

  async function hostFetch(request) {
    var req = request || {};
    var method = String(req.method || 'GET').toUpperCase();
    if (['GET', 'POST', 'HEAD', 'PUT', 'DELETE'].indexOf(method) < 0) {
      throw new Error('不支持的 HTTP 方法：' + method);
    }
    var url = String(req.url || '');
    if (!/^https?:\/\//i.test(url)) throw new Error('请求地址无效');
    var origin = __hgxOriginOf(url);
    if (allowed.length && allowed.indexOf(origin) < 0) {
      throw new Error('目标域名未在源 manifest.network 白名单内：' + origin);
    }
    var body = req.body == null ? undefined : String(req.body);
    if (body != null && body.length > 256 * 1024) throw new Error('请求体超出上限（256 KB）');
    var headers = {};
    var source = req.headers || {};
    for (var name in source) {
      if (!Object.prototype.hasOwnProperty.call(source, name)) continue;
      if (__HGX_FORBIDDEN[String(name).toLowerCase()]) continue;
      headers[name] = String(source[name]);
    }
    var timeoutMs = Math.max(1000, Math.min(30000, Number(req.timeoutMs) || 10000));
    var response = await fetch(url, {
      method: method,
      headers: headers,
      body: body,
      timeoutMs: timeoutMs,
      redirect: 'follow',
    });
    var text;
    if (response && typeof response.text === 'function') {
      text = await response.text();
    } else {
      text = response && response.body != null ? String(response.body) : '';
    }
    if (text != null && text.length > __HGX_MAX_RESPONSE) {
      throw new Error('响应超出上限（2 MB）');
    }
    var status = response && typeof response.status === 'number' ? response.status : 0;
    var outHeaders = {};
    var rawHeaders = (response && response.headers) || {};
    for (var key in rawHeaders) {
      if (!Object.prototype.hasOwnProperty.call(rawHeaders, key)) continue;
      if (String(key).toLowerCase() === 'set-cookie') continue;
      outHeaders[String(key).toLowerCase()] = String(rawHeaders[key]);
    }
    return {
      ok: status >= 200 && status < 300,
      status: status,
      url: url,
      headers: outHeaders,
      text: text == null ? '' : String(text),
    };
  }

  function hostHtmlQuery(html, selector) {
    var text = String(html == null ? '' : html);
    if (text.length > __HGX_MAX_HTML) throw new Error('HTML 文本超出解析上限（2 MB）');
    var query = String(selector == null ? '' : selector).trim();
    if (!query || query.length > 256) throw new Error('CSS 选择器无效');
    var nodes = __hgxSelectAll(__hgxParseHtml(text), query);
    var items = [];
    for (var i = 0; i < nodes.length && i < __HGX_MAX_RESULTS; i++) {
      var node = nodes[i];
      items.push({
        text: __hgxTextOf(node),
        html: __hgxInnerHtml(node),
        attrs: node.attrs,
      });
    }
    return items;
  }

  return {
    info: info,
    auth: { token: null },
    fetch: hostFetch,
    htmlQuery: hostHtmlQuery,
    crypto: {
      sha256Hex: function (text) {
        return __hgxHexEncode(__hgxSha256(__hgxUtf8Encode(String(text == null ? '' : text))));
      },
      randomBytes: function (len) {
        var size = Math.max(1, Math.min(256, (Number(len) || 16) | 0));
        var bytes = __hgxRandomBytes(size);
        return { b64: __hgxB64Encode(bytes, false, true), b64url: __hgxB64Encode(bytes, true, false) };
      },
      base64Encode: function (text) {
        var bytes = __hgxUtf8Encode(String(text == null ? '' : text));
        return { b64: __hgxB64Encode(bytes, false, true), b64url: __hgxB64Encode(bytes, true, false) };
      },
      base64Decode: function (b64) {
        return __hgxUtf8Decode(__hgxB64Decode(String(b64 == null ? '' : b64)));
      },
      ecdhP256Create: __hgxEcdhCreate,
      ecdhP256Derive: __hgxEcdhDerive,
      aes256GcmEncrypt: function (input) {
        var opts = input || {};
        var key = __hgxB64Decode(opts.keyB64);
        var nonce = __hgxB64Decode(opts.nonceB64);
        var plain = opts.plaintextB64 != null
          ? __hgxB64Decode(opts.plaintextB64)
          : __hgxUtf8Encode(String(opts.plaintextUtf8 == null ? '' : opts.plaintextUtf8));
        var aad = __hgxUtf8Encode(String(opts.aadUtf8 == null ? '' : opts.aadUtf8));
        var out = __hgxAesGcmEncrypt(key, nonce, plain, aad);
        return {
          ciphertextB64: __hgxB64Encode(out, false, true),
          ciphertextB64Url: __hgxB64Encode(out, true, false),
        };
      },
      aes256GcmDecrypt: function (input) {
        var opts = input || {};
        var key = __hgxB64Decode(opts.keyB64);
        var nonce = __hgxB64Decode(opts.nonceB64);
        var cipher = opts.ciphertextB64Url != null
          ? __hgxB64Decode(opts.ciphertextB64Url)
          : __hgxB64Decode(opts.ciphertextB64);
        var aad = __hgxUtf8Encode(String(opts.aadUtf8 == null ? '' : opts.aadUtf8));
        var plain = __hgxAesGcmDecrypt(key, nonce, cipher, aad);
        return {
          plaintextB64: __hgxB64Encode(plain, false, true),
          plaintextUtf8: __hgxUtf8Decode(plain),
        };
      },
      hmacSha256: function (input) {
        var opts = input || {};
        var key = __hgxB64Decode(opts.keyB64);
        var data = opts.dataB64 != null
          ? __hgxB64Decode(opts.dataB64)
          : __hgxUtf8Encode(String(opts.dataUtf8 == null ? '' : opts.dataUtf8));
        var tag = __hgxHmacSha256(key, data);
        return { b64: __hgxB64Encode(tag, false, true), hex: __hgxHexEncode(tag) };
      },
    },
    storage: {
      get: function (key) {
        var name = String(key == null ? '' : key);
        return Object.prototype.hasOwnProperty.call(storage, name) ? storage[name] : null;
      },
      set: function (key, value) {
        var name = String(key == null ? '' : key);
        if (value === null || value === undefined) {
          delete storage[name];
          return;
        }
        try {
          storage[name] = String(value);
        } catch (_) {
          throw new Error('写入源存储失败');
        }
      },
    },
  };
}

// ---------------------------------------------------------------- 与沙箱对接

/// 封面加密（`manifest.media.imageDecrypt`）。参考宿主是 Rust 外壳，封面统一
/// 走 `/img` 代理：下载原始字节，不是已知图片格式就按源包声明的参数解一次。
/// 沙箱没有图片代理，所以把 key/iv 编进地址，交给 Dart 侧 `HgxCoverCache`
/// 下载 + AES-128-CBC 解密，其余链路（缓存、失败重试）完全不变。
var __HGX_IMAGE_CIPHER = null;

/// 16 字节密钥/IV：16 个 ASCII 字符按字面量用，其它情况按 Base64 解（与参考
/// 实现的 `decode_16_bytes` 同一套口径），最后统一输出成 URL 安全的 Base64。
function __hgxKey16(raw) {
  var text = String(raw == null ? '' : raw).trim();
  if (!text) return '';
  var bytes = null;
  if (text.length === 16 && /^[\x20-\x7e]{16}$/.test(text)) {
    bytes = [];
    for (var i = 0; i < 16; i++) bytes.push(text.charCodeAt(i));
  } else {
    try {
      var decoded = __hgxB64Decode(text);
      if (decoded && decoded.length === 16) bytes = decoded;
    } catch (_) {
      bytes = null;
    }
  }
  if (!bytes || bytes.length !== 16) return '';
  return __hgxB64Encode(bytes, true, false);
}

function __hgxUseCoverCipher(manifest) {
  // 同一个 JS 上下文可能先后装载不同的源，先清掉上一个源留下的参数。
  __HGX_IMAGE_CIPHER = null;
  var media = manifest && typeof manifest === 'object' ? manifest.media : null;
  var config = media && typeof media === 'object' ? media.imageDecrypt : null;
  if (!config || typeof config !== 'object') return;
  var algorithm = String(config.algorithm || '').toLowerCase();
  if (algorithm !== 'aes-128-cbc') return;
  var key = __hgxKey16(config.key);
  var iv = __hgxKey16(config.iv);
  if (!key || !iv) return;
  // 参考实现的取图请求把 Referer 固定成源站根地址，这里一并带过去，
  // 免得封面在防盗链的 CDN 上被 403。
  var origins = (manifest.network && manifest.network.origins) || [];
  var base = String(origins[0] || '').replace(/\/+$/, '');
  var referer = /^https?:\/\//i.test(base) ? base + '/' : '';
  __HGX_IMAGE_CIPHER = { key: key, iv: iv, referer: referer };
}

function __hgxSealImage(url) {
  var cipher = __HGX_IMAGE_CIPHER;
  var value = String(url == null ? '' : url).trim();
  if (!cipher) return value;
  if (value.indexOf('hgxpic://') === 0) return value;
  if (value.indexOf('//') === 0) value = 'https:' + value;
  if (!/^https?:\/\//i.test(value)) return value;
  var sealed = 'hgxpic://aes128cbc.' + cipher.key + '.' + cipher.iv + '.' +
    __hgxB64Encode(value, true, false);
  if (cipher.referer) sealed += '.' + __hgxB64Encode(cipher.referer, true, false);
  return sealed;
}

function __hgxCoverOf(value) {
  if (!value) return '';
  if (typeof value === 'string') return __hgxSealImage(value);
  if (typeof value === 'object' && value.url) return __hgxSealImage(String(value.url));
  return '';
}

function __hgxSanitize(text) {
  return String(text == null ? '' : text).replace(/[$#]/g, ' ').replace(/\s+/g, ' ').trim();
}

/// 列表字段在不同接口里叫 `items` / `list` / `videos` / `results`，逐个试。
function __hgxListOf(value) {
  if (!value) return null;
  if (Object.prototype.toString.call(value) === '[object Array]') return value;
  if (typeof value !== 'object') return null;
  var keys = ['items', 'list', 'videos', 'results'];
  for (var i = 0; i < keys.length; i++) {
    if (Object.prototype.toString.call(value[keys[i]]) === '[object Array]') {
      return value[keys[i]];
    }
  }
  return null;
}

function __hgxItemsOf(result) {
  var list = __hgxListOf(result);
  if (list) return list;
  // 有的接口把 payload 再包一层 `data`。
  if (result && typeof result === 'object' && result.data && result.data !== result) {
    list = __hgxListOf(result.data);
    if (list) return list;
  }
  return [];
}

/// 分页：优先用接口给的页数；只给总数时按每页条数算，否则翻到第二页就没了。
function __hgxPagesOf(result, current) {
  var root = result && typeof result === 'object' ? result : {};
  var pagination = root.pagination || root.meta ||
    (root.data && typeof root.data === 'object' ? (root.data.pagination || root.data.meta) : null) || {};
  var pages = Number(
    pagination.pages != null
      ? pagination.pages
      : pagination.total_pages != null
        ? pagination.total_pages
        : pagination.page_count
  );
  if (!isFinite(pages) || pages <= 0) {
    var total = Number(pagination.total);
    var size = Number(pagination.size != null ? pagination.size : pagination.limit);
    if (isFinite(total) && total > 0) {
      pages = Math.ceil(total / (isFinite(size) && size > 0 ? size : 20));
    }
  }
  if (!isFinite(pages) || pages <= 0) pages = current;
  return pages;
}

function __hgxTotalOf(result) {
  var root = result && typeof result === 'object' ? result : {};
  var pagination = root.pagination || root.meta ||
    (root.data && typeof root.data === 'object' ? (root.data.pagination || root.data.meta) : null) || {};
  var total = Number(pagination.total);
  return isFinite(total) && total > 0 ? total : 0;
}

function __hgxRowOf(item, fallbackCategory) {
  if (!item || typeof item !== 'object') return null;
  var rawId = item.id != null ? item.id : item.video_id;
  if (rawId == null || rawId === '') return null;
  var title = String(item.title || item.name || '').trim();
  if (!title) return null;
  var row = { vod_id: String(rawId), vod_name: title };
  var cover = __hgxCoverOf(item.cover);
  if (cover) row.vod_pic = cover;
  var description = item.description || item.desc || item.intro;
  if (description) row.vod_content = String(description);
  var tags = Object.prototype.toString.call(item.tags) === '[object Array]' ? item.tags : [];
  if (tags.length) row.vod_tag = tags.slice(0, 10).join(',');
  var episodes = Number(item.episode_count != null ? item.episode_count : item.total_episodes);
  if (isFinite(episodes) && episodes > 0) {
    row.vod_episodes = episodes;
    row.vod_remarks = episodes + '集';
  }
  if (item.is_finished) {
    row.vod_remarks = row.vod_remarks ? row.vod_remarks + ' · 已完结' : '已完结';
  }
  if (item.score) row.vod_score = String(item.score);
  if (item.hot) row.vod_heat = String(item.hot);
  var category = fallbackCategory || item.cate_name || '';
  if (category) row.vod_category = String(category);
  if (item.author && typeof item.author === 'object') {
    var authorName = String(item.author.name || item.author.nickname || '').trim();
    if (authorName) row.vod_actor = authorName;
  }
  return row;
}

function __hgxHostError(error) {
  var message = error && error.message ? String(error.message) : String(error == null ? '' : error);
  // 插件的错误约定有两种：`HTTP 401: …` 和裸的 `401`（登录态失效）。
  var status = /^HTTP (\d{3})/.exec(message) || /^(\d{3})$/.exec(message);
  var failure = new Error(message || '视频源执行失败');
  failure.code = status ? 'HTTP_' + status[1] : 'JS_EXECUTION';
  // 保留原始堆栈，方便在诊断日志里定位插件内部的出错行。
  if (error && error.stack) {
    try {
      failure.stack = String(failure.stack) + '\nCaused by: ' + String(error.stack);
    } catch (_) {}
  }
  return failure;
}

function __hgxGuard(run) {
  return Promise.resolve()
    .then(run)
    .catch(function (error) {
      throw __hgxHostError(error);
    });
}

/// 调用插件方法：同步写法（没有被改写的方法）也能拿到 Promise。
function __hgxCall(run) {
  try {
    return Promise.resolve(run());
  } catch (error) {
    return Promise.reject(error);
  }
}

/// 把 manifest 的目录声明翻成沙箱的页签：shortcuts 在前，channels 在后。
/// 帖子频道（`kind: "post"`）不放进视频目录，避免点进去没有可播放分集。
function __hgxClassesOf(manifest) {
  var catalog = (manifest && manifest.catalog) || {};
  var classes = [];
  var seen = {};
  function push(row, kind) {
    if (!row || row.id == null || row.id === '') return;
    if (String(kind || row.kind || '') === 'post') return;
    var id = String(row.id);
    if (seen[id]) return;
    seen[id] = true;
    classes.push({ type_id: id, type_name: String(row.label || row.name || id) });
  }
  var shortcuts = catalog.shortcuts || [];
  var channels = catalog.channels || [];
  var i;
  for (i = 0; i < shortcuts.length; i++) push(shortcuts[i], 'video');
  for (i = 0; i < channels.length; i++) push(channels[i], channels[i].kind);
  return classes;
}

/// 分类 id（`ai-duanju`）翻成 manifest 里的显示名（`AI成人短剧`）：应用侧
/// 的分类名映射表认的是显示名，直接塞 slug 会原样显示成 `ai-duanju`。
function __hgxLabelOf(manifest, id) {
  var catalog = (manifest && manifest.catalog) || {};
  var groups = [catalog.shortcuts || [], catalog.channels || []];
  for (var g = 0; g < groups.length; g++) {
    for (var i = 0; i < groups[g].length; i++) {
      var row = groups[g][i] || {};
      if (row.id != null && String(row.id) === String(id)) {
        return String(row.label || row.name || id);
      }
    }
  }
  return String(id == null ? '' : id);
}

function __hgxMount(manifest, source) {
  // 先登记封面加密参数：下面所有列表 / 详情行都会经过 `__hgxCoverOf`。
  __hgxUseCoverCipher(manifest);
  var meta = {
    id: String((manifest && manifest.id) || 'hgx'),
    name: String((manifest && manifest.name) || 'HGhubX 源'),
    version: String((manifest && manifest.version) || '1.0.0'),
    author: String((manifest && manifest.author) || ''),
    description: String((manifest && manifest.description) || ''),
    type: 'video',
    features: ['search', 'categories'],
  };

  function has(name) {
    return source && typeof source[name] === 'function';
  }

  function detailsOf(item) {
    var raw = item && typeof item === 'object' ? item : {};
    // 少数接口把详情再包一层（`{video: {...}}` / `{vod: {...}}`）：按有 id
    // 的那层取，免得里面明明有分集却报「没有返回可播放的分集」。
    if (raw.id == null && raw.video && typeof raw.video === 'object') {
      raw = raw.video;
    } else if (raw.id == null && raw.vod && typeof raw.vod === 'object') {
      raw = raw.vod;
    } else if (raw.id == null && raw.data && typeof raw.data === 'object') {
      raw = raw.data;
    }
    var episodes = Object.prototype.toString.call(raw.episodes) === '[object Array]' ? raw.episodes : [];
    var parts = [];
    for (var i = 0; i < episodes.length; i++) {
      var episode = episodes[i] || {};
      var number = Number(episode.ep_num != null ? episode.ep_num : i + 1);
      if (!isFinite(number) || number <= 0) continue;
      var label = __hgxSanitize(episode.title || ('第 ' + number + ' 集'));
      parts.push(label + '$' + number);
    }
    // 有的接口只给总集数不给分集表：按 1..N 拼出可点的分集，播放时再取地址。
    if (!parts.length) {
      var total = Number(
        raw.total_episodes != null ? raw.total_episodes : raw.episode_count
      );
      if (isFinite(total) && total > 0) {
        for (var n = 1; n <= Math.min(total, 500); n++) parts.push('第 ' + n + ' 集$' + n);
      }
    }
    if (!parts.length) throw new Error('这个源没有返回可播放的分集');
    var vod = {
      vod_id: String(raw.id != null ? raw.id : ''),
      vod_name: String(raw.title || raw.name || ''),
      vod_play_from: '默认线路',
      vod_play_url: parts.join('#'),
      vod_episodes: parts.length,
    };
    var cover = __hgxCoverOf(raw.cover);
    if (cover) vod.vod_pic = cover;
    var description = raw.description || raw.desc || raw.intro;
    if (description) vod.vod_content = String(description);
    if (Object.prototype.toString.call(raw.tags) === '[object Array]' && raw.tags.length) {
      vod.vod_tag = raw.tags.slice(0, 10).join(',');
    }
    if (raw.score) vod.vod_score = String(raw.score);
    if (raw.author && typeof raw.author === 'object') {
      var authorName = String(raw.author.name || raw.author.nickname || '').trim();
      if (authorName) vod.vod_actor = authorName;
    }
    return vod;
  }

  return {
    meta: meta,

    home: function () {
      return __hgxGuard(function () {
        return { class: __hgxClassesOf(manifest), filters: {} };
      });
    },

    category: function (tid, page) {
      var current = Math.max(1, parseInt(page, 10) || 1);
      var category = String(tid == null ? '' : tid).trim();
      return __hgxGuard(function () {
        var size = 20;
        // 空分类是应用插进来的「全部」页签：用插件首页代替。
        if (!category) {
          if (!has('home')) return { list: [], page: current, pagecount: current, limit: size };
          return __hgxCall(function () {
            return source.home({ page: current, size: size });
          }).then(function (result) {
            return {
              list: __hgxRowsOf(result, ''),
              page: current,
              pagecount: __hgxPagesOf(result, current),
              total: __hgxTotalOf(result),
              limit: size,
            };
          });
        }
        if (!has('category')) return { list: [], page: current, pagecount: current, limit: size };
        var label = __hgxLabelOf(manifest, category);
        return __hgxCall(function () {
          return source.category({ cate: category, page: current, size: size, sort: null, jsonOnly: false });
        }).then(function (result) {
          return {
            list: __hgxRowsOf(result, label),
            page: current,
            pagecount: __hgxPagesOf(result, current),
            total: __hgxTotalOf(result),
            limit: size,
          };
        });
      });
    },

    search: function (keyword, quick, page) {
      var query = String(keyword == null ? '' : keyword).trim();
      var current = Math.max(1, parseInt(page, 10) || 1);
      if (!query) return { list: [], page: current, pagecount: current };
      return __hgxGuard(function () {
        if (!has('search')) return { list: [], page: current, pagecount: current };
        return __hgxCall(function () {
          return source.search({ q: query, page: current, size: 20, kind: 'video' });
        }).then(function (result) {
          return {
            list: __hgxRowsOf(result, ''),
            page: current,
            pagecount: __hgxPagesOf(result, current),
            total: __hgxTotalOf(result),
            limit: 20,
          };
        });
      });
    },

    detail: function (id) {
      var videoId = String(id == null ? '' : id).trim();
      return __hgxGuard(function () {
        if (!videoId) throw new Error('缺少影片编号');
        if (!has('detail')) throw new Error('该来源没有详情能力');
        return __hgxCall(function () {
          return source.detail({ id: videoId });
        }).then(function (item) {
          var vod = detailsOf(item || {});
          if (!vod.vod_id) vod.vod_id = videoId;
          if (!vod.vod_name) vod.vod_name = videoId;
          return { vod: vod };
        });
      });
    },

    play: function (flag, target) {
      var raw = String(target == null ? '' : target).trim();
      // 分集编号形如 `<影片 id>_<集数>`：集数固定在最后一段数字，影片 id 允许
      // 是数字或短横线/字母组合，所以从右边切口。
      var match = /^(.+)_(\d{1,4})$/.exec(raw);
      return __hgxGuard(function () {
        if (!match) throw new Error('播放参数已失效，请重新打开详情');
        if (!has('playback')) throw new Error('该来源没有播放能力');
        var videoId = match[1];
        var episode = parseInt(match[2], 10);
        return __hgxCall(function () {
          return source.playback({ id: videoId, ep: episode });
        }).then(function (info) {
          var data = info || {};
          var url = '';
          if (typeof data.video_url === 'string' && data.video_url.trim()) {
            url = data.video_url.trim();
          } else if (typeof data.video_url_hevc === 'string' && data.video_url_hevc.trim()) {
            url = data.video_url_hevc.trim();
          } else if (data.streams && typeof data.streams.main === 'string' && data.streams.main.trim()) {
            url = data.streams.main.trim();
          } else if (data.streams && typeof data.streams.hevc === 'string' && data.streams.hevc.trim()) {
            url = data.streams.hevc.trim();
          }
          if (!url) throw new Error('这个来源暂时没有可播放的地址');
          return {
            parse: 0,
            url: url,
            header: __hgxMediaHeaders(url, manifest),
            quality: 0,
            qualities: [],
            danmakuId: '',
          };
        });
      });
    },
  };
}

/// 媒体域名上的直链通常要求带 Referer；其它域一律不加，免得被 CDN 拒绝。
function __hgxMediaHeaders(url, manifest) {
  var headers = {};
  var target = __hgxOriginOf(url);
  if (!target) return headers;
  var network = (manifest && manifest.network) || {};
  var list = (network.mediaOrigins || []).concat(network.origins || []);
  for (var i = 0; i < list.length; i++) {
    if (__hgxOriginOf(String(list[i] || '')) === target) {
      headers['Referer'] = String(list[i]).replace(/\/+$/, '') + '/';
      break;
    }
  }
  return headers;
}

function __hgxRowsOf(result, category) {
  var items = __hgxItemsOf(result);
  var rows = [];
  for (var i = 0; i < items.length; i++) {
    var row = __hgxRowOf(items[i], category);
    if (row) rows.push(row);
  }
  return rows;
}
