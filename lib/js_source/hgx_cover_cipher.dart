import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;

import '../core_bridge.dart';
import '../portable_data.dart';

/// HGhubX 源包声明的加密封面（`manifest.media.imageDecrypt`）。
///
/// 参考宿主是 Rust 外壳，封面统一走 `/img` 本地代理：下载原始字节，不是已知
/// 图片格式就用源包声明的 AES-128-CBC 参数解一次。沙箱没有图片代理，所以由
/// `hgx_prelude.js` 把参数编进封面地址：
///
/// ```
/// hgxpic://aes128cbc.<key-b64url>.<iv-b64url>.<原始-URL-b64url>
/// ```
///
/// Dart 侧在 `NativeRepository.cover()` 里认出这个前缀，本地下载 + 解密 + 落盘
/// 到缓存目录，之后和普通封面一样交给 `Image.file`。这样：
/// 1. 只有声明了 `media.imageDecrypt` 的源才会出现这个地址，其它源一字不变；
/// 2. key/iv 跟着单张封面走，不需要把 manifest 一路传到图片管线里。
class HgxSealedImage {
  const HgxSealedImage({
    required this.url,
    required this.key,
    required this.iv,
    this.referer = '',
  });

  static const scheme = 'hgxpic://';
  static const _algorithm = 'aes128cbc';

  final String url;
  final Uint8List key;
  final Uint8List iv;

  /// 取图时带的 Referer（源站根地址）；没有就退回图片自己的域名。
  final String referer;

  /// 解析不了的（旧缓存、手工改过的地址）一律返回 null，交回原有链路。
  static HgxSealedImage? tryParse(String value) {
    if (!value.startsWith(scheme)) return null;
    final parts = value.substring(scheme.length).split('.');
    if (parts.length != 4 && parts.length != 5) return null;
    if (parts[0] != _algorithm) return null;
    final key = _decode16(parts[1]);
    final iv = _decode16(parts[2]);
    if (key == null || iv == null) return null;
    final String url;
    try {
      url = utf8.decode(base64Url.decode(base64Url.normalize(parts[3])));
    } catch (_) {
      return null;
    }
    if (!url.startsWith('http://') && !url.startsWith('https://')) return null;
    var referer = '';
    if (parts.length == 5) {
      try {
        referer = utf8.decode(base64Url.decode(base64Url.normalize(parts[4])));
      } catch (_) {
        referer = '';
      }
      if (!referer.startsWith('http://') && !referer.startsWith('https://')) {
        referer = '';
      }
    }
    return HgxSealedImage(url: url, key: key, iv: iv, referer: referer);
  }

  /// 拼地址：只给测试和 Dart 侧自检用，真正生成在 prelude 里。
  static String build({
    required String url,
    required List<int> key,
    required List<int> iv,
    String referer = '',
  }) {
    String enc(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');
    final sealed =
        '$scheme$_algorithm.${enc(key)}.${enc(iv)}.${enc(utf8.encode(url))}';
    if (referer.isEmpty) return sealed;
    return '$sealed.${enc(utf8.encode(referer))}';
  }

  static Uint8List? _decode16(String text) {
    try {
      final bytes = base64Url.decode(base64Url.normalize(text));
      return bytes.length == 16 ? Uint8List.fromList(bytes) : null;
    } catch (_) {
      return null;
    }
  }
}

/// 封面下载 / 解密 / 落盘。同一张封面并发请求共享一次下载。
abstract final class HgxCoverCache {
  static const _maxBytes = 16 * 1024 * 1024;
  static const _maxFiles = 600;
  static const _keepFiles = 400;

  static final _pending = <String, Future<String>>{};
  static Directory? _directory;
  static DateTime? _prunedAt;

  /// 测试用：跳过 `path_provider`，把封面写到指定目录。
  static Directory? debugDirectory;

  static Future<String> load(HgxSealedImage image, {bool force = false}) {
    final key = '${image.url}\u0000${image.key}\u0000${image.iv}';
    final running = _pending[key];
    if (running != null) return running;
    late final Future<String> tracked;
    tracked = _load(image, force: force).whenComplete(() {
      if (identical(_pending[key], tracked)) _pending.remove(key);
    });
    _pending[key] = tracked;
    return tracked;
  }

