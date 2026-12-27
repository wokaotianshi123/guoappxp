import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../diary_service.dart';
import '../github_accel.dart';
import '../subscription_models.dart'
    show
        SubscriptionCandidate,
        SubscriptionFetch,
        SubscriptionImportReport,
        SubscriptionProgress,
        SourceSubscriptionUpdate,
        SourceUpdateResult,
        isNewerVersion;
import 'py_source_models.dart';
import 'py_source_presets.dart';

/// Python 数据源（TVBox `class Spider`）的安装、扫描与启用状态。
///
/// 与 `JsSourceService` 同构：一个源一个 `.py` 文件，落在应用支持目录的
/// `py_sources/` 下，启用项记在 SharedPreferences。区别只在元信息来自
/// 文件名而不是脚本里的 `meta` 字面量。
class PySourceService extends ChangeNotifier {
  PySourceService({this.onChanged});

  final VoidCallback? onChanged;

  static PySourceService? current;
  static const _activeSourceKey = 'py_source_active_id';
  static const _subscriptionsKey = 'py_source_subscriptions';
  static const _dirName = 'py_sources';

  /// 随包内置的 py 源：`assets/py/<文件名>` → 首次启动时播种到 `py_sources/`。
  ///
  /// 播种一次就记在 SharedPreferences 里，之后用户删掉不会再自己长回来；
  /// 内置脚本内容升级时版本号跟着变，会重新播种并覆盖旧文件。
  static const _bundledSources = [
    (
      asset: 'assets/py/wangpan.py',
      fileName: 'wangpan.py',
      versionKey: 'py_bundled_wangpan_version',
      version: 1,
    ),
    (
      asset: 'assets/py/cctv.py',
      fileName: 'cctv.py',
      versionKey: 'py_bundled_cctv_version',
      version: 1,
    ),
  ];

  SharedPreferences? _preferences;
  Directory? _directory;
  List<PySourceMeta> _sources = const [];
  final Map<String, String> _scripts = {};
  final Map<String, String> _paths = {};
  final Map<String, ({Uint8List bytes, String fileName})> _probeCache = {};
  final Map<String, SourceSubscriptionUpdate> _updates = {};
  String _activeSourceId = '';
  bool _initialized = false;
  bool _disposed = false;
  bool _busy = false;
  Future<void>? _initializing;
  bool _checkingUpdates = false;
  String _updateError = '';
  DateTime? _updatesCheckedAt;
  Future<int>? _pendingUpdateCheck;

  List<PySourceMeta> get sources => List.unmodifiable(_sources);
  String get activeSourceId => _activeSourceId;
  bool get initialized => _initialized;
  bool get loading => _busy;
  PySourceMeta? get activeSource => sourceById(_activeSourceId);
  String? get activeScript => _scripts[_activeSourceId];

  PySourceMeta? sourceById(String id) {
    for (final source in _sources) {
      if (source.id == id) return source;
    }
    return null;
  }

  String? scriptOf(String id) => _scripts[id];

  /// 脚本在磁盘上的绝对路径。py 宿主按路径加载蜘蛛，必须传这个而不是文件名。
  String? pathOf(String id) => _paths[id];

  /// 最近一次检查到的源更新，key 是已安装源的本地标识。
  Map<String, SourceSubscriptionUpdate> get updates =>
      Map.unmodifiable(_updates);

  SourceSubscriptionUpdate? updateOf(String sourceId) => _updates[sourceId];

  bool get checkingUpdates => _checkingUpdates;

  String get updateError => _updateError;

  Future<Directory> _root() async {
    final cached = _directory;
    if (cached != null) return cached;
    final support = await getApplicationSupportDirectory();
    final directory = Directory(p.join(support.path, _dirName));
    if (!await directory.exists()) await directory.create(recursive: true);
    return _directory = directory;
  }

  Future<T> _withLoading<T>(Future<T> Function() operation) async {
    if (_disposed) throw StateError('PY 沙箱已关闭');
    _busy = true;
    notifyListeners();
    try {
      return await operation();
    } finally {
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  void _changed() {
    onChanged?.call();
    if (!_disposed) notifyListeners();
  }

  Future<void> initialize() {
    if (_initialized) return Future.value();
    return _initializing ??= _withLoading(() async {
      _preferences ??= await SharedPreferences.getInstance();
      await _seedBundled();
      await _scan();
      final saved = _preferences?.getString(_activeSourceKey) ?? '';
      _activeSourceId = _sources.any((source) => source.id == saved)
          ? saved
          : (_sources.isEmpty ? '' : _sources.first.id);
      _initialized = true;
      _changed();
    }).whenComplete(() => _initializing = null);
  }

  /// 把随包内置的 py 源播种到脚本目录。
  ///
  /// 只播种一次：记版本号，播种过就不再动——用户删掉内置源是明确意图，
  /// 不能每次启动又给装回来。内置脚本内容有更新时把对应版本号加一，
  /// 老版本号对不上就会覆盖重播一次。
  Future<void> _seedBundled() async {
    final preferences = _preferences;
    if (preferences == null) return;
    for (final bundled in _bundledSources) {
      if (preferences.getInt(bundled.versionKey) == bundled.version) continue;
      try {
        final script = normalizePyScript(
          await rootBundle.loadString(bundled.asset),
        );
        if (!script.contains('class Spider')) {
          // 内置资源损坏时不写盘，否则沙箱会收进一个加载不起来的源。
          DiaryService.add('[PY] 内置源 ${bundled.fileName} 缺少 class Spider，跳过播种');
          continue;
        }
        final directory = await _root();
        await File(
          p.join(directory.path, bundled.fileName),
        ).writeAsString(script, flush: true);
        await preferences.setInt(bundled.versionKey, bundled.version);
        DiaryService.add('[PY] 已内置 ${bundled.fileName}');
      } catch (error) {
        // 播种失败不该挡住沙箱启动：用户仍可手动导入。
        DiaryService.add('[PY] 内置源 ${bundled.fileName} 播种失败：$error');
      }
    }
  }

  Future<void> _scan() async {
    final directory = await _root();
    final metas = <String, PySourceMeta>{};
    final scripts = <String, String>{};
    final paths = <String, String>{};
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is! File || !entity.path.toLowerCase().endsWith('.py')) {
        continue;
      }
      try {
        final fileName = p.basename(entity.path);
        final content = normalizePyScript(await entity.readAsString());
        // 显示名优先取脚本里的 getName()，读不到才用文件名。
        final result = pyMetaFromFileName(fileName, script: content);
        final meta = result.meta;
        if (meta == null) continue;
        metas[meta.id] = meta;
        scripts[meta.id] = content;
        paths[meta.id] = entity.path;
      } catch (_) {
        // 单个文件损坏不该拖垮整张列表。
      }
    }
    _sources = metas.values.toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    _scripts
      ..clear()
      ..addAll(scripts);
    _paths
      ..clear()
      ..addAll(paths);
  }

