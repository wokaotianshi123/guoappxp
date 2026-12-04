import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'js_source_models.dart';

/// HGhubX v1 源包（`hg.json` 这类文件）的解析与转换。
///
/// 包结构：
/// ```json
/// { "schemaVersion": 1,
///   "manifest": { "id": "…", "name": "…", "version": "…", "apiVersion": "1",
///                 "runtime": {"kind": "quickjs", "entry": "inline"},
///                 "network": {"origins": [...], "mediaOrigins": [...],
///                             "publishOrigins": [...]},
///                 "capabilities": {...}, "catalog": {...}, "links": {...} },
///   "code": "module.exports = { … }",
///   "updateUrls": ["https://…/hg.json"] }
/// ```
///
/// 沙箱的存储层只认「一个脚本一个 .js」，所以导入时把包转成一份等价脚本：
/// 顶部一行 `__hgxMeta` 让 `parseJsSourceMeta` 拿到 id/name（其余部分不参与
/// 正则），下面用一个 JSON 字面量保存原始包。真正的执行脚本由
/// `HgxSandboxAdapter` 在装载时拼出来，这样适配层升级不需要重装已导入的源。
class HgxSourcePackage {
  HgxSourcePackage({
    required this.manifest,
    required this.code,
    this.updateUrls = const [],
  });

  /// 包内嵌 JSON 的定位标记。用注释包一层，读回来不依赖换行与缩进。
  static const jsonStart = '/*HGX-JSON-START*/';
  static const jsonEnd = '/*HGX-JSON-END*/';

  static const _shareScheme = 'hghubx-src://';
  static const _metaMarker = 'var __hgxMeta =';
  static const _maxCodeBytes = 256 * 1024;

  final Map<String, dynamic> manifest;
  final String code;
  final List<String> updateUrls;

  String get id => (manifest['id'] ?? '').toString();
  String get name => (manifest['name'] ?? '').toString();
  String get version => (manifest['version'] ?? '1.0.0').toString();
  String get description => (manifest['description'] ?? '').toString();
  String get author => (manifest['author'] ?? '').toString();

  /// `manifest.catalog` 声明的分类（`shortcuts` + `channels`，跳过图文频道）。
  ///
  /// 口径与 prelude 的 `__hgxClassesOf` 一致：分类条本来就该等于 manifest 里
  /// 写的那几条，JS 侧拿不到结果时（引擎差异、`home()` 抛错）用这份兜底，
  /// 免得分类条只剩一个「全部」。
  List<({String id, String name})> get catalogCategories {
    final catalog = manifest['catalog'];
    if (catalog is! Map) return const [];
    final rows = <({String id, String name})>[];
    final seen = <String>{};
    void push(Object? row, String? kind) {
      if (row is! Map) return;
      final rawId = row['id'];
      if (rawId == null) return;
      final id = rawId.toString();
      if (id.isEmpty || seen.contains(id)) return;
      final effective = kind ?? row['kind']?.toString() ?? '';
      if (effective == 'post') return;
      final label = (row['label'] ?? row['name'] ?? id).toString().trim();
      if (label.isEmpty) return;
      seen.add(id);
      rows.add((id: id, name: label));
    }

    for (final row in catalog['shortcuts'] as List? ?? const []) {
      push(row, 'video');
    }
    for (final row in catalog['channels'] as List? ?? const []) {
      push(row, row is Map ? row['kind']?.toString() : null);
    }
    return rows;
  }

