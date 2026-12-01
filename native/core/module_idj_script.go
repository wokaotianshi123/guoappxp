package core

import (
	"errors"
	"regexp"
	"strings"
)

// iDuanJu 插件脚本（idj1）到本站模块脚本的适配。
//
// 两边脚本的宿主接口完全不同：
//
//	idj1：export default { home, category, search, detail, play }，函数都是 async，
//	      联网用 await host.http.request({url, headers, body, method})，
//	      返回 {status, body, url}。
//	本站：module.exports = { categories, catalogPage, detail, resolveMedia, search }，
//	      函数必须同步，联网用 host.fetch({url, ...}) 同步返回。
//
// goja 支持 async/await（已在 module_async_probe_test.go 验证：宿主同步返回时，
// Promise 在调用返回前就已 Fulfilled），所以运行时不用改；但 goja 不支持 ES
// module 的 export 语法，编译前必须把 `export default {...}` 改写成
// `module.exports = {...}`。
//
// 这里做两件事：
//  1. 语法改写（export default → module.exports）；
//  2. 注入一个 idj 兼容垫片，把 host.http.request 映射到本站的 host.fetch。

// idjExportDefaultPattern 匹配 `export default <expr>`。
//
// 只处理最常见的 `export default {` 与 `export default {`（带换行）两种写法；
// 插件脚本统一是 `export default {...};` 结尾，不会出现 `export default function`。
var idjExportDefaultPattern = regexp.MustCompile(`(?m)^\s*export\s+default\s+`)

// idjShimSource 是注入到插件脚本前面的兼容垫片。
//
// 把 idj1 的宿主能力映射到本站运行时：
//  1. host.http.request / get / post → host.fetch（同步返回，await 在 goja 里直接完成）；
//  2. host.html.parse（CSS 选择器子集：标签/类/ID/属性/后代/子/相邻兄弟/伪类）；
//  3. host.crypto（md5/sha1/sha256/hmac/aes-cbc/ecb/ctr/randomHex）；
//  4. host.codec（base64/hex 互转、unpackPacker）；
//  5. host.m3u8.parse、host.url、host.cookie 兜底；
//  6. host.storage 走模块持久状态，host.error / host.log / console。
//
// 只补 idj 用到的成员，不改变本站原有 host 的行为。
// idjCompatMarker 用于判断安装包里是否已经带新版垫片。
const idjCompatMarker = "__idjCompat"