  static Future<String> _load(
    HgxSealedImage image, {
    bool force = false,
  }) async {
    final directory = await _cacheDirectory();
    // 文件名带上密钥：源包升级换了 key/iv 时不会继续吐旧图。
    final digest = sha256
        .convert(
          utf8.encode(
            '${image.url}\u0000${base64Url.encode(image.key)}'
            '\u0000${base64Url.encode(image.iv)}',
          ),
        )
        .toString();
    final target = File(path.join(directory.path, '$digest.img'));
    if (!force && await _exists(target)) {
      unawaited(_touch(target));
      return target.path;
    }
    final bytes = await _download(image.url, referer: image.referer).timeout(
      const Duration(seconds: 25),
      onTimeout: () => throw AppFailure('封面下载超时，请重试'),
    );
    final plain = HgxImageCipher.unseal(bytes, image.key, image.iv);
    await directory.create(recursive: true);
    final part = File('${target.path}.part');
    await part.writeAsBytes(plain, flush: true);
    if (await target.exists()) await target.delete();
    await part.rename(target.path);
    unawaited(_prune(directory));
    return target.path;
  }

  static Future<bool> _exists(File file) async {
    try {
      return await file.length() > 0;
    } on FileSystemException {
      return false;
    }
  }

  static Future<void> _touch(File file) async {
    try {
      await file.setLastModified(DateTime.now());
    } on FileSystemException {
      // 只是给 LRU 续命，失败不影响显示。
    }
  }

  static Future<Directory> _cacheDirectory() async {
    final override = debugDirectory;
    if (override != null) return override;
    final cached = _directory;
    if (cached != null) return cached;
    final root = Directory(await appCacheDirectory());
    final directory = Directory(path.join(root.path, 'hgx-covers'));
    _directory = directory;
    return directory;
  }

  static Future<Uint8List> _download(String url, {String referer = ''}) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme) throw AppFailure('封面地址无效');
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 12);
    try {
      final request = await client.getUrl(uri);
      request.headers.set(
        HttpHeaders.userAgentHeader,
        'Mozilla/5.0 (guoapp js sandbox)',
      );
      request.headers.set(
        HttpHeaders.refererHeader,
        referer.isNotEmpty ? referer : '${uri.scheme}://${uri.host}/',
      );
      request.headers.set(HttpHeaders.acceptHeader, 'image/*,*/*;q=0.8');
      final response = await request.close().timeout(
        const Duration(seconds: 20),
      );
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        throw AppFailure('封面下载失败（HTTP ${response.statusCode}）');
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in response) {
        builder.add(chunk);
        if (builder.length > _maxBytes) throw AppFailure('封面内容超出上限');
      }
      final bytes = builder.takeBytes();
      if (bytes.isEmpty) throw AppFailure('封面内容为空');
      return bytes;
    } on SocketException {
      throw AppFailure('封面下载失败，请检查网络');
    } on HttpException {
      throw AppFailure('封面下载失败，请检查网络');
    } on TimeoutException {
      throw AppFailure('封面下载超时，请重试');
    } finally {
      client.close(force: true);
    }
  }

  /// 解密后的图片和内核那套封面缓存互不记账，简单按数量做一次 LRU 清理。
  static Future<void> _prune(Directory directory) async {
    final now = DateTime.now();
    if (_prunedAt != null &&
        now.difference(_prunedAt!) < const Duration(minutes: 5)) {
      return;
    }
    _prunedAt = now;
    try {
      final files = await directory
          .list(followLinks: false)
          .where((item) => item is File)
          .cast<File>()
          .toList();
      for (final file in files) {
        if (file.path.endsWith('.part')) {
          final stat = await file.stat();
          if (now.difference(stat.modified) > const Duration(minutes: 2)) {
            await file.delete();
          }
        }
      }
      final images = files.where((file) => !file.path.endsWith('.part'));
      if (images.length <= _maxFiles) return;
      final ranked = <(File, DateTime)>[];
      for (final file in images) {
        final stat = await file.stat();
        ranked.add((file, stat.modified));
      }
      ranked.sort((a, b) => a.$2.compareTo(b.$2));
      for (final entry in ranked.take(ranked.length - _keepFiles)) {
        await entry.$1.delete();
      }
    } on FileSystemException {
      // 清缓存和写盘撞车时不值得打断显示。
    }
  }

  /// 用户点「清除缓存」时一起清掉。
  static Future<void> clear() async {
    _pending.clear();
    final directory = _directory;
    if (directory == null) return;
    try {
      if (await directory.exists()) await directory.delete(recursive: true);
    } on FileSystemException {
      // 忽略：下次写入时会重建。
    }
  }
}