  Future<bool> _writeScript(
    String fileName,
    String script,
    PySourceMeta meta,
  ) async {
    final directory = await _root();
    final target = File(p.join(directory.path, fileName));
    if (!await target.exists() || await target.readAsString() != script) {
      await target.writeAsString(script, flush: true);
    }
    _scripts[meta.id] = script;
    _paths[meta.id] = target.path;
    _sources = [
      for (final source in _sources)
        if (source.id != meta.id) source,
      meta,
    ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    _updates.remove(meta.id);
    return true;
  }

  Future<bool> switchSource(String sourceId) async {
    if (_activeSourceId == sourceId) return true;
    if (!_sources.any((source) => source.id == sourceId)) return false;
    return _withLoading(() async {
      _activeSourceId = sourceId;
      _preferences ??= await SharedPreferences.getInstance();
      await _preferences?.setString(_activeSourceKey, sourceId);
      _changed();
      return true;
    });
  }

  Future<PyImportResult> import(String script, String fileName) =>
      _withLoading(() async {
        var name = fileName.trim();
        if (name.isEmpty) name = 'custom_source.py';
        if (!name.toLowerCase().endsWith('.py')) name = '$name.py';
        final content = normalizePyScript(script);
        // 显示名优先取脚本里的 getName()，读不到才用文件名。
        final result = pyMetaFromFileName(name, script: content);
        final meta = result.meta;
        if (meta == null) return PyImportResult.failed(result.error);
        if (content.trim().isEmpty) {
          return const PyImportResult.failed('脚本内容为空');
        }
        if (utf8.encode(content).length > 4 * 1024 * 1024) {
          return const PyImportResult.failed('脚本超过 4MB，无法导入');
        }
        if (!RegExp(r'class\s+Spider\b').hasMatch(content)) {
          return const PyImportResult.failed('未找到 class Spider，不是 TVBox py 蜘蛛');
        }
        // 同一个标识换了文件名：删掉旧文件，避免扫描出两个同标识的源。
        await _removeFileOf(meta.id, keep: name);
        await _writeScript(name, content, meta);
        if (_activeSourceId.isEmpty) {
          _activeSourceId = meta.id;
          _preferences ??= await SharedPreferences.getInstance();
          await _preferences?.setString(_activeSourceKey, meta.id);
        }
        _changed();
        return PyImportResult.ok(meta);
      });

  Future<PyImportResult> importFromUrl(String url) async {
    try {
      final downloaded = await _download(url.trim(), 4 * 1024 * 1024);
      var fileName = downloaded.uri.pathSegments.isEmpty
          ? 'remote_source.py'
          : downloaded.uri.pathSegments.last;
      if (!fileName.toLowerCase().endsWith('.py')) fileName = '$fileName.py';
      final script = utf8.decode(downloaded.bytes, allowMalformed: true);
      return await import(script, fileName);
    } on Exception catch (error) {
      return PyImportResult.failed('网络拉取失败：$error');
    }
  }

  Future<void> _removeFileOf(String id, {String keep = ''}) async {
    final directory = await _root();
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is! File || !entity.path.toLowerCase().endsWith('.py')) {
        continue;
      }
      final name = p.basename(entity.path);
      if (name == keep) continue;
      final meta = pyMetaFromFileName(name).meta;
      if (meta?.id == id) {
        try {
          await entity.delete();
        } catch (_) {}
      }
    }
  }

  Future<bool> removeSource(String sourceId) => _withLoading(() async {
    await _removeFileOf(sourceId);
    _scripts.remove(sourceId);
    _paths.remove(sourceId);
    _updates.remove(sourceId);
    _sources = [
      for (final source in _sources)
        if (source.id != sourceId) source,
    ];
    if (_activeSourceId == sourceId) {
      _activeSourceId = _sources.isEmpty ? '' : _sources.first.id;
      _preferences ??= await SharedPreferences.getInstance();
      if (_activeSourceId.isEmpty) {
        await _preferences?.remove(_activeSourceKey);
      } else {
        await _preferences?.setString(_activeSourceKey, _activeSourceId);
      }
    }
    _changed();
    return true;
  });

  Future<void> reload() => _withLoading(() async {
    _updates.clear();
    await _scan();
    if (!_sources.any((source) => source.id == _activeSourceId)) {
      _activeSourceId = _sources.isEmpty ? '' : _sources.first.id;
      _preferences ??= await SharedPreferences.getInstance();
      await _preferences?.setString(_activeSourceKey, _activeSourceId);
    }
    _changed();
  });

  Future<void> clearAll() => _withLoading(() async {
    final directory = await _root();
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is File && entity.path.toLowerCase().endsWith('.py')) {
        await entity.delete();
      }
    }
    _sources = const [];
    _scripts.clear();
    _paths.clear();
    _updates.clear();
    _activeSourceId = '';
    _preferences ??= await SharedPreferences.getInstance();
    await _preferences?.remove(_activeSourceKey);
    _changed();
  });

  /// 恢复随包内置的 py 源（「一键恢复默认」调用）。
  Future<void> restoreBundled() => _withLoading(() async {
    final preferences = _preferences ??= await SharedPreferences.getInstance();
    for (final bundled in _bundledSources) {
      await preferences.remove(bundled.versionKey);
    }
    await _seedBundled();
    await _scan();
    _activeSourceId = _sources.isEmpty ? '' : _sources.first.id;
    await preferences.setString(_activeSourceKey, _activeSourceId);
    _changed();
  });

  /// 导出选中的 py 源为 zip；[ids] 为空表示全部。
  ///
  /// 包内布局与 JS 沙箱一致：一份订阅配置 + 每个脚本本体。
  /// ```
  /// xiaoguo.json
  /// demo.py
  /// myspider.py
  /// ```
  /// 配置里的 url 写成 `.\demo.py`，按 JSON 自身所在目录解析，
  /// 解压后整个目录可以直接给 App 或其他客户端读取。
  Uint8List exportZip({List<String> ids = const []}) {
    final wanted = ids.isEmpty ? null : ids.toSet();
    final entries = <({String name, String fileName, String script})>[];
    for (final source in _sources) {
      if (wanted != null && !wanted.contains(source.id)) continue;
      final script = _scripts[source.id];
      if (script == null) continue;
      var fileName = source.fileName.isNotEmpty
          ? p.basename(source.fileName)
          : '${source.id}.py';
      if (!fileName.toLowerCase().endsWith('.py')) fileName = '$fileName.py';
      entries.add((name: source.name, fileName: fileName, script: script));
    }
    if (entries.isEmpty) throw StateError('没有可导出的 py 源');
    return buildSubscriptionArchive(entries);
  }

  /// 订阅包里的配置文件名；导入时优先识别它。
  static const subscriptionFileName = 'xiaoguo.json';

  /// 把「显示名 + 文件名 + 脚本正文」打成订阅包。
  @visibleForTesting
  static Uint8List buildSubscriptionArchive(
    List<({String name, String fileName, String script})> entries,
  ) {
    final archive = Archive();
    final rows = <Map<String, String>>[];
    final used = <String>{};
    for (final entry in entries) {
      var name = entry.fileName;
      if (!name.toLowerCase().endsWith('.py')) name = '${entry.name}.py';
      var unique = name;
      for (var index = 2; !used.add(unique.toLowerCase()); index++) {
        unique = '${p.basenameWithoutExtension(name)}-$index.py';
      }
      archive.add(ArchiveFile.string(unique, entry.script));
      rows.add({'name': entry.name, 'url': '.\\$unique'});
    }
    final config = const JsonEncoder.withIndent(
      '  ',
    ).convert({'sources': rows});
    archive.add(ArchiveFile.string(subscriptionFileName, config));
    return ZipEncoder().encodeBytes(archive);
  }

  Future<List<SubscriptionCandidate>> _probeCandidates(
    List<SubscriptionCandidate> candidates, {
    bool refresh = false,
    bool matchByName = false,
  }) async {
    if (candidates.isEmpty) return candidates;
    const concurrency = 5;
    final result = List<SubscriptionCandidate>.of(candidates);
    for (var start = 0; start < result.length; start += concurrency) {
      final end = (start + concurrency).clamp(0, result.length);
      final probed = await Future.wait([
        for (var index = start; index < end; index++)
          _probeCandidate(
            result[index],
            refresh: refresh,
            matchByName: matchByName,
          ),
      ]);
      for (var index = start; index < end; index++) {
        result[index] = probed[index - start];
      }
    }
    return result;
  }

  Future<SubscriptionCandidate> _probeCandidate(
    SubscriptionCandidate candidate, {
    bool refresh = false,
    bool matchByName = false,
  }) async {
    final key = candidate.localPath.isNotEmpty
        ? candidate.localPath
        : candidate.url;
    var loaded = refresh ? null : _probeCache[key];
    try {
      if (loaded == null) {
        if (candidate.localPath.isNotEmpty) {
          final file = File(candidate.localPath);
          if (await file.exists()) {
            final bytes = await file.readAsBytes();
            if (bytes.length <= 4 * 1024 * 1024) {
              loaded = (
                bytes: bytes,
                fileName: p.basename(candidate.localPath),
              );
            }
          }
        } else {
          final downloaded = await _download(
            candidate.url,
            4 * 1024 * 1024,
            timeout: const Duration(seconds: 8),
            maxAttempts: 2,
          );
          var name = downloaded.uri.pathSegments.isEmpty
              ? 'remote_source.py'
              : downloaded.uri.pathSegments.last;
          if (!name.toLowerCase().endsWith('.py')) name = '$name.py';
          loaded = (bytes: downloaded.bytes, fileName: name);
        }
      }
      if (loaded == null) return candidate;
      _probeCache[key] = loaded;
      final script = normalizePyScript(
        utf8.decode(loaded.bytes, allowMalformed: true),
      );
      final id = pyIdFromFileName(loaded.fileName);
      PySourceMeta? installed;
      for (final source in _sources) {
        if (source.id == id) {
          installed = source;
          break;
        }
      }
      if (installed == null && matchByName) {
        final wanted = candidate.name.trim();
        if (wanted.isNotEmpty) {
          for (final source in _sources) {
            if (source.name.trim() == wanted) {
              installed = source;
              break;
            }
          }
        }
      }
      final version = pyVersionFromScript(script);
      final installedVersion = installed?.version.trim() ?? '';
      var hasUpdate = false;
      if (installed != null) {
        if (version.isNotEmpty &&
            installedVersion.isNotEmpty &&
            isNewerVersion(installedVersion, version)) {
          hasUpdate = false;
        } else {
          hasUpdate = script.trim() != (_scripts[installed.id]?.trim() ?? '');
        }
      }
      return candidate.copyWith(
        version: version,
        installedVersion: installedVersion,
        installed: installed != null,
        hasUpdate: hasUpdate,
        installedId: installed?.id ?? '',
      );
    } catch (_) {
      return candidate;
    }
  }

  /// 只解析订阅，不导入：给「选择要装哪些」的弹层用。
  Future<SubscriptionFetch> fetchSubscription(String url) async {
    final ({Uint8List bytes, Uri uri}) downloaded;
    try {
      downloaded = await _download(url.trim(), 4 * 1024 * 1024);
    } on Exception catch (error) {
      return SubscriptionFetch.failed('订阅拉取失败：$error');
    }
    final text = utf8.decode(downloaded.bytes, allowMalformed: true);
    final entries = parseSubscription(text, base: downloaded.uri);
    if (entries.isEmpty) {
      return SubscriptionFetch(
        candidates: [
          SubscriptionCandidate(
            name: '',
            url: url.trim(),
            detail: downloaded.uri.pathSegments.isEmpty
                ? url
                : downloaded.uri.pathSegments.last,
          ),
        ],
        fromSubscription: false,
      );
    }
    return SubscriptionFetch(
      candidates: await _probeCandidates([
        for (final entry in entries)
          SubscriptionCandidate(
            name: entry.name,
            url: entry.url,
            detail: _candidateDetail(entry.url),
          ),
      ]),
      fromSubscription: true,
    );
  }

  Future<List<String>> _storedSubscriptions() async {
    _preferences ??= await SharedPreferences.getInstance();
    final raw = _preferences?.getString(_subscriptionsKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return [
        for (final item in decoded)
          if (item is String && item.trim().isNotEmpty) item.trim(),
      ];
    } catch (_) {
      return const [];
    }
  }

  /// 记住用户填入的订阅地址，供以后检查源更新时使用。
  ///
  /// 内置订阅地址由 [kPresetPySubscriptions] 固定提供，不重复写入偏好。
  Future<void> rememberSubscription(String url) async {
    final trimmed = url.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        !{'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      return;
    }
    if (kPresetPySubscriptions.any(
      (preset) => preset.url.trim() == trimmed,
    )) {
      return;
    }
    final current = await _storedSubscriptions();
    if (current.contains(trimmed)) return;
    _preferences ??= await SharedPreferences.getInstance();
    await _preferences?.setString(
      _subscriptionsKey,
      jsonEncode([...current, trimmed]),
    );
  }

  /// 检查内置订阅和用户订阅里是否有已安装源的更新。
  ///
  /// [force] 为 false 时，5 分钟内重复打开页面不会再次访问网络。返回本次
  /// 检查后仍可更新的源数量；网络失败记录在 [updateError] 中。
  Future<int> checkUpdates({bool force = false}) {
    final pending = _pendingUpdateCheck;
    if (pending != null) return pending;
    final checked = _updatesCheckedAt;
    if (!force &&
        checked != null &&
        DateTime.now().difference(checked) < const Duration(minutes: 5)) {
      return Future.value(_updates.length);
    }
    final future = _runUpdateCheck();
    _pendingUpdateCheck = future;
    return future.whenComplete(() {
      if (identical(_pendingUpdateCheck, future)) {
        _pendingUpdateCheck = null;
      }
    });
  }

  Future<int> _runUpdateCheck() async {
    if (_disposed) return 0;
    if (!_initialized) {
      try {
        await initialize();
      } catch (error) {
        _updateError = '$error';
        if (!_disposed) notifyListeners();
        return _updates.length;
      }
    }
    _checkingUpdates = true;
    _updateError = '';
    if (!_disposed) notifyListeners();
    try {
      final next = <String, SourceSubscriptionUpdate>{};
      var succeeded = 0;
      var firstError = '';
      if (_sources.isNotEmpty) {
        final urls = <String>[];
        for (final preset in kPresetPySubscriptions) {
          final url = preset.url.trim();
          if (url.isNotEmpty && !urls.contains(url)) urls.add(url);
        }
        for (final url in await _storedSubscriptions()) {
          if (!urls.contains(url)) urls.add(url);
        }
        for (final subscription in urls) {
          try {
            final downloaded = await _download(
              subscription,
              2 * 1024 * 1024,
            );
            final text = utf8.decode(
              downloaded.bytes,
              allowMalformed: true,
            );
            final entries = parseSubscription(
              text,
              base: downloaded.uri,
            );
            if (entries.isEmpty) continue;
            succeeded++;
            final matches = <SubscriptionCandidate>[];
            final seen = <String>{};
            for (final entry in entries) {
              final fileName = _subscriptionEntryFileName(entry.url);
              final candidateName = _subscriptionCandidateName(
                entry.name,
                fileName,
              );
              if (candidateName == null) continue;
              if (!seen.add('${entry.url}\u0000$candidateName')) continue;
              matches.add(
                SubscriptionCandidate(
                  name: candidateName,
                  url: entry.url,
                  detail: _candidateDetail(entry.url),
                ),
              );
            }
            if (matches.isEmpty) continue;
            final probed = await _probeCandidates(
              matches,
              refresh: true,
              matchByName: true,
            );
            for (final candidate in probed) {
              final id = candidate.installedId;
              if (id.isEmpty) continue;
              final installed = sourceById(id);
              if (installed == null) continue;
              final version = candidate.version.trim();
              final installedVersion = installed.version.trim();
              final bool offer;
              if (version.isNotEmpty && installedVersion.isNotEmpty) {
                offer = isNewerVersion(version, installedVersion);
              } else if (version.isNotEmpty) {
                offer = candidate.hasUpdate;
              } else if (installedVersion.isEmpty) {
                offer = candidate.hasUpdate;
              } else {
                offer = false;
              }
              if (!offer) continue;
              final previous = next[id];
              if (previous == null ||
                  (version.isNotEmpty &&
                      (previous.version.trim().isEmpty ||
                          isNewerVersion(
                            version,
                            previous.version.trim(),
                          )))) {
                next[id] = SourceSubscriptionUpdate(
                  sourceId: id,
                  name: installed.name,
                  currentVersion: installed.version,
                  version: version,
                  url: candidate.url,
                  subscriptionUrl: subscription,
                  fileName: _subscriptionEntryFileName(candidate.url),
                );
              }
            }
          } catch (error) {
            if (firstError.isEmpty) firstError = '$error';
          }
        }
      }
      _updates
        ..clear()
        ..addAll(next);
      _updatesCheckedAt = DateTime.now();
      _updateError = succeeded == 0 && firstError.isNotEmpty
          ? firstError
          : '';
      return _updates.length;
    } catch (error) {
      _updateError = '$error';
      return _updates.length;
    } finally {
      _checkingUpdates = false;
      if (!_disposed) notifyListeners();
    }
  }

  /// 判断订阅条目是否可能对应某个已安装 PY 源。
  ///
  /// 先按文件名/显示名精确筛选；内置 `cctv.py` / `wangpan.py` 在订阅里
  /// 使用了别的文件名，额外用规范化名称做一次包含匹配，并让探测按显示名
  /// 回退到内置源。
  String? _subscriptionCandidateName(String entryName, String fileName) {
    final trimmedName = entryName.trim();
    final lowerFileName = fileName.toLowerCase();
    for (final source in _sources) {
      if (lowerFileName.isNotEmpty &&
          source.fileName.toLowerCase() == lowerFileName) {
        return trimmedName;
      }
      if (trimmedName.isNotEmpty && source.name.trim() == trimmedName) {
        return trimmedName;
      }
    }
    final candidateText = _normalizeSourceName(
      '$trimmedName ${pyNameFromFileName(fileName)}',
    );
    if (candidateText.isEmpty) return null;
    for (final source in _sources) {
      if (!_isBundledSource(source)) continue;
      final wanted = _normalizeSourceName(source.name);
      if (wanted.isNotEmpty && candidateText.contains(wanted)) {
        return source.name;
      }
    }
    return null;
  }

  static bool _isBundledSource(PySourceMeta source) {
    for (final bundled in _bundledSources) {
      if (bundled.fileName == source.fileName) return true;
    }
    return false;
  }

  static String _normalizeSourceName(String value) => value
      .toLowerCase()
      .replaceAll(RegExp('[^a-z0-9\u4e00-\u9fff]+'), '');

  static String _subscriptionEntryFileName(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.pathSegments.isEmpty) return '';
    var name = uri.pathSegments.last;
    if (name.isEmpty) return '';
    if (!name.toLowerCase().endsWith('.py')) name = '$name.py';
    return name;
  }

  /// 用订阅里的最新脚本覆盖已安装 PY 源，并保留原来的文件标识和本地文件名。
  ///
  /// 更新失败不会改动本地文件；成功后会清掉该源的更新提示。
  Future<SourceUpdateResult> applyUpdate(String sourceId) =>
      _withLoading(() async {
        final update = _updates[sourceId];
        if (update == null) {
          return const SourceUpdateResult.failed('没有可用的更新信息');
        }
        final installed = sourceById(sourceId);
        if (installed == null) {
          _updates.remove(sourceId);
          _changed();
          return const SourceUpdateResult.failed('源已不存在');
        }
        if (installed.version.trim() != update.currentVersion.trim()) {
          _updates.remove(sourceId);
          _changed();
          return const SourceUpdateResult.failed('源已发生变化，请重新检查更新');
        }
        try {
          final downloaded = await _download(
            update.url,
            4 * 1024 * 1024,
            timeout: const Duration(seconds: 12),
            maxAttempts: 2,
          );
          final script = normalizePyScript(
            utf8.decode(downloaded.bytes, allowMalformed: true),
          );
          final metaResult = pyMetaFromFileName(
            installed.fileName,
            script: script,
          );
          final meta = metaResult.meta;
          if (meta == null) {
            return const SourceUpdateResult.failed('更新脚本无法识别');
          }
          if (meta.id != installed.id) {
            _updates.remove(sourceId);
            _changed();
            return const SourceUpdateResult.failed('更新脚本与当前源不匹配');
          }
          final installedVersion = installed.version.trim();
          final candidateVersion = pyVersionFromScript(script);
          if (candidateVersion.isNotEmpty &&
              installedVersion.isNotEmpty &&
              !isNewerVersion(candidateVersion, installedVersion)) {
            _updates.remove(sourceId);
            _changed();
            return const SourceUpdateResult.failed('已经是最新版本');
          }
          if (candidateVersion.isEmpty && installedVersion.isNotEmpty) {
            _updates.remove(sourceId);
            _changed();
            return const SourceUpdateResult.failed('更新脚本未标注版本，无法确认更新');
          }
          if (script.trim() == (_scripts[installed.id]?.trim() ?? '')) {
            _updates.remove(sourceId);
            _changed();
            return const SourceUpdateResult.failed('已经是最新内容');
          }
          await _writeScript(installed.fileName, script, meta);
          _updates.remove(installed.id);
          _changed();
          return SourceUpdateResult.ok(
            name: meta.name,
            version: candidateVersion,
          );
        } catch (error) {
          return SourceUpdateResult.failed('$error');
        }
      });

  static String _candidateDetail(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return url;
    if (uri.scheme == 'http' || uri.scheme == 'https') {
      final name = uri.pathSegments.isEmpty ? '' : uri.pathSegments.last;
      return name.isEmpty ? uri.host : '$name · ${uri.host}';
    }
    return uri.path;
  }

  /// 解析本机订阅配置里的候选，供选择弹层用。
  Future<SubscriptionFetch> fetchLocalSubscription(
    String text, {
    String? configPath,
  }) async {
    final entries = parseSubscription(text);
    if (entries.isEmpty) {
      return const SubscriptionFetch.failed('不是可识别的订阅配置（需要 sources 或 url）');
    }
    final directory = configPath == null || configPath.isEmpty
        ? null
        : p.dirname(configPath);
    final candidates = <SubscriptionCandidate>[];
    final skipped = <String>[];
    for (final entry in entries) {
      final uri = Uri.tryParse(entry.url);
      final label = entry.name.isEmpty ? entry.url : entry.name;
      if (uri != null &&
          (uri.scheme == 'http' || uri.scheme == 'https') &&
          uri.host.isNotEmpty) {
        candidates.add(
          SubscriptionCandidate(
            name: entry.name,
            url: entry.url,
            detail: _candidateDetail(entry.url),
          ),
        );
        continue;
      }
      if (directory == null) {
        skipped.add('$label（相对地址需要和脚本一起打包成 zip 导入）');
        continue;
      }
      var relative = entry.url;
      try {
        relative = Uri.decodeComponent(relative);
      } catch (_) {}
      final resolved = p.normalize(p.join(directory, relative));
      if (!p.isWithin(directory, resolved) && !p.equals(directory, resolved)) {
        skipped.add('$label（地址超出配置目录）');
        continue;
      }
      candidates.add(
        SubscriptionCandidate(
          name: entry.name,
          url: entry.url,
          localPath: resolved,
          detail: p.basename(resolved),
        ),
      );
    }
    return SubscriptionFetch(
      candidates: await _probeCandidates(candidates),
      fromSubscription: true,
      notice: skipped.isEmpty ? '' : skipped.join('；'),
    );
  }

  /// 按用户勾选的候选逐个导入，每条都回调进度。
  ///
  /// [isCancelled] 在每条开始前调用：返回 true 就停止后续条目，已装好的保留。
  Future<SubscriptionImportReport> importCandidates(
    List<SubscriptionCandidate> candidates, {
    void Function(SubscriptionProgress progress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final imported = <String>[];
    final failed = <String>[];
    var cancelled = false;
    for (var index = 0; index < candidates.length; index++) {
      if (isCancelled?.call() == true) {
        cancelled = true;
        break;
      }
      final candidate = candidates[index];
      onProgress?.call(
        SubscriptionProgress(
          done: index,
          total: candidates.length,
          name: candidate.label,
        ),
      );
      final label = candidate.label;
      try {
        final PyImportResult result;
        if (candidate.localPath.isNotEmpty) {
          final file = File(candidate.localPath);
          if (!await file.exists()) {
            failed.add('$label（同目录下找不到 ${candidate.url}）');
            continue;
          }
          final bytes = await file.readAsBytes();
          if (bytes.length > 4 * 1024 * 1024) {
            failed.add('$label（脚本超过 4MB）');
            continue;
          }
          result = await import(
            utf8.decode(bytes, allowMalformed: true),
            p.basename(candidate.localPath),
          );
        } else {
          final cached = _probeCache.remove(candidate.url);
          result = cached == null
              ? await importFromUrl(candidate.url)
              : await import(
                  utf8.decode(cached.bytes, allowMalformed: true),
                  cached.fileName,
                );
        }
        if (result.success) {
          imported.add(result.meta!.name);
        } else {
          failed.add('$label（${result.error}）');
        }
      } catch (error) {
        failed.add('$label（$error）');
      }
    }
    if (!cancelled) {
      onProgress?.call(
        SubscriptionProgress(
          done: candidates.length,
          total: candidates.length,
          name: '',
        ),
      );
    }
    return SubscriptionImportReport(imported: imported, failed: failed);
  }

  /// 从订阅地址导入。
  ///
  /// 订阅是一份远程 JSON：`{"sources":[{"name":"…","url":"…"}]}`，也接受
  /// 裸数组、`{"url":"…"}` 这种单脚本写法。相对地址按订阅 JSON 自身的
  /// 位置解析。地址指向单个 `.py` 直链时按普通网址导入处理。
  Future<PySubscriptionResult> importSubscription(String url) async {
    final result = await importUrl(url);
    if (result is PySubscriptionResult) return result;
    return PySubscriptionResult.failed('订阅拉取失败');
  }

  /// 一个地址可能是订阅 JSON，也可能是单个 `.py` 直链：只下载一次再判断。
  ///
  /// 返回 [PySubscriptionResult]（订阅）或 [PyImportResult]（单脚本），
  /// 调用方按类型分别处理，避免直链被下载两次。
  Future<Object> importUrl(String url) async {
    final ({Uint8List bytes, Uri uri}) downloaded;
    try {
      downloaded = await _download(url.trim(), 4 * 1024 * 1024);
    } on Exception catch (error) {
      return PySubscriptionResult.failed('拉取失败：$error');
    }
    final text = utf8.decode(downloaded.bytes, allowMalformed: true);
    final entries = parseSubscription(text, base: downloaded.uri);
    if (entries.isEmpty) {
      var fileName = downloaded.uri.pathSegments.isEmpty
          ? 'remote_source.py'
          : downloaded.uri.pathSegments.last;
      if (!fileName.toLowerCase().endsWith('.py')) fileName = '$fileName.py';
      return import(text, fileName);
    }
    final imported = <PySourceMeta>[];
    final failed = <String>[];
    for (final entry in entries) {
      final result = await importFromUrl(entry.url);
      if (result.success) {
        imported.add(result.meta!);
      } else {
        failed.add(
          '${entry.name.isEmpty ? entry.url : entry.name}（${result.error}）',
        );
      }
    }
    return PySubscriptionResult(imported: imported, failed: failed);
  }

  /// 导入本机的订阅配置（例如导出包里的 `xiaoguo.json`）。
  ///
  /// 绝对地址直接下载；相对地址若 [configPath] 给出了配置文件位置，
  /// 就从它所在目录读同名脚本（解压导出包后直接选 `xiaoguo.json` 即可）。
  Future<PySubscriptionResult> importLocalSubscription(
    String text, {
    String? configPath,
  }) async {
    final entries = parseSubscription(text);
    if (entries.isEmpty) {
      return PySubscriptionResult.failed('不是可识别的订阅配置（需要 sources 或 url）');
    }
    final directory = configPath == null || configPath.isEmpty
        ? null
        : p.dirname(configPath);
    final imported = <PySourceMeta>[];
    final failed = <String>[];
    for (final entry in entries) {
      final uri = Uri.tryParse(entry.url);
      final label = entry.name.isEmpty ? entry.url : entry.name;
      if (uri != null &&
          (uri.scheme == 'http' || uri.scheme == 'https') &&
          uri.host.isNotEmpty) {
        final result = await importFromUrl(entry.url);
        if (result.success) {
          imported.add(result.meta!);
        } else {
          failed.add('$label（${result.error}）');
        }
        continue;
      }
      if (directory == null) {
        failed.add('$label（相对地址 ${entry.url} 需要和脚本一起打包成 zip 导入）');
        continue;
      }
      var relative = entry.url;
      try {
        relative = Uri.decodeComponent(relative);
      } catch (_) {}
      final resolved = p.normalize(p.join(directory, relative));
      if (!p.isWithin(directory, resolved) && !p.equals(directory, resolved)) {
        failed.add('$label（地址 ${entry.url} 超出配置目录）');
        continue;
      }
      final file = File(resolved);
      if (!await file.exists()) {
        failed.add('$label（同目录下找不到 ${entry.url}）');
        continue;
      }
      try {
        final bytes = await file.readAsBytes();
        if (bytes.length > 4 * 1024 * 1024) {
          failed.add('$label（脚本超过 4MB）');
          continue;
        }
        final result = await import(
          utf8.decode(bytes, allowMalformed: true),
          p.basename(resolved),
        );
        if (result.success) {
          imported.add(result.meta!);
        } else {
          failed.add('$label（${result.error}）');
        }
      } catch (error) {
        failed.add('$label（无法读取：$error）');
      }
    }
    return PySubscriptionResult(imported: imported, failed: failed);
  }

  /// 解析订阅 JSON，取出「名称 + 脚本地址」列表。
  ///
  /// 兼容 `{"sources":[…]} `、裸数组、映射写法、单个对象。给了 [base]
  /// 时相对地址按订阅所在目录解析，也容忍 Windows 反斜杠写法。
  static List<({String name, String url})> parseSubscription(
    String text, {
    Uri? base,
  }) {
    final entries = <({String name, String url})>[];
    for (final row in _subscriptionRows(text)) {
      final raw = row is String
          ? row
          : row is Map
          ? _subscriptionUrlOf(row)
          : '';
      final url = resolveSubscriptionUrl(raw, base);
      if (url.isEmpty) continue;
      entries.add((name: _subscriptionNameOf(row), url: url));
    }
    return entries;
  }

  static String _subscriptionNameOf(Object? row) {
    if (row is! Map) return '';
    return (row['name'] ?? row['title'] ?? '').toString().trim();
  }

  static String _subscriptionUrlOf(Map row) =>
      (row['url'] ?? row['address'] ?? row['src'] ?? row['path'] ?? '')
          .toString()
          .trim();

  static List<Object?> _subscriptionRows(String text) {
    final body = text.startsWith('\uFEFF') ? text.substring(1) : text;
    final decoded = _decodeSubscription(body);
    if (decoded == null) return const [];
    final rows = <Object?>[];
    if (decoded is List) {
      rows.addAll(decoded);
    } else if (decoded is Map) {
      for (final key in const ['sources', 'py', 'scripts', 'list', 'data']) {
        final value = decoded[key];
        if (value is List) {
          rows.addAll(value);
          break;
        }
      }
      if (rows.isEmpty) {
        if (_subscriptionUrlOf(decoded).isNotEmpty) {
          rows.add(decoded);
        } else {
          for (final entry in decoded.entries) {
            if (entry.value is String) {
              rows.add({'name': '${entry.key}', 'url': entry.value});
            }
          }
        }
      }
    }
    return rows;
  }

  static Object? _decodeSubscription(String body) {
    try {
      return jsonDecode(body);
    } on FormatException {
      // 订阅作者常把 `.\demo.py` 直接写进 JSON，单个反斜杠是非法转义，
      // 严格解析会整份失败；把 .py 路径里的反斜杠补成 `\\` 再试一次。
      final patched = _repairScriptPaths(body);
      if (patched == body) return null;
      try {
        return jsonDecode(patched);
      } on FormatException {
        return null;
      }
    }
  }

  static final _jsonString = RegExp(r'"((?:[^"\\]|\\.)*)"');
  static final _scriptSuffix = RegExp(
    r'\.py(?:[?#].*)?$',
    caseSensitive: false,
  );

  static String _repairScriptPaths(String text) {
    return text.replaceAllMapped(_jsonString, (match) {
      final value = match.group(1)!;
      if (!value.contains(r'\') || !_scriptSuffix.hasMatch(value)) {
        return match.group(0)!;
      }
      final buffer = StringBuffer();
      for (var index = 0; index < value.length; index++) {
        final char = value[index];
        if (char != r'\') {
          buffer.write(char);
          continue;
        }
        if (index + 1 < value.length) {
          final next = value[index + 1];
          if (next == r'\') {
            buffer.write(r'\\');
            index++;
            continue;
          }
          if (next == '"' || next == '/') {
            buffer.write(r'\');
            buffer.write(next);
            index++;
            continue;
          }
        }
        buffer.write(r'\\');
      }
      return '"${buffer.toString()}"';
    });
  }

  /// 把订阅里的一条地址解析成可下载的绝对地址。
  static String resolveSubscriptionUrl(String raw, Uri? base) {
    var value = raw.trim();
    if (value.isEmpty) return '';
    value = value.replaceAll(r'\', '/');
    final absolute = Uri.tryParse(value);
    if (absolute == null) return '';
    if (absolute.hasScheme) {
      return _isDownloadable(absolute) ? absolute.toString() : '';
    }
    if (base == null) return '';
    final resolved = base.resolve(value);
    return _isDownloadable(resolved) ? resolved.toString() : '';
  }

  static bool _isDownloadable(Uri uri) =>
      (uri.scheme == 'http' || uri.scheme == 'https') && uri.host.isNotEmpty;

  /// 统一下载：限制大小，并返回重定向后的最终地址（相对地址按它解析）。
  Future<({Uint8List bytes, Uri uri})> _download(
    String url,
    int limit, {
    Duration timeout = const Duration(seconds: 15),
    int maxAttempts = 99,
  }) async {
    final candidates = githubAccelCandidateUrls(url);
    if (candidates.isEmpty) {
      throw const FormatException('只支持 http / https 地址');
    }
    Object? lastError;
    for (final candidate in candidates.take(maxAttempts)) {
      try {
        final downloaded = await _downloadOnce(
          candidate,
          limit,
          timeout: timeout,
        );
        githubAccelRememberSuccess(candidate);
        return downloaded;
      } on FormatException catch (error) {
        if (error.message == '文件过大') rethrow;
        lastError = error;
      } on Exception catch (error) {
        lastError = error;
      }
    }
    if (lastError is Exception) throw lastError;
    throw const FormatException('只支持 http / https 地址');
  }

  Future<({Uint8List bytes, Uri uri})> _downloadOnce(
    String url,
    int limit, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final uri = Uri.parse(url);
    if (!{'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      throw const FormatException('只支持 http / https 地址');
    }
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final request = await client.getUrl(uri);
      request.headers.set('User-Agent', 'Mozilla/5.0 (guoapp py sandbox)');
      final response = await request.close().timeout(timeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException('HTTP ${response.statusCode}', uri: uri);
      }
      var effective = uri;
      for (final redirect in response.redirects) {
        effective = effective.resolveUri(redirect.location);
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(timeout)) {
        if (bytes.length + chunk.length > limit) {
          throw const FormatException('文件过大');
        }
        bytes.add(chunk);
      }
      return (bytes: bytes.takeBytes(), uri: effective);
    } finally {
      client.close(force: true);
    }
  }

  /// 从 zip 导入：优先读订阅配置，配置没提到的 `.py` 仍逐个安装。
  Future<PyZipImportResult> importZip(Uint8List bytes) async {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } catch (error) {
      return PyZipImportResult(error: '不是有效的 zip：$error');
    }
    final files = <String, ArchiveFile>{};
    for (final file in archive) {
      if (!file.isFile) continue;
      files[_archiveKey(file.name)] = file;
    }
    final imported = <PySourceMeta>[];
    final failed = <String>[];
    final consumed = <String>{};

    final config = _findSubscriptionConfig(files);
    if (config != null) {
      final configDir = p.posix.dirname(config.key);
      for (final entry in parseSubscription(config.text)) {
        final label = entry.name.isEmpty ? entry.url : entry.name;
        final uri = Uri.tryParse(entry.url);
        if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
          final result = await importFromUrl(entry.url);
          if (result.success) {
            imported.add(result.meta!);
          } else {
            failed.add('$label（${result.error}）');
          }
          continue;
        }
        final target = _lookupArchiveScript(
          files,
          configDir == '.' ? entry.url : p.posix.join(configDir, entry.url),
        );
        if (target == null) {
          failed.add('$label（压缩包里缺少 ${entry.url}）');
          continue;
        }
        consumed.add(target.key);
        try {
          final result = await import(
            utf8.decode(target.file.content, allowMalformed: true),
            p.posix.basename(target.key),
          );
          if (result.success) {
            imported.add(result.meta!);
          } else {
            failed.add('$label（${result.error}）');
          }
        } catch (error) {
          failed.add('$label（无法读取：$error）');
        }
      }
    }

    for (final entry in files.entries) {
      if (consumed.contains(entry.key) || !entry.key.endsWith('.py')) continue;
      final name = p.posix.basename(entry.value.name);
      try {
        final content = utf8.decode(entry.value.content, allowMalformed: true);
        final result = await import(content, name);
        if (result.meta != null) {
          imported.add(result.meta!);
        } else {
          failed.add('$name（${result.error}）');
        }
      } catch (error) {
        failed.add('$name（$error）');
      }
    }
    return PyZipImportResult(imported: imported, failed: failed);
  }

  static String _archiveKey(String name) {
    var key = name.replaceAll(r'\', '/');
    while (key.startsWith('./')) {
      key = key.substring(2);
    }
    return key.toLowerCase();
  }

  /// 在 zip 里找订阅配置：优先 `xiaoguo.json`，其次任一能解析出条目的 JSON。
  static ({String key, String text})? _findSubscriptionConfig(
    Map<String, ArchiveFile> files,
  ) {
    final keys =
        [
          for (final key in files.keys)
            if (key.endsWith('.json')) key,
        ]..sort((a, b) {
          final aPreferred = p.posix.basename(a) == subscriptionFileName;
          final bPreferred = p.posix.basename(b) == subscriptionFileName;
          if (aPreferred != bPreferred) return aPreferred ? -1 : 1;
          return a.compareTo(b);
        });
    for (final key in keys) {
      String text;
      try {
        text = utf8.decode(files[key]!.content, allowMalformed: true);
      } catch (_) {
        continue;
      }
      if (parseSubscription(text).isEmpty) continue;
      return (key: key, text: text);
    }
    return null;
  }

  /// 按相对路径在 zip 里找脚本；找不到再退回同名文件。
  static ({String key, ArchiveFile file})? _lookupArchiveScript(
    Map<String, ArchiveFile> files,
    String target,
  ) {
    var path = target;
    final cut = path.indexOf(RegExp(r'[?#]'));
    if (cut >= 0) path = path.substring(0, cut);
    var key = _archiveKey(path);
    try {
      key = _archiveKey(Uri.decodeComponent(key));
    } catch (_) {}
    final direct = files[key];
    if (direct != null && key.endsWith('.py')) {
      return (key: key, file: direct);
    }
    final base = p.posix.basename(key);
    for (final entry in files.entries) {
      if (entry.key.endsWith('.py') && p.posix.basename(entry.key) == base) {
        return (key: entry.key, file: entry.value);
      }
    }
    return null;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