const idjShimSource = `(function () {
  var H = host;
  // 旧版安装包没有这行标记；加载时若检测到缺垫片会再补一份，这里保证幂等。
  if (H.__idjCompat) return;
  H.__idjCompat = true;
  var B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  var HEXD = '0123456789abcdef';

  // ---------------- 字节与编码 ----------------

  function utf8Encode(s) {
    s = String(s == null ? '' : s);
    var out = [], i, c, d;
    for (i = 0; i < s.length; i++) {
      c = s.charCodeAt(i);
      if (c < 0x80) {
        out.push(c);
      } else if (c < 0x800) {
        out.push(0xC0 | (c >> 6), 0x80 | (c & 63));
      } else if (c >= 0xD800 && c <= 0xDBFF && i + 1 < s.length) {
        d = s.charCodeAt(i + 1);
        if (d >= 0xDC00 && d <= 0xDFFF) {
          c = 0x10000 + ((c - 0xD800) << 10) + (d - 0xDC00);
          i++;
          out.push(0xF0 | (c >> 18), 0x80 | ((c >> 12) & 63), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63));
        } else {
          out.push(0xEF, 0xBF, 0xBD);
        }
      } else {
        out.push(0xE0 | (c >> 12), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63));
      }
    }
    return out;
  }

  function utf8Decode(b) {
    var out = '', i = 0, c, c2, c3, c4;
    while (i < b.length) {
      c = b[i++];
      if (c < 0x80) {
        out += String.fromCharCode(c);
      } else if (c >= 0xC0 && c < 0xE0 && i < b.length) {
        c2 = b[i++];
        out += String.fromCharCode(((c & 31) << 6) | (c2 & 63));
      } else if (c >= 0xE0 && c < 0xF0 && i + 1 < b.length) {
        c2 = b[i++]; c3 = b[i++];
        out += String.fromCharCode(((c & 15) << 12) | ((c2 & 63) << 6) | (c3 & 63));
      } else if (c >= 0xF0 && i + 2 < b.length) {
        c2 = b[i++]; c3 = b[i++]; c4 = b[i++];
        var cp = ((c & 7) << 18) | ((c2 & 63) << 12) | ((c3 & 63) << 6) | (c4 & 63);
        cp -= 0x10000;
        out += String.fromCharCode(0xD800 + (cp >> 10), 0xDC00 + (cp & 1023));
      } else {
        out += '\uFFFD';
      }
    }
    return out;
  }

  function latin1Encode(s) {
    s = String(s == null ? '' : s);
    var out = [];
    for (var i = 0; i < s.length; i++) out.push(s.charCodeAt(i) & 0xFF);
    return out;
  }

  function latin1Decode(b) {
    var out = '';
    for (var i = 0; i < b.length; i++) out += String.fromCharCode(b[i]);
    return out;
  }

  function hexEncode(b) {
    var out = '';
    for (var i = 0; i < b.length; i++) out += HEXD.charAt(b[i] >> 4) + HEXD.charAt(b[i] & 15);
    return out;
  }

  function hexDecode(s) {
    s = String(s == null ? '' : s).replace(/[^0-9a-fA-F]/g, '');
    if (s.length % 2) s = '0' + s;
    var out = [];
    for (var i = 0; i < s.length; i += 2) out.push(parseInt(s.substr(i, 2), 16));
    return out;
  }

  function b64Encode(b) {
    var out = '', i;
    for (i = 0; i + 2 < b.length; i += 3) {
      var n = (b[i] << 16) | (b[i + 1] << 8) | b[i + 2];
      out += B64.charAt((n >> 18) & 63) + B64.charAt((n >> 12) & 63) +
        B64.charAt((n >> 6) & 63) + B64.charAt(n & 63);
    }
    var rest = b.length - i;
    if (rest === 1) {
      var n1 = b[i] << 16;
      out += B64.charAt((n1 >> 18) & 63) + B64.charAt((n1 >> 12) & 63) + '==';
    } else if (rest === 2) {
      var n2 = (b[i] << 16) | (b[i + 1] << 8);
      out += B64.charAt((n2 >> 18) & 63) + B64.charAt((n2 >> 12) & 63) +
        B64.charAt((n2 >> 6) & 63) + '=';
    }
    return out;
  }

  function b64Decode(s) {
    s = String(s == null ? '' : s).replace(/\s+/g, '')
      .replace(/-/g, '+').replace(/_/g, '/');
    while (s.length % 4) s += '=';
    var out = [], i, n;
    for (i = 0; i < s.length; i += 4) {
      var c1 = B64.indexOf(s.charAt(i));
      var c2 = B64.indexOf(s.charAt(i + 1));
      var c3 = B64.indexOf(s.charAt(i + 2));
      var c4 = B64.indexOf(s.charAt(i + 3));
      if (c1 < 0 || c2 < 0) break;
      n = (c1 << 18) | (c2 << 12) | ((c3 < 0 ? 0 : c3) << 6) | (c4 < 0 ? 0 : c4);
      out.push((n >> 16) & 255);
      if (c3 >= 0) out.push((n >> 8) & 255);
      if (c4 >= 0) out.push(n & 255);
    }
    return out;
  }

  function decodeText(s, enc) {
    switch (String(enc || 'utf8').toLowerCase()) {
      case 'utf8': case 'utf-8': case 'text': return utf8Encode(s);
      case 'hex': return hexDecode(s);
      case 'base64': return b64Decode(s);
      case 'latin1': case 'binary': return latin1Encode(s);
      default: throw new Error('不支持的编码 ' + enc);
    }
  }

  function encodeText(b, enc) {
    switch (String(enc || 'hex').toLowerCase()) {
      case 'hex': return hexEncode(b);
      case 'base64': return b64Encode(b);
      case 'utf8': case 'utf-8': case 'text': return utf8Decode(b);
      case 'latin1': case 'binary': return latin1Decode(b);
      default: throw new Error('不支持的编码 ' + enc);
    }
  }

  // ---------------- 哈希 ----------------

  function add32(a, b) { return (a + b) & 0xFFFFFFFF; }

  function md5Bytes(msg) {
    var K = [], i, j;
    for (i = 0; i < 64; i++) K[i] = Math.floor(Math.abs(Math.sin(i + 1)) * 4294967296) | 0;
    var S = [7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
      5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
      4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
      6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21];
    var len = msg.length;
    var words = [], total = (((len + 8) >>> 6) + 1) * 16;
    for (i = 0; i < total; i++) words[i] = 0;
    for (i = 0; i < len; i++) words[i >> 2] |= msg[i] << ((i % 4) * 8);
    words[len >> 2] |= 0x80 << ((len % 4) * 8);
    words[total - 2] = (len * 8) | 0;
    words[total - 1] = Math.floor(len / 536870912);
    var a = 0x67452301, b = 0xEFCDAB89, c = 0x98BADCFE, d = 0x10325476;
    for (i = 0; i < total; i += 16) {
      var oa = a, ob = b, oc = c, od = d, f, g, tmp;
      for (j = 0; j < 64; j++) {
        if (j < 16) { f = (b & c) | (~b & d); g = j; }
        else if (j < 32) { f = (d & b) | (~d & c); g = (5 * j + 1) % 16; }
        else if (j < 48) { f = b ^ c ^ d; g = (3 * j + 5) % 16; }
        else { f = c ^ (b | ~d); g = (7 * j) % 16; }
        tmp = d;
        d = c;
        c = b;
        b = add32(b, rol(add32(add32(a, f | 0), add32(K[j], words[i + g] | 0)), S[j]));
        a = tmp;
      }
      a = add32(a, oa); b = add32(b, ob); c = add32(c, oc); d = add32(d, od);
    }
    var out = [];
    var vals = [a, b, c, d];
    for (i = 0; i < 4; i++) {
      for (j = 0; j < 4; j++) out.push((vals[i] >> (j * 8)) & 255);
    }
    return out;
  }

  function rol(n, s) { return ((n << s) | (n >>> (32 - s))) & 0xFFFFFFFF; }
  function ror(n, s) { return ((n >>> s) | (n << (32 - s))) & 0xFFFFFFFF; }

  function sha1Bytes(msg) {
    var len = msg.length;
    var words = [], total = (((len + 8) >>> 6) + 1) * 16, i;
    for (i = 0; i < total; i++) words[i] = 0;
    for (i = 0; i < len; i++) words[i >> 2] |= msg[i] << (24 - (i % 4) * 8);
    words[len >> 2] |= 0x80 << (24 - (len % 4) * 8);
    words[total - 1] = len * 8;
    var h0 = 0x67452301, h1 = 0xEFCDAB89, h2 = 0x98BADCFE, h3 = 0x10325476, h4 = 0xC3D2E1F0;
    for (i = 0; i < total; i += 16) {
      var w = words.slice(i, i + 16);
      for (var t = 16; t < 80; t++) {
        var x = w[t - 3] ^ w[t - 8] ^ w[t - 14] ^ w[t - 16];
        w[t] = ((x << 1) | (x >>> 31)) & 0xFFFFFFFF;
      }
      var a = h0, b = h1, c = h2, d = h3, e = h4;
      for (t = 0; t < 80; t++) {
        var f, k;
        if (t < 20) { f = (b & c) | (~b & d); k = 0x5A827999; }
        else if (t < 40) { f = b ^ c ^ d; k = 0x6ED9EBA1; }
        else if (t < 60) { f = (b & c) | (b & d) | (c & d); k = 0x8F1BBCDC; }
        else { f = b ^ c ^ d; k = 0xCA62C1D6; }
        var tmp = add32(add32(add32(rol(a, 5), f | 0), add32(e, k)), add32(w[t], 0));
        e = d; d = c; c = rol(b, 30); b = a; a = tmp;
      }
      h0 = add32(h0, a); h1 = add32(h1, b); h2 = add32(h2, c);
      h3 = add32(h3, d); h4 = add32(h4, e);
    }
    var out = [], vals = [h0, h1, h2, h3, h4];
    for (i = 0; i < 5; i++) {
      out.push((vals[i] >>> 24) & 255, (vals[i] >>> 16) & 255, (vals[i] >>> 8) & 255, vals[i] & 255);
    }
    return out;
  }

  var SHA256K = [
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
  ];

  function sha256Bytes(msg) {
    var len = msg.length;
    var total = (((len + 8) >>> 6) + 1) * 16, i;
    var words = [];
    for (i = 0; i < total; i++) words[i] = 0;
    for (i = 0; i < len; i++) words[i >> 2] |= msg[i] << (24 - (i % 4) * 8);
    words[len >> 2] |= 0x80 << (24 - (len % 4) * 8);
    words[total - 1] = len * 8;
    var H0 = 0x6a09e667, H1 = 0xbb67ae85, H2 = 0x3c6ef372, H3 = 0xa54ff53a,
      H4 = 0x510e527f, H5 = 0x9b05688c, H6 = 0x1f83d9ab, H7 = 0x5be0cd19;
    for (i = 0; i < total; i += 16) {
      var w = words.slice(i, i + 16);
      for (var t = 16; t < 64; t++) {
        var s0 = ror(w[t - 15], 7) ^ ror(w[t - 15], 18) ^ (w[t - 15] >>> 3);
        var s1 = ror(w[t - 2], 17) ^ ror(w[t - 2], 19) ^ (w[t - 2] >>> 10);
        w[t] = add32(add32(add32(w[t - 16], s0), w[t - 7]), s1);
      }
      var a = H0, b = H1, c = H2, d = H3, e = H4, f = H5, g = H6, h = H7;
      for (t = 0; t < 64; t++) {
        var S1 = ror(e, 6) ^ ror(e, 11) ^ ror(e, 25);
        var ch = (e & f) ^ (~e & g);
        var temp1 = add32(add32(add32(add32(h, S1), ch | 0), SHA256K[t]), w[t]);
        var S0 = ror(a, 2) ^ ror(a, 13) ^ ror(a, 22);
        var maj = (a & b) ^ (a & c) ^ (b & c);
        var temp2 = add32(S0, maj | 0);
        h = g; g = f; f = e; e = add32(d, temp1);
        d = c; c = b; b = a; a = add32(temp1, temp2);
      }
      H0 = add32(H0, a); H1 = add32(H1, b); H2 = add32(H2, c); H3 = add32(H3, d);
      H4 = add32(H4, e); H5 = add32(H5, f); H6 = add32(H6, g); H7 = add32(H7, h);
    }
    var out = [], vals = [H0, H1, H2, H3, H4, H5, H6, H7];
    for (i = 0; i < 8; i++) {
      out.push((vals[i] >>> 24) & 255, (vals[i] >>> 16) & 255, (vals[i] >>> 8) & 255, vals[i] & 255);
    }
    return out;
  }

  function hashBytes(alg, bytes) {
    switch (String(alg || '').toLowerCase()) {
      case 'md5': return md5Bytes(bytes);
      case 'sha1': return sha1Bytes(bytes);
      case 'sha256': return sha256Bytes(bytes);
      default: throw new Error('不支持的哈希 ' + alg);
    }
  }

  function hmacBytes(alg, key, data) {
    var block = 64;
    if (key.length > block) key = hashBytes(alg, key);
    var ipad = [], opad = [], i;
    for (i = 0; i < block; i++) { ipad[i] = 0x36; opad[i] = 0x5C; }
    for (i = 0; i < key.length; i++) { ipad[i] ^= key[i]; opad[i] ^= key[i]; }
    return hashBytes(alg, opad.concat(hashBytes(alg, ipad.concat(data))));
  }

  // ---------------- AES ----------------

  function gmul(a, b) {
    var p = 0, hi;
    for (var i = 0; i < 8; i++) {
      if (b & 1) p ^= a;
      hi = a & 0x80;
      a = (a << 1) & 0xFF;
      if (hi) a ^= 0x1B;
      b >>= 1;
    }
    return p;
  }

  var SBOX = [], INV_SBOX = [];
  (function () {
    var rot = function (v, n) { return ((v << n) | (v >> (8 - n))) & 0xFF; };
    for (var x = 0; x < 256; x++) {
      var y = 0;
      if (x) {
        y = 1;
        for (var i = 0; i < 254; i++) y = gmul(y, x);
      }
      var s = y ^ rot(y, 1) ^ rot(y, 2) ^ rot(y, 3) ^ rot(y, 4) ^ 0x63;
      SBOX[x] = s & 0xFF;
      INV_SBOX[s & 0xFF] = x;
    }
  })();

  function expandKey(key) {
    var Nk = key.length / 4, Nr = Nk + 6, i;
    if ([16, 24, 32].indexOf(key.length) < 0) throw new Error('AES key 长度必须是 16/24/32 字节');
    var w = [];
    for (i = 0; i < Nk; i++) {
      w[i] = [(key[4 * i] << 24) | (key[4 * i + 1] << 16) | (key[4 * i + 2] << 8) | key[4 * i + 3]];
    }
    var rcon = 1;
    for (i = Nk; i < 4 * (Nr + 1); i++) {
      var t = w[i - 1];
      if (i % Nk === 0) {
        t = subWord(rotWord(t)) ^ (rcon << 24);
        rcon = gmul(rcon, 2);
      } else if (Nk > 6 && i % Nk === 4) {
        t = subWord(t);
      }
      w[i] = (w[i - Nk] ^ t) | 0;
    }
    return { w: w, Nr: Nr };
  }

  function rotWord(t) { return ((t << 8) | (t >>> 24)) & 0xFFFFFFFF; }
  function subWord(t) {
    return (SBOX[(t >>> 24) & 255] << 24) | (SBOX[(t >>> 16) & 255] << 16) |
      (SBOX[(t >>> 8) & 255] << 8) | SBOX[t & 255];
  }

  function addRoundKey(state, rk, round) {
    for (var c = 0; c < 4; c++) {
      var word = rk.w[round * 4 + c] | 0;
      for (var r = 0; r < 4; r++) state[r + 4 * c] ^= (word >>> (24 - r * 8)) & 255;
    }
  }

  function subBytes(s) { for (var i = 0; i < 16; i++) s[i] = SBOX[s[i]]; }
  function invSubBytes(s) { for (var i = 0; i < 16; i++) s[i] = INV_SBOX[s[i]]; }

  function shiftRows(s) {
    var out = s.slice();
    for (var r = 1; r < 4; r++) {
      for (var c = 0; c < 4; c++) out[r + 4 * c] = s[r + 4 * ((c + r) % 4)];
    }
    for (var i = 0; i < 16; i++) s[i] = out[i];
  }

  function invShiftRows(s) {
    var out = s.slice();
    for (var r = 1; r < 4; r++) {
      for (var c = 0; c < 4; c++) out[r + 4 * ((c + r) % 4)] = s[r + 4 * c];
    }
    for (var i = 0; i < 16; i++) s[i] = out[i];
  }

  function mixColumns(s) {
    for (var c = 0; c < 4; c++) {
      var i = 4 * c;
      var a0 = s[i], a1 = s[i + 1], a2 = s[i + 2], a3 = s[i + 3];
      s[i] = gmul(a0, 2) ^ gmul(a1, 3) ^ a2 ^ a3;
      s[i + 1] = a0 ^ gmul(a1, 2) ^ gmul(a2, 3) ^ a3;
      s[i + 2] = a0 ^ a1 ^ gmul(a2, 2) ^ gmul(a3, 3);
      s[i + 3] = gmul(a0, 3) ^ a1 ^ a2 ^ gmul(a3, 2);
    }
  }

  function invMixColumns(s) {
    for (var c = 0; c < 4; c++) {
      var i = 4 * c;
      var a0 = s[i], a1 = s[i + 1], a2 = s[i + 2], a3 = s[i + 3];
      s[i] = gmul(a0, 14) ^ gmul(a1, 11) ^ gmul(a2, 13) ^ gmul(a3, 9);
      s[i + 1] = gmul(a0, 9) ^ gmul(a1, 14) ^ gmul(a2, 11) ^ gmul(a3, 13);
      s[i + 2] = gmul(a0, 13) ^ gmul(a1, 9) ^ gmul(a2, 14) ^ gmul(a3, 11);
      s[i + 3] = gmul(a0, 11) ^ gmul(a1, 13) ^ gmul(a2, 9) ^ gmul(a3, 14);
    }
  }

  function encryptBlock(rk, block) {
    var s = block.slice(0, 16);
    addRoundKey(s, rk, 0);
    for (var round = 1; round < rk.Nr; round++) {
      subBytes(s); shiftRows(s); mixColumns(s); addRoundKey(s, rk, round);
    }
    subBytes(s); shiftRows(s); addRoundKey(s, rk, rk.Nr);
    return s;
  }

  function decryptBlock(rk, block) {
    var s = block.slice(0, 16);
    addRoundKey(s, rk, rk.Nr);
    for (var round = rk.Nr - 1; round > 0; round--) {
      invShiftRows(s); invSubBytes(s); addRoundKey(s, rk, round); invMixColumns(s);
    }
    invShiftRows(s); invSubBytes(s); addRoundKey(s, rk, 0);
    return s;
  }

  function pkcs7Pad(data) {
    var n = 16 - (data.length % 16);
    var out = data.slice();
    for (var i = 0; i < n; i++) out.push(n);
    return out;
  }

  function pkcs7Unpad(data) {
    if (!data.length) return data;
    var n = data[data.length - 1];
    if (n < 1 || n > 16 || n > data.length) return data;
    return data.slice(0, data.length - n);
  }

  function aesRun(opts) {
    opts = opts || {};
    var encrypt = String(opts.op || '').toLowerCase() === 'encrypt';
    var mode = String(opts.mode || 'cbc').toLowerCase();
    var key = decodeText(opts.key, opts.keyEncoding);
    var keyEnc = opts.keyEncoding;
    var ivEnc = opts.ivEncoding || keyEnc;
    var iv = opts.iv == null || opts.iv === '' ? null : decodeText(opts.iv, ivEnc);
    var dataEnc = opts.in || (encrypt ? 'utf8' : 'base64');
    var data = decodeText(opts.data, dataEnc);
    var padding = String(opts.padding == null ? 'pkcs7' : opts.padding).toLowerCase() !== 'none';
    var outEnc = opts.out || (encrypt ? 'base64' : 'utf8');

    if (mode === 'gcm') throw new Error('AES-GCM 暂不支持，请改用 CBC');
    var rk = expandKey(key);

    if (mode === 'ctr') {
      if (!iv || iv.length !== 16) throw new Error('CTR 需要 16 字节 iv');
      var counter = iv.slice();
      var out = [];
      for (var i = 0; i < data.length; i += 16) {
        var ks = encryptBlock(rk, counter);
        var block = data.slice(i, i + 16);
        for (var j = 0; j < block.length; j++) out.push(block[j] ^ ks[j]);
        for (var k = 15; k >= 0; k--) { counter[k] = (counter[k] + 1) & 255; if (counter[k]) break; }
      }
      return encodeText(out, outEnc);
    }

    var chunks = [];
    if (mode === 'ecb') {
      if (padding && encrypt) data = pkcs7Pad(data);
      if (data.length % 16) throw new Error('数据长度不是 16 的倍数（检查 padding）');
      for (var a = 0; a < data.length; a += 16) {
        chunks = chunks.concat(encrypt ? encryptBlock(rk, data.slice(a, a + 16))
          : decryptBlock(rk, data.slice(a, a + 16)));
      }
      if (padding && !encrypt) chunks = pkcs7Unpad(chunks);
      return encodeText(chunks, outEnc);
    }

    if (mode === 'cbc') {
      if (!iv || iv.length !== 16) throw new Error('CBC 需要 16 字节 iv');
      if (padding && encrypt) data = pkcs7Pad(data);
      if (data.length % 16) throw new Error('数据长度不是 16 的倍数（检查 padding）');
      var prev = iv.slice();
      var result = [];
      for (var b = 0; b < data.length; b += 16) {
        var cur = data.slice(b, b + 16);
        if (encrypt) {
          for (var m = 0; m < 16; m++) cur[m] ^= prev[m];
          var enc = encryptBlock(rk, cur);
          result = result.concat(enc);
          prev = enc;
        } else {
          var dec = decryptBlock(rk, cur);
          for (var n = 0; n < 16; n++) dec[n] ^= prev[n];
          result = result.concat(dec);
          prev = cur;
        }
      }
      if (padding && !encrypt) result = pkcs7Unpad(result);
      return encodeText(result, outEnc);
    }

    throw new Error('不支持的 AES 模式 ' + mode);
  }

  function randomHex(n) {
    n = Math.max(1, Math.min(1024, n | 0));
    var out = '';
    for (var i = 0; i < n; i++) {
      out += HEXD.charAt(Math.floor(Math.random() * 16)) + HEXD.charAt(Math.floor(Math.random() * 16));
    }
    return out;
  }

  // ---------------- HTML ----------------

  var VOID_TAGS = { area: 1, base: 1, br: 1, col: 1, embed: 1, hr: 1, img: 1, input: 1, link: 1, meta: 1, param: 1, source: 1, track: 1, wbr: 1 };
  var RAW_TAGS = { script: 1, style: 1, textarea: 1, title: 1 };

  function decodeEntities(s) {
    if (s.indexOf('&') < 0) return s;
    return s.replace(/&(#x?[0-9a-fA-F]+|[a-zA-Z][a-zA-Z0-9]+);/g, function (m, body) {
      if (body.charAt(0) === '#') {
        var code = body.charAt(1).toLowerCase() === 'x' ? parseInt(body.substr(2), 16) : parseInt(body.substr(1), 10);
        return isNaN(code) ? m : String.fromCharCode(code);
      }
      var map = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: '\u00A0' };
      return map[body.toLowerCase()] != null ? map[body.toLowerCase()] : m;
    });
  }

  function element(tag, attrs, parent) {
    return { tag: tag, attrs: attrs || {}, children: [], parent: parent || null, text: '' };
  }

  function parseHTML(text) {
    var root = element('#document', {}, null);
    var stack = [root];
    var src = String(text == null ? '' : text);
    var i = 0, len = src.length;

    function appendText(txt) {
      if (!txt) return;
      var node = stack[stack.length - 1];
      node.children.push({ tag: '#text', attrs: {}, children: [], parent: node, text: decodeEntities(txt) });
    }

    while (i < len) {
      var lt = src.indexOf('<', i);
      if (lt < 0) { appendText(src.slice(i)); break; }
      if (lt > i) appendText(src.slice(i, lt));
      if (src.substr(lt, 4) === '<!--') {
        var endComment = src.indexOf('-->', lt + 4);
        i = endComment < 0 ? len : endComment + 3;
        continue;
      }
      if (src.charAt(lt + 1) === '!') {
        var endDecl = src.indexOf('>', lt);
        i = endDecl < 0 ? len : endDecl + 1;
        continue;
      }
      var close = src.charAt(lt + 1) === '/';
      var gt = src.indexOf('>', lt + 1);
      if (gt < 0) { appendText(src.slice(lt)); break; }
      var inside = src.slice(lt + 1, gt);
      if (close) {
        var closeName = inside.replace(/^\s*\/\s*/, '').trim().toLowerCase().split(/\s+/)[0];
        for (var d = stack.length - 1; d > 0; d--) {
          if (stack[d].tag === closeName) { stack.length = d; break; }
        }
        i = gt + 1;
        continue;
      }
      var selfClose = /\/\s*$/.test(inside);
      var match = /^([a-zA-Z][a-zA-Z0-9:_-]*)([\s\S]*)$/.exec(inside);
      if (!match) { appendText(src.slice(lt, gt + 1)); i = gt + 1; continue; }
      var tag = match[1].toLowerCase();
      var attrs = {};
      var attrText = match[2].replace(/\/\s*$/, '');
      var re = /([^\s=\/>]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'\x60=<>]+)))?/g;
      var am;
      while ((am = re.exec(attrText))) {
        var name = am[1].toLowerCase();
        var value = am[2] != null ? am[2] : am[3] != null ? am[3] : am[4] != null ? am[4] : '';
        if (name.charAt(0) !== '/') attrs[name] = decodeEntities(value);
      }
      var node = element(tag, attrs, stack[stack.length - 1]);
      stack[stack.length - 1].children.push(node);
      i = gt + 1;
      if (VOID_TAGS[tag] || selfClose) continue;
      if (RAW_TAGS[tag]) {
        var lower = src.toLowerCase();
        var closeAt = lower.indexOf('</' + tag, i);
        var content = closeAt < 0 ? src.slice(i) : src.slice(i, closeAt);
        if (content) node.children.push({ tag: '#text', attrs: {}, children: [], parent: node, text: content });
        if (closeAt < 0) { i = len; } else {
          var rawEnd = src.indexOf('>', closeAt);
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
    for (var i = 0; i < node.children.length; i++) {
      if (node.children[i].tag !== '#text') out.push(node.children[i]);
    }
    return out;
  }

  function textOf(node) {
    if (node.tag === '#text') return node.text;
    var out = '';
    for (var i = 0; i < node.children.length; i++) out += textOf(node.children[i]);
    return out;
  }

  function collapseSpace(s) {
    return String(s == null ? '' : s).split(/\s+/).join(' ').replace(/^ | $/g, '');
  }

  function escapeHtml(s) {
    return String(s == null ? '' : s)
      .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
  }

  function innerHtml(node) {
    var out = '';
    for (var i = 0; i < node.children.length; i++) out += outerHtml(node.children[i]);
    return out;
  }

  function outerHtml(node) {
    if (node.tag === '#text') return escapeHtml(node.text);
    var attrs = '';
    for (var k in node.attrs) {
      if (Object.prototype.hasOwnProperty.call(node.attrs, k)) {
        attrs += ' ' + k + '="' + String(node.attrs[k]).replace(/"/g, '&quot;') + '"';
      }
    }
    if (VOID_TAGS[node.tag]) return '<' + node.tag + attrs + '>';
    return '<' + node.tag + attrs + '>' + innerHtml(node) + '</' + node.tag + '>';
  }

  // ---- 选择器 ----

  function splitOutside(s, sep) {
    var out = [], cur = '', depth = 0, quote = null, ch;
    for (var i = 0; i < s.length; i++) {
      ch = s.charAt(i);
      if (quote) { cur += ch; if (ch === quote) quote = null; continue; }
      if (ch === '"' || ch === "'") { quote = ch; cur += ch; continue; }
      if (ch === '[' || ch === '(') depth++;
      else if (ch === ']' || ch === ')') depth--;
      if (ch === sep && depth === 0) { out.push(cur); cur = ''; } else cur += ch;
    }
    out.push(cur);
    return out;
  }

  function parseCompound(text) {
    var out = { tag: '', classes: [], id: '', attr: [], pseudo: [] };
    var s = text, i = 0, len = s.length;
    var readIdent = function () {
      var start = i, ch;
      while (i < len) {
        ch = s.charAt(i);
        if (/[a-zA-Z0-9_\-]/.test(ch) || ch === '\\') i++;
        else break;
      }
      return s.slice(start, i).replace(/\\(.)/g, '$1');
    };
    if (s.charAt(0) === '*') { out.tag = '*'; i = 1; } else if (/[a-zA-Z]/.test(s.charAt(0))) {
      out.tag = readIdent().toLowerCase();
    }
    while (i < len) {
      var ch = s.charAt(i);
      if (ch === '#') { i++; out.id = readIdent(); }
      else if (ch === '.') { i++; out.classes.push(readIdent()); }
      else if (ch === '[') {
        var depth = 1, start = ++i, quote = null;
        while (i < len && depth > 0) {
          var c = s.charAt(i);
          if (quote) { if (c === quote) quote = null; }
          else if (c === '"' || c === "'") quote = c;
          else if (c === '[') depth++;
          else if (c === ']') depth--;
          i++;
        }
        out.attr.push(s.slice(start, i - 1).trim());
      }
      else if (ch === ':') {
        i++;
        var name = readIdent().toLowerCase();
        var arg = '';
        if (s.charAt(i) === '(') {
          var d2 = 1, st2 = ++i, q2 = null;
          while (i < len && d2 > 0) {
            var c2 = s.charAt(i);
            if (q2) { if (c2 === q2) q2 = null; }
            else if (c2 === '"' || c2 === "'") q2 = c2;
            else if (c2 === '(') d2++;
            else if (c2 === ')') d2--;
            i++;
          }
          arg = s.slice(st2, i - 1);
        }
        out.pseudo.push({ name: name, arg: arg });
      }
      else i++;
    }
    return out;
  }

  function parseSelector(selector) {
    var groups = [];
    var rawGroups = splitOutside(String(selector || ''), ',');
    for (var g = 0; g < rawGroups.length; g++) {
      var text = rawGroups[g].trim();
      if (!text) continue;
      var parts = [], cur = '', pending = ' ', quote = null, depth = 0;
      var flush = function () {
        if (cur) { parts.push({ comb: pending, c: parseCompound(cur) }); cur = ''; pending = ' '; }
      };
      for (var i = 0; i < text.length; i++) {
        var ch = text.charAt(i);
        if (quote) { cur += ch; if (ch === quote) quote = null; continue; }
        if (ch === '"' || ch === "'") { quote = ch; cur += ch; continue; }
        if (ch === '[' || ch === '(') depth++;
        else if (ch === ']' || ch === ')') depth--;
        if (depth === 0 && (ch === '>' || ch === '+' || ch === '~')) {
          flush(); pending = ch; continue;
        }
        if (depth === 0 && /\s/.test(ch)) { flush(); continue; }
        cur += ch;
      }
      flush();
      if (parts.length) groups.push(parts);
    }
    return groups;
  }

  function nthMatch(arg, pos, count) {
    var t = String(arg || '').replace(/\s+/g, '').toLowerCase();
    var a = 0, b = 0, m;
    if (t === 'odd') { a = 2; b = 1; }
    else if (t === 'even') { a = 2; b = 0; }
    else if ((m = /^([+-]?\d*)n([+-]?\d+)?$/.exec(t))) {
      a = m[1] === '' || m[1] === '+' ? 1 : m[1] === '-' ? -1 : parseInt(m[1], 10);
      b = m[2] ? parseInt(m[2], 10) : 0;
    } else if (/^[+-]?\d+$/.test(t)) { b = parseInt(t, 10); }
    else return pos === count;
    if (a === 0) return pos === b;
    var diff = pos - b;
    return diff % a === 0 && diff / a >= 0;
  }

  function matchAttr(node, expr) {
    var m = /^([^\s~^$*|!=]+)\s*(?:([~^$*|!]?=)\s*(?:"([^"]*)"|'([^']*)'|([^\s\]]+)))?\s*(i)?$/.exec(expr);
    if (!m) return false;
    var name = m[1].toLowerCase();
    var op = m[2];
    var value = m[3] != null ? m[3] : m[4] != null ? m[4] : m[5] != null ? m[5] : '';
    var has = Object.prototype.hasOwnProperty.call(node.attrs, name);
    if (!op) return has;
    if (!has) return op === '!=';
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

  function matchCompound(node, c) {
    if (!node || node.tag === '#text' || node.tag === '#document') return false;
    if (c.tag && c.tag !== '*' && node.tag !== c.tag) return false;
    if (c.id && node.attrs.id !== c.id) return false;
    var classes = String(node.attrs['class'] || '').split(/\s+/);
    for (var i = 0; i < c.classes.length; i++) {
      var found = false;
      for (var j = 0; j < classes.length; j++) if (classes[j] === c.classes[i]) { found = true; break; }
      if (!found) return false;
    }
    for (i = 0; i < c.attr.length; i++) if (!matchAttr(node, c.attr[i])) return false;
    for (i = 0; i < c.pseudo.length; i++) {
      var p = c.pseudo[i];
      if (p.name === 'first-child') {
        var sib = elementChildren(node.parent || { children: [] });
        if (!sib.length || sib[0] !== node) return false;
      } else if (p.name === 'last-child') {
        var sib2 = elementChildren(node.parent || { children: [] });
        if (!sib2.length || sib2[sib2.length - 1] !== node) return false;
      } else if (p.name === 'nth-child') {
        var sib3 = elementChildren(node.parent || { children: [] });
        var pos = sib3.indexOf(node) + 1;
        if (!nthMatch(p.arg, pos, sib3.length)) return false;
      } else if (p.name === 'not') {
        var inner = parseCompound(p.arg.trim());
        if (matchCompound(node, inner)) return false;
      } else if (p.name === 'contains') {
        var q = p.arg.replace(/^["']|["']$/g, '');
        if (textOf(node).indexOf(q) < 0) return false;
      } else if (p.name === 'empty') {
        if (node.children.length) return false;
      } else if (p.name === 'first') {
        continue;
      } else {
        continue;
      }
    }
    return true;
  }

  function prevElementSibling(node) {
    var sib = elementChildren(node.parent || { children: [] });
    var idx = sib.indexOf(node);
    return idx > 0 ? sib[idx - 1] : null;
  }

  function matchesGroup(node, group) {
    var idx = group.length - 1;
    if (!matchCompound(node, group[idx].c)) return false;
    var comb = group[idx].comb, cur = node;
    idx--;
    while (idx >= 0) {
      var part = group[idx];
      if (comb === '>') {
        cur = cur.parent;
        if (!cur || cur.tag === '#document' || !matchCompound(cur, part.c)) return false;
      } else if (comb === ' ') {
        do { cur = cur.parent; } while (cur && cur.tag !== '#document' && !matchCompound(cur, part.c));
        if (!cur || cur.tag === '#document') return false;
      } else if (comb === '+') {
        cur = prevElementSibling(cur);
        if (!cur || !matchCompound(cur, part.c)) return false;
      } else if (comb === '~') {
        var found = null;
        var sib = elementChildren(cur.parent || { children: [] });
        var at = sib.indexOf(cur);
        for (var i = at - 1; i >= 0; i--) {
          if (matchCompound(sib[i], part.c)) { found = sib[i]; break; }
        }
        if (!found) return false;
        cur = found;
      }
      comb = part.comb;
      idx--;
    }
    return true;
  }

  function walk(node, visit) {
    for (var i = 0; i < node.children.length; i++) {
      var child = node.children[i];
      if (child.tag === '#text') continue;
      if (visit(child) === false) return false;
      if (walk(child, visit) === false) return false;
    }
    return true;
  }

  function selectAll(context, selector) {
    var groups = parseSelector(selector);
    if (!groups.length) return [];
    var out = [], seen = [];
    walk(context, function (node) {
      for (var g = 0; g < groups.length; g++) {
        if (matchesGroup(node, groups[g])) {
          if (seen.indexOf(node) < 0) { seen.push(node); out.push(node); }
          break;
        }
      }
      return true;
    });
    return out;
  }

  function makeNode(node) {
    return {
      text: function () {
        var raw = textOf(node);
        if (node.tag === 'script' || node.tag === 'style') return raw;
        return collapseSpace(raw);
      },
      html: function () { return node.tag === '#document' ? innerHtml(node) : innerHtml(node); },
      outerHtml: function () { return outerHTMLOf(node); },
      attr: function (k) {
        var name = String(k == null ? '' : k).toLowerCase();
        return node.attrs && node.attrs[name] != null ? String(node.attrs[name]) : '';
      },
      select: function (q) {
        return selectAll(node, String(q)).map(function (n) { return makeNode(n); });
      },
      selectFirst: function (q) {
        var rows = selectAll(node, String(q));
        return rows.length ? makeNode(rows[0]) : null;
      }
    };
  }

  function outerHTMLOf(node) {
    if (node.tag === '#document') return innerHtml(node);
    return outerHtml(node);
  }

  // ---------------- m3u8 / packer ----------------

  function parseM3U8(text, base) {
    var abs = function (u) {
      if (!base) return u;
      try {
        if (/^https?:\/\//i.test(u)) return u;
        var b = String(base).replace(/[^\/]*$/, '');
        if (u.charAt(0) === '/') {
          var m = /^(https?:\/\/[^\/]+)/i.exec(String(base));
          return (m ? m[1] : '') + u;
        }
        return b + u;
      } catch (e) { return u; }
    };
    var variants = [], segments = [], key = null;
    var pendingVariant = null, pendingDuration = null;
    var lines = String(text == null ? '' : text).split(/\r?\n/);
    for (var i = 0; i < lines.length; i++) {
      var line = lines[i].replace(/^\s+|\s+$/g, '');
      if (!line) continue;
      if (line.indexOf('#EXT-X-STREAM-INF:') === 0) {
        pendingVariant = parseAttrs(line.slice(18));
      } else if (line.indexOf('#EXTINF:') === 0) {
        pendingDuration = parseFloat(line.slice(8).split(',')[0]);
      } else if (line.indexOf('#EXT-X-KEY:') === 0) {
        var a = parseAttrs(line.slice(11));
        key = { method: a.METHOD || '', uri: a.URI ? abs(a.URI) : '', iv: a.IV || '' };
      } else if (line.charAt(0) !== '#') {
        if (pendingVariant) {
          variants.push({
            url: abs(line),
            bandwidth: parseInt(pendingVariant.BANDWIDTH || '0', 10) || 0,
            resolution: pendingVariant.RESOLUTION || '',
            name: pendingVariant.NAME || ''
          });
          pendingVariant = null;
        } else {
          segments.push({ url: abs(line), duration: pendingDuration || 0 });
          pendingDuration = null;
        }
      }
    }
    var out = { variants: variants, segments: segments };
    if (key) out.key = key;
    return out;
  }

  function parseAttrs(line) {
    var out = {}, re = /([A-Z0-9-]+)=("[^"]*"|[^,]*)/g, m;
    while ((m = re.exec(line))) {
      out[m[1]] = m[2].replace(/^"|"$/g, '');
    }
    return out;
  }

  function unpackPacker(js) {
    var m = /eval\(function\(p,a,c,k,e,[rd]\)\{[\s\S]*?\}\('([\s\S]*?)',(\d+),(\d+),'([\s\S]*?)'\.split\('\|'\)/i.exec(String(js || ''));
    if (!m) return '';
    var payload = m[1], radix = parseInt(m[2], 10) || 62, count = parseInt(m[3], 10), words = m[4].split('|');
    var unbasename = function (c) {
      if (c < 10) return String.fromCharCode(48 + c);
      if (c < 36) return String.fromCharCode(97 + c - 10);
      return String.fromCharCode(65 + c - 36);
    };
    var decode = function (word) {
      var out = '', i = 0;
      while (i < word.length) {
        var c = 0, digits = 0;
        while (i < word.length) {
          var code = word.charCodeAt(i++);
          var v;
          if (code >= 48 && code <= 57) v = code - 48;
          else if (code >= 97 && code <= 122) v = code - 97 + 10;
          else if (code >= 65 && code <= 90) v = code - 65 + 36;
          else break;
          c = c * radix + v; digits++;
        }
        out += digits ? (words[c] && words[c].length ? words[c] : unbasename(c)) : '\\';
      }
      return out;
    };
    while (count--) if (!words[count]) words[count] = decode(unbasename(count));
    return payload.replace(/\b\w+\b/g, function (w) { return w; });
  }

  // ---------------- 挂到 host ----------------

  var storagePrefix = 'idj-storage-';
  var memory = {};
  function storageGet(k) {
    var key = storagePrefix + String(k);
    try {
      if (typeof H.loadState === 'function') {
        var raw = H.loadState(key);
        if (raw) return JSON.parse(raw);
      }
    } catch (e) {}
    return memory[key];
  }
  function storageSet(k, v) {
    var key = storagePrefix + String(k);
    memory[key] = v;
    try {
      if (typeof H.saveState === 'function') H.saveState(key, JSON.stringify(v));
    } catch (e) {}
  }

  var request = function (options) {
    options = options || {};
    var headers = options.headers || {};
    var payload = {
      url: options.url,
      method: options.method || 'GET',
      headers: headers,
      body: options.body,
      anyStatus: true,
      followRedirects: options.redirect !== 'manual'
    };
    // 把 idj 的直连/超时/限长参数透给本站 fetch，别让它们静默丢掉。
    if (options.direct) payload.direct = true;
    if (options.timeoutMs) payload.timeoutMs = options.timeoutMs;
    if (options.limit) payload.limit = options.limit;
    if (options.binary) payload.binary = true;
    var response = H.fetch(payload);
    var body = response && response.body != null ? response.body : '';
    if (typeof body !== 'string') {
      try { body = String(body); } catch (e) { body = ''; }
    }
    return {
      status: response && response.status ? response.status : 0,
      body: body,
      url: options.url,
      headers: (response && response.headers) || {}
    };
  };

  var httpApi = function (options) { return request(options); };
  httpApi.request = function (options) { return request(options); };
  httpApi.get = function (url, options) {
    var copy = {};
    for (var k in (options || {})) if (Object.prototype.hasOwnProperty.call(options, k)) copy[k] = options[k];
    copy.url = url;
    return request(copy);
  };
  httpApi.post = function (url, body, options) {
    var copy = {};
    for (var k in (options || {})) if (Object.prototype.hasOwnProperty.call(options, k)) copy[k] = options[k];
    copy.url = url; copy.method = 'POST'; copy.body = body;
    return request(copy);
  };
  httpApi.allowed = function () { return true; };
  H.http = httpApi;

  H.version = { app: '1.5.0', spec: 'idj1' };
  H.has = function (cap) {
    var caps = { http: 1, 'http.direct': 1, 'http.cookies': 1, cookie: 1, cookieShare: 1, html: 1,
      'crypto.hash': 1, 'crypto.hmac': 1, 'crypto.aes': 1, codec: 1, m3u8: 1, storage: 1,
      settings: 1, url: 1 };
    return !!caps[String(cap)];
  };

  H.html = {
    parse: function (text, baseUrl) { return makeNode(parseHTML(text)); }
  };

  H.crypto = {
    md5: function (s, o) { return encodeText(hashBytes('md5', decodeText(s, o && o.in)), (o && o.out) || 'hex'); },
    sha1: function (s, o) { return encodeText(hashBytes('sha1', decodeText(s, o && o.in)), (o && o.out) || 'hex'); },
    sha256: function (s, o) { return encodeText(hashBytes('sha256', decodeText(s, o && o.in)), (o && o.out) || 'hex'); },
    sha512: function () { throw new Error('SHA-512 暂不支持'); },
    hmac: function (alg, key, data, o) {
      o = o || {};
      var k = decodeText(key, o.keyEncoding);
      var d = decodeText(data, o.in);
      return encodeText(hmacBytes(alg, k, d), o.out || 'hex');
    },
    aes: function (o) { return aesRun(o); },
    rsa: function () { throw new Error('RSA 暂不支持'); },
    randomHex: function (n) { return randomHex(n); }
  };

  H.codec = {
    base64Encode: function (s, o) { return encodeText(decodeText(s, o && o.from), 'base64'); },
    base64Decode: function (s, o) { return encodeText(decodeText(s, 'base64'), (o && o.to) || 'utf8'); },
    hexEncode: function (s, o) { return encodeText(decodeText(s, o && o.from), 'hex'); },
    convert: function (s, from, to) { return encodeText(decodeText(s, from), to); },
    gunzip: function () { throw new Error('gunzip 暂不支持'); },
    unpackPacker: function (js) { return unpackPacker(js); }
  };

  H.m3u8 = { parse: function (text, baseUrl) { return parseM3U8(text, baseUrl); } };

  H.url = H.url || {};
  if (!H.url.resolve) {
    H.url.resolve = function (base, rel) {
      try {
        if (/^https?:\/\//i.test(rel)) return rel;
        if (rel.charAt(0) === '/') {
          var m = /^(https?:\/\/[^\/]+)/i.exec(String(base));
          return (m ? m[1] : '') + rel;
        }
        if (/^\.\.?\//.test(rel)) {
          var parts = String(base).split('?')[0].split('/');
          parts.pop();
          var relParts = rel.split('/');
          for (var i = 0; i < relParts.length; i++) {
            if (relParts[i] === '..') parts.pop();
            else if (relParts[i] !== '.') parts.push(relParts[i]);
          }
          return parts.join('/');
        }
        return String(base).replace(/[^\/]*$/, '') + rel;
      } catch (e) { return rel; }
    };
  }
  if (!H.url.encodeForm) {
    H.url.encodeForm = function (obj) {
      var out = [];
      for (var k in (obj || {})) {
        if (Object.prototype.hasOwnProperty.call(obj, k)) {
          out.push(encodeURIComponent(k) + '=' + encodeURIComponent(obj[k] == null ? '' : String(obj[k])));
        }
      }
      return out.join('&');
    };
  }

  if (typeof H.cookieGet === 'function' && typeof H.cookieSet === 'function') {
    // 用宿主按模块保存的 Cookie 罐：iDuanJu 的 host.http 会自动带本插件 cookie。
    H.cookie = {
      get: function (url, name) {
        try { return H.cookieGet(String(url), String(name == null ? '' : name)) || ''; } catch (e) { return ''; }
      },
      set: function (url, name, value) {
        try { H.cookieSet(String(url), String(name), String(value == null ? '' : value)); } catch (e) {}
      }
    };
  } else if (!H.cookie) {
    H.cookie = { get: function () { return ''; }, set: function () {} };
  }

  H.storage = {
    get: function (k) { return storageGet(k); },
    set: function (k, v) { storageSet(k, v); },
    remove: function (k) { storageSet(k, null); }
  };
  H.settings = H.settings || {};
  H.error = H.error || function (code, message) {
    var failure = new Error(message == null ? code : message);
    failure.code = code || 'E_INTERNAL';
    return failure;
  };
  H.log = H.log || function () {};

  // 沙箱没有事件循环：setTimeout 立即执行回调（延迟被忽略）。
  // 这样 await new Promise(r => setTimeout(r, ms)) 能在本次调用内结算，
  // 不会把 Promise 永远挂在 pending 上。
  var G = (typeof globalThis !== 'undefined') ? globalThis : this;
  if (G && typeof G.setTimeout !== 'function') {
    var timerSeq = 0;
    G.setTimeout = function (fn) {
      var args = [];
      for (var i = 2; i < arguments.length; i++) args.push(arguments[i]);
      if (typeof fn === 'function') {
        try { fn.apply(null, args); } catch (e) {}
      }
      return ++timerSeq;
    };
    G.setInterval = function (fn) {
      try { if (typeof fn === 'function') fn(); } catch (e) {}
      return ++timerSeq;
    };
    G.clearTimeout = function () {};
    G.clearInterval = function () {};
    G.queueMicrotask = function (fn) {
      try { if (typeof fn === 'function') fn(); } catch (e) {}
    };
  }

  var consoleApi = { log: H.log, info: H.log, warn: H.log, error: H.log };
  if (typeof globalThis !== 'undefined') globalThis.console = consoleApi;
  else if (typeof console === 'undefined') console = consoleApi;
})();
`