/// AES-128-CBC 解密（PKCS#7）。只为本机封面准备，不追求通用。
abstract final class HgxImageCipher {
  static Uint8List unseal(Uint8List bytes, Uint8List key, Uint8List iv) {
    if (key.length != 16 || iv.length != 16) throw AppFailure('封面解密参数无效');
    // 参考实现同样的顺序：已经是图片就不动，否则才解密。
    if (_kindOf(bytes) != null) return bytes;
    final plain = decryptCbc(bytes, key, iv);
    final stripped = stripPadding(plain);
    if (_kindOf(stripped) == null) throw AppFailure('封面解密失败（内容不是图片）');
    return stripped;
  }

  static Uint8List decryptCbc(Uint8List data, Uint8List key, Uint8List iv) {
    if (data.isEmpty || data.length % 16 != 0) {
      throw AppFailure('封面解密失败（密文长度不是 16 的倍数）');
    }
    final expanded = _expandKey(key);
    final out = Uint8List(data.length);
    final block = Uint8List(16);
    var previous = Uint8List.fromList(iv);
    for (var offset = 0; offset < data.length; offset += 16) {
      _decryptBlock(data, offset, block, expanded);
      for (var i = 0; i < 16; i++) {
        out[offset + i] = block[i] ^ previous[i];
      }
      previous = Uint8List.fromList(data.sublist(offset, offset + 16));
    }
    return out;
  }

  static Uint8List stripPadding(Uint8List data) {
    if (data.isEmpty) return data;
    final pad = data[data.length - 1];
    if (pad == 0 || pad > 16 || pad > data.length) return data;
    for (var i = data.length - pad; i < data.length; i++) {
      if (data[i] != pad) return data;
    }
    return Uint8List.sublistView(data, 0, data.length - pad);
  }

  static String? _kindOf(Uint8List bytes) {
    if (bytes.length < 12) return null;
    if (bytes[0] == 0xFF && bytes[1] == 0xD8) return 'jpg';
    if (bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return 'png';
    }
    if (bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46) return 'gif';
    if (bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return 'webp';
    }
    if (bytes[4] == 0x66 &&
        bytes[5] == 0x74 &&
        bytes[6] == 0x79 &&
        bytes[7] == 0x70) {
      final brand = String.fromCharCodes(bytes.sublist(8, 12));
      if (brand == 'heic' || brand == 'heix' || brand == 'mif1') return 'heic';
    }
    return null;
  }

  // ---- AES-128 基本件（S 盒按 GF(2^8) 生成，避免手抄 256 个常量出错）----

  static final Uint8List _sbox = _buildSbox();
  static final Uint8List _invSbox = () {
    final inverse = Uint8List(256);
    for (var i = 0; i < 256; i++) {
      inverse[_sbox[i]] = i;
    }
    return inverse;
  }();
  static const _rcon = <int>[
    0x01,
    0x02,
    0x04,
    0x08,
    0x10,
    0x20,
    0x40,
    0x80,
    0x1B,
    0x36,
  ];

  static int _rotl8(int value, int shift) =>
      ((value << shift) | (value >> (8 - shift))) & 0xFF;