  /// 解析用户给的文本：裸 JSON、`hghubx-src://` 分享口令、或裸 Base64。
  ///
  /// 每次导入（包括普通 4MB 脚本）都会先走这里，所以按「首字符」快速排除：
  /// 包一定是 JSON 对象，分享口令一定有协议前缀，两样都不是就直接返回。
  static HgxSourcePackage? tryParse(String text) {
    final body = text.startsWith('\uFEFF') ? text.substring(1) : text;
    final trimmed = body.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.startsWith('{')) return _fromJson(trimmed);
    if (trimmed.startsWith(_shareScheme)) {
      return _decodeShare(trimmed.substring(_shareScheme.length));
    }
    // 也接受直接贴出来的 Base64 / Base64URL（口令正文单独复制的情况）
    if (trimmed.length <= 4 * 1024 * 1024 &&
        RegExp(r'^[A-Za-z0-9+/\-_=\s]{80,}$').hasMatch(trimmed)) {
      return _decodeShare(trimmed);
    }
    return null;
  }

  /// 从已转换过的脚本里读回包（适配层装载时用）。
  static HgxSourcePackage? fromScript(String script) {
    final start = script.indexOf(jsonStart);
    final end = script.indexOf(jsonEnd);
    if (start < 0 || end <= start) return null;
    final json = script.substring(start + jsonStart.length, end);
    return _fromJson(json);
  }

  /// 读回「落盘的脚本」里的包：正常是导入时转换出来的带标记脚本；
  /// 旧版本 / 手工拷进来的裸 `hg.json` 也认，免得已导入的源永远只剩「全部」。
  static HgxSourcePackage? fromStoredScript(String script) =>
      fromScript(script) ?? tryParse(script);

  static HgxSourcePackage? _decodeShare(String payload) {
    try {
      final compact = payload.replaceAll(RegExp(r'\s'), '');
      var bytes = base64Url.decode(base64Url.normalize(compact));
      if (bytes.length > 8 * 1024 * 1024) return null;
      if (bytes.length > 2 && bytes[0] == 0x1f && bytes[1] == 0x8b) {
        bytes = Uint8List.fromList(gzip.decode(bytes));
      }
      return _fromJson(utf8.decode(bytes));
    } catch (_) {
      return null;
    }
  }

  static HgxSourcePackage? _fromJson(String text) {
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      return null;
    }
    if (decoded is! Map) return null;
    final map = Map<String, dynamic>.from(decoded);
    final rawManifest = map['manifest'];
    final rawCode = map['code'];
    if (rawManifest is! Map || rawCode is! String) return null;
    final manifest = Map<String, dynamic>.from(rawManifest);
    final id = (manifest['id'] ?? '').toString().trim();
    final name = (manifest['name'] ?? '').toString().trim();
    if (id.isEmpty || name.isEmpty) return null;
    if (!RegExp(r'^[a-z0-9][a-z0-9._-]{1,95}$').hasMatch(id)) return null;
    if (utf8.encode(rawCode).length > _maxCodeBytes) return null;
    if (rawCode.trim().isEmpty) return null;
    final urls = <String>[];
    void collect(Object? value) {
      if (value is! List) return;
      for (final row in value) {
        final url = row.toString().trim();
        if (url.startsWith('https://') && urls.length < 8 && !urls.contains(url)) {
          urls.add(url);
        }
      }
    }

    collect(map['updateUrls']);
    collect(manifest['updateUrls']);
    return HgxSourcePackage(
      manifest: manifest,
      code: rawCode,
      updateUrls: urls,
    );
  }

  /// 站源 meta：features 决定界面上出现搜索框等能力。
  JsSourceMeta toMeta(String fileName) => JsSourceMeta(
    id: id,
    name: name,
    version: version,
    description: description,
    author: author,
    type: 'video',
    features: const ['search', 'categories'],
    fileName: fileName,
  );

  /// 转成落盘的 `.js` 源脚本：`__hgxMeta` 供扫描取 id/name，包本体内嵌在
  /// 两个标记之间，装载时由适配层取出来拼执行脚本。
  String toScript() {
    final payload = jsonEncode({
      'manifest': manifest,
      'code': code,
      if (updateUrls.isNotEmpty) 'updateUrls': updateUrls,
    });
    final meta =
        '{ id: ${jsonEncode(id)}, name: ${jsonEncode(name)}, '
        'version: ${jsonEncode(version)}, '
        'description: ${jsonEncode(description)}, '
        'author: ${jsonEncode(author)}, '
        'features: ["search", "categories"] }';
    return [
      '// HGhubX v1 源包（$id）· 由 App 转换成沙箱脚本，请勿手工编辑。',
      '// 重新导入同 ID 的新版本会覆盖本文件。',
      '$_metaMarker $meta;',
      'var __hgxPackage = $jsonStart$payload$jsonEnd;',
      '',
    ].join('\n');
  }
}