// idjAdaptedSource 把 idj1 插件脚本改写成能由本站模块运行时加载的形式。
//
// 返回值已是 `module.exports = {...}` 结尾的普通脚本，可直接交给
// parseModule 编译。
func idjAdaptedSource(code []byte) ([]byte, error) {
	text := strings.TrimSpace(string(code))
	text = strings.TrimPrefix(text, "\ufeff")
	if text == "" {
		return nil, errors.New("插件脚本为空")
	}
	if !idjExportDefaultPattern.MatchString(text) {
		// 已经是 module.exports 写法（少数插件直接按本站格式写）：语法不改正，
		// 但兼容垫片仍要注入——它们同样会调 host.html / host.crypto。
		if strings.Contains(text, "module.exports") {
			return []byte(idjShimSource + "\n" + text), nil
		}
		return nil, errors.New("插件脚本缺少 export default，无法识别")
	}
	// export default {...} → module.exports = {...}
	rewritten := idjExportDefaultPattern.ReplaceAllString(text, "module.exports = ")
	// 垫片放在最前面：它要在脚本引用 host.http 之前就把成员补齐。
	var builder strings.Builder
	builder.WriteString(idjShimSource)
	builder.WriteString("\n")
	builder.WriteString(rewritten)
	return []byte(builder.String()), nil
}

// idjExportsDefault 判断脚本是否用的是 idj1 的 export default 写法。
func idjExportsDefault(code []byte) bool {
	return idjExportDefaultPattern.MatchString(string(code))
}