  static Uint8List _buildSbox() {
    final box = Uint8List(256);
    var p = 1;
    var q = 1;
    do {
      p = (p ^ (p << 1) ^ ((p & 0x80) != 0 ? 0x1B : 0)) & 0xFF;
      q = (q ^ (q << 1)) & 0xFF;
      q = (q ^ (q << 2)) & 0xFF;
      q = (q ^ (q << 4)) & 0xFF;
      if ((q & 0x80) != 0) q ^= 0x09;
      box[p] =
          (q ^
              _rotl8(q, 1) ^
              _rotl8(q, 2) ^
              _rotl8(q, 3) ^
              _rotl8(q, 4) ^
              0x63) &
          0xFF;
    } while (p != 1);
    box[0] = 0x63;
    return box;
  }

  static Uint8List _expandKey(Uint8List key) {
    if (key.length != 16) throw AppFailure('封面解密参数无效');
    final words = Uint8List(176);
    words.setRange(0, 16, key);
    final temp = Uint8List(4);
    var at = 16;
    var rcon = 0;
    while (at < 176) {
      temp.setRange(0, 4, words, at - 4);
      if (at % 16 == 0) {
        final first = temp[0];
        temp[0] = _sbox[temp[1]] ^ _rcon[rcon++];
        temp[1] = _sbox[temp[2]];
        temp[2] = _sbox[temp[3]];
        temp[3] = _sbox[first];
      }
      for (var i = 0; i < 4; i++) {
        words[at] = words[at - 16] ^ temp[i];
        at++;
      }
    }
    return words;
  }

  static void _decryptBlock(
    Uint8List input,
    int offset,
    Uint8List out,
    Uint8List roundKeys,
  ) {
    final s = Uint8List(16);
    s.setRange(0, 16, input, offset);
    _addRoundKey(s, roundKeys, 10);
    for (var round = 9; round >= 1; round--) {
      _invShiftRows(s);
      _invSubBytes(s);
      _addRoundKey(s, roundKeys, round);
      _invMixColumns(s);
    }
    _invShiftRows(s);
    _invSubBytes(s);
    _addRoundKey(s, roundKeys, 0);
    out.setRange(0, 16, s);
  }

  static void _addRoundKey(Uint8List state, Uint8List roundKeys, int round) {
    final base = round * 16;
    for (var i = 0; i < 16; i++) {
      state[i] ^= roundKeys[base + i];
    }
  }

  static void _invShiftRows(Uint8List s) {
    for (var row = 1; row < 4; row++) {
      final a = [s[row], s[4 + row], s[8 + row], s[12 + row]];
      for (var col = 0; col < 4; col++) {
        s[4 * ((col + row) & 3) + row] = a[col];
      }
    }
  }

  static void _invSubBytes(Uint8List s) {
    for (var i = 0; i < 16; i++) {
      s[i] = _invSbox[s[i]];
    }
  }

  static void _invMixColumns(Uint8List s) {
    for (var col = 0; col < 4; col++) {
      final i = col * 4;
      final a0 = s[i], a1 = s[i + 1], a2 = s[i + 2], a3 = s[i + 3];
      s[i] = _mul(a0, 14) ^ _mul(a1, 11) ^ _mul(a2, 13) ^ _mul(a3, 9);
      s[i + 1] = _mul(a0, 9) ^ _mul(a1, 14) ^ _mul(a2, 11) ^ _mul(a3, 13);
      s[i + 2] = _mul(a0, 13) ^ _mul(a1, 9) ^ _mul(a2, 14) ^ _mul(a3, 11);
      s[i + 3] = _mul(a0, 11) ^ _mul(a1, 13) ^ _mul(a2, 9) ^ _mul(a3, 14);
    }
  }

  static int _mul(int a, int b) {
    var value = 0;
    var left = a & 0xFF;
    var right = b;
    while (right != 0) {
      if ((right & 1) != 0) value ^= left;
      left = (left << 1) ^ ((left & 0x80) != 0 ? 0x1B : 0);
      left &= 0xFF;
      right >>= 1;
    }
    return value & 0xFF;
  }
}
