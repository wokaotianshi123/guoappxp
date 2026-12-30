import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_device.dart';
import 'core_bridge.dart';
import 'js_source/js_source_gateway.dart';
import 'js_source/js_source_models.dart';
import 'js_source/js_source_presets.dart';
import 'js_source/js_source_service.dart';
import 'local_store.dart';
import 'models.dart';
import 'py_source/py_bridge.dart';
import 'py_source/py_source_gateway.dart';
import 'py_source/py_source_models.dart';
import 'py_source/py_source_presets.dart';
import 'py_source/py_source_service.dart';
import 'source_modules.dart';
import 'ui/modules/module_install.dart';

/// 源管理里统一处理的四种源（外加订阅导入产生的源）。
enum SourceHubKind {
  xbpq('XBPQ', Icons.dns_outlined),
  module('小果模块', Icons.extension_outlined),
  js('JS 沙箱', Icons.javascript_rounded),
  py('PY 沙箱', Icons.terminal_rounded),
  subscription('订阅源', Icons.rss_feed_rounded);

  const SourceHubKind(this.label, this.icon);
  final String label;
  final IconData icon;

  static SourceHubKind of(String id) {
    if (SourceSite.isCustomId(id)) return SourceHubKind.xbpq;
    if (SourceSite.isJsId(id)) return SourceHubKind.js;
    if (SourceSite.isPyId(id)) return SourceHubKind.py;
    if (isSubscriptionId(id)) return SourceHubKind.subscription;
    return SourceHubKind.module;
  }
}

/// 源管理卡片上的一条已安装源。
class HubSourceItem {
  const HubSourceItem({
    required this.id,
    required this.name,
    required this.kind,
    this.version = '',
    this.groupKey = '',
    this.groupName = '',
    this.enabled = true,
    this.builtin = false,
    this.detail = '',
  });

  final String id;
  final String name;
  final SourceHubKind kind;
  final String version;
  final String groupKey;
  final String groupName;
  final bool enabled;
  final bool builtin;
  final String detail;

  bool get userInstalled => !builtin && kind != SourceHubKind.subscription;
}

String hubExportFileName(HubSourceItem item, String stamp) {
  final raw = switch (item.kind) {
    SourceHubKind.js => jsSourceScriptId(item.id),
    SourceHubKind.py => pySourceScriptId(item.id),
    SourceHubKind.xbpq => 'xbpq-custom',
    _ => item.id,
  };
  final cleaned = raw
      .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_')
      .replaceAll(RegExp(r'[. ]+$'), '')
      .trim();
  final stem = cleaned.isEmpty
      ? 'source'
      : (RegExp(
              r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])$',
              caseSensitive: false,
            ).hasMatch(cleaned)
            ? '_$cleaned'
            : cleaned);
  final ext = item.kind == SourceHubKind.xbpq ? 'json' : 'zip';
  return '$stem-$stamp.$ext';
}

/// 内置订阅 / 在线仓库预设：列表展示并带「导入」按钮。
class HubPreset {
  const HubPreset({
    required this.kind,
    required this.name,
    required this.url,
    this.description = '',
    this.isRepository = false,
  });

  final SourceHubKind kind;
  final String name;
  final String url;
  final String description;
  final bool isRepository;
}

/// 出厂内置的 XBPQ / JS / PY 订阅与小果模块仓库。
///
/// 这些地址本来分散在自定义源、JS 沙箱、PY 沙箱与原生核心仓库配置里，
/// 统一收进「在线仓库和订阅」展示，逐个带「导入」按钮。
const builtinHubPresets = <HubPreset>[
  HubPreset(
    kind: SourceHubKind.xbpq,
    name: 'XBPQ 网页配置',
    url:
        'https://raw.githubusercontent.com/'
        'wokaotianshi123/wokaotianshi123.github.io/refs/heads/main/'
        'hongguo/config.json',
    description: '内置 MacCMS / XBPQ 网页站源订阅',
  ),
  HubPreset(
    kind: SourceHubKind.xbpq,
    name: 'XBPQ 采集配置',
    url:
        'https://raw.githubusercontent.com/'
        'wokaotianshi123/jgcj/refs/heads/main/hongguo.json',
    description: '内置采集接口站源订阅',
  ),
  HubPreset(
    kind: SourceHubKind.js,
    name: '小果 JS 订阅',
    url:
        'https://raw.githubusercontent.com/'
        'wokaotianshi123/config/refs/heads/main/xiaoguojs/xiaoguo.json',
    description: '小果影视 JS 脚本源订阅',
  ),
  HubPreset(
    kind: SourceHubKind.js,
    name: 'HGhub 插件订阅',
    url:
        'https://raw.githubusercontent.com/'
        'lionlee0724/hghub-plugin/refs/heads/main/manifest.json',
    description: 'HGhub 插件源订阅（HPP 在沙箱内适配）',
  ),
  HubPreset(
    kind: SourceHubKind.py,
    name: '小果 PY 订阅',
    url:
        'https://raw.githubusercontent.com/'
        'wokaotianshi123/config/refs/heads/main/xiaoguopy/xiaoguo.json',
    description: '小果影视 Python 蜘蛛源订阅',
  ),
  HubPreset(
    kind: SourceHubKind.module,
    name: '官方仓库',
    url:
        'https://raw.githubusercontent.com/'
        'guoapp-modules/index/main/index.json',
    description: '核心内置 guoapp-modules 官方 index.json',
    isRepository: true,
  ),
  HubPreset(
    kind: SourceHubKind.module,
    name: '爱短剧',
    url: 'https://xduo.bbroot.com/idj/duo.json',
    description: '核心内置爱短剧模块商店',
    isRepository: true,
  ),
  HubPreset(
    kind: SourceHubKind.module,
    name: 'jqk4388',
    url:
        'https://raw.githubusercontent.com/'
        'jqk4388/guoapp-modules-private/refs/heads/main/index.json',
    description: '核心内置 jqk4388 模块仓库',
    isRepository: true,
  ),
  HubPreset(
    kind: SourceHubKind.module,
    name: '小果模块社区仓库',
    url:
        'https://raw.githubusercontent.com/'
        '1021419217/xg-modules/main/index.json',
    description: '社区小果模块 index.json',
    isRepository: true,
  ),
];

/// 收集四类已安装源（外加订阅源），按当前分组配置归类。
List<HubSourceItem> collectInstalledSources(
  LocalStore store, {
  Set<String> builtinModuleIds = const {'hongguo'},
}) {
  final layout = store.sourceLayout;
  final items = <HubSourceItem>[];
  for (final site in store.permittedSources) {
    if (site.id.isEmpty) continue;
    final kind = SourceHubKind.of(site.id);
    final key = layout.keyOf(site);
    items.add(
      HubSourceItem(
        id: site.id,
        name: site.name,
        kind: kind,
        groupKey: key,
        groupName: layout.nameOf(key),
        enabled: store.sourceEnabled(site.id),
        builtin:
            kind == SourceHubKind.module &&
            (builtinModuleIds.contains(site.id) ||
                !SourceSite.isModule(site.id)),
        detail: site.description,
      ),
    );
  }
  return items;
}

/// 按用户分组配置归类；同组内按类型与名称排序。
List<({String key, String name, List<HubSourceItem> items})> groupHubSources(
  List<HubSourceItem> sources,
) {
  final buckets = <String, List<HubSourceItem>>{};
  for (final item in sources) {
    (buckets[item.groupKey] ??= []).add(item);
  }
  final keys = [...buckets.keys]
    ..sort((a, b) {
      final ra = SourceClass.rankOf(a);
      final rb = SourceClass.rankOf(b);
      return ra != rb ? ra.compareTo(rb) : a.compareTo(b);
    });
  return [
    for (final key in keys)
      (
        key: key,
        name: buckets[key]!.first.groupName,
        items: [...buckets[key]!]
          ..sort((a, b) {
            final kind = a.kind.index.compareTo(b.kind.index);
            return kind != 0 ? kind : a.name.compareTo(b.name);
          }),
      ),
  ];
}

/// 合集 zip 的清单文件名与目录约定。
///
/// ```
/// manifest.json
/// xbpq/custom-sources.json
/// module/<名称>.zip
/// js/<名称>.js | js/<名称>.zip
/// py/<名称>.py | py/<名称>.zip
/// ```
/// 本地加载同样认这套结构：放进 `Download/xiaoguo` 下对应子目录即可，
/// 也可以直接放一个包含三类源的总合集 zip。
const hubCollectionManifest = 'manifest.json';
const hubCollectionModuleDir = 'module';
const hubCollectionJsDir = 'js';
const hubCollectionPyDir = 'py';
const hubCollectionXbpqDir = 'xbpq';

Set<String> hubSiteIdSnapshot(LocalStore store) => {
  for (final site in SourceSite.allValues) site.id,
  for (final site in SourceSite.jsValues) site.id,
  for (final site in SourceSite.pyValues) site.id,
  for (final site in store.customSources) site.id,
};

List<String> newHubSiteIds(Set<String> before, Set<String> after) =>
    (after.difference(before).toList()..sort());

/// 合集 zip 的导入汇总。
class HubImportReport {
  const HubImportReport({
    this.modules = 0,
    this.js = 0,
    this.py = 0,
    this.xbpq = 0,
    this.subscriptions = 0,
    this.failures = const [],
    this.addedSiteIds = const [],
  });

  final int modules;
  final int js;
  final int py;
  final int xbpq;
  final int subscriptions;
  final List<String> failures;
  final List<String> addedSiteIds;

  int get total => modules + js + py + xbpq + subscriptions;
  bool get ok => failures.isEmpty;

  String get summary {
    final parts = <String>[
      if (modules > 0) '模块 $modules',
      if (js > 0) 'JS $js',
      if (py > 0) 'PY $py',
      if (xbpq > 0) 'XBPQ $xbpq',
      if (subscriptions > 0) '订阅 $subscriptions',
    ];
    final text = parts.isEmpty ? '没有识别到可导入的源' : '已导入 ${parts.join('、')}';
    return failures.isEmpty
        ? text
        : '$text；失败 ${failures.length} 项：${failures.join('；')}';
  }
}

/// 把选中的源打成一份合集 zip。
///
/// 模块、JS、PY 分别复用核心与沙箱已有的导出格式，XBPQ 用核心导出的
/// JSON；它们作为成员按目录放进一个总 zip，恢复时按目录分派安装。
Future<Uint8List> buildSourceCollection({
  required AppRepository repository,
  JsSourceService? js,
  PySourceService? py,
  required bool includeXbpq,
  List<String> moduleIds = const [],
  List<String> jsIds = const [],
  List<String> pyIds = const [],
}) async {
  final archive = Archive();
  final rows = <Map<String, Object>>[];

  void add(String name, List<int> bytes) {
    archive.add(ArchiveFile(name, bytes.length, bytes));
  }

  if (includeXbpq) {
    try {
      final content = await repository.exportCustomSources();
      if (content.trim().isNotEmpty) {
        final bytes = utf8.encode(content);
        add('$hubCollectionXbpqDir/custom-sources.json', bytes);
        rows.add({
          'kind': 'xbpq',
          'path': '$hubCollectionXbpqDir/custom-sources.json',
        });
      }
    } catch (_) {
      // 没有自定义 XBPQ 或未开启该后端时跳过。
    }
  }

  try {
    final export = await repository.exportModules(ids: moduleIds);
    if (export.bytes.isNotEmpty) {
      add('$hubCollectionModuleDir/modules.zip', export.bytes);
      rows.add({
        'kind': 'module',
        'path': '$hubCollectionModuleDir/modules.zip',
        'count': export.count,
      });
    }
  } catch (_) {
    // 一个模块都没装时跳过。
  }

  if (js != null && js.initialized) {
    try {
      final bytes = js.exportZip(ids: jsIds);
      add('$hubCollectionJsDir/sources.zip', bytes);
      rows.add({'kind': 'js', 'path': '$hubCollectionJsDir/sources.zip'});
    } catch (_) {
      // 没有 JS 源时跳过。
    }
  }

  if (py != null && py.initialized) {
    try {
      final bytes = py.exportZip(ids: pyIds);
      add('$hubCollectionPyDir/sources.zip', bytes);
      rows.add({'kind': 'py', 'path': '$hubCollectionPyDir/sources.zip'});
    } catch (_) {
      // 没有 PY 源时跳过。
    }
  }

  if (rows.isEmpty) throw StateError('没有可导出的源，请至少勾选一项');

  final manifest = const JsonEncoder.withIndent('  ').convert({
    'format': 'guoapp-source-collection',
    'version': 1,
    'created': DateTime.now().toIso8601String(),
    'items': rows,
  });
  add(hubCollectionManifest, utf8.encode(manifest));
  return Uint8List.fromList(ZipEncoder().encodeBytes(archive));
}

/// 把合集 zip 里的成员按目录中转到对应的导入器。
Future<HubImportReport> importSourceCollection(
  Uint8List bytes, {
  required AppRepository repository,
  required LocalStore store,
  JsSourceService? js,
  PySourceService? py,
  bool clearBeforeImport = false,
}) async {
  final Archive archive;
  try {
    archive = ZipDecoder().decodeBytes(bytes);
  } catch (error) {
    throw FormatException('不是有效的 zip：$error');
  }
  return importArchiveEntries(
    archive,
    repository: repository,
    store: store,
    js: js,
    py: py,
    clearBeforeImport: clearBeforeImport,
  );
}

String _archiveBucketOf(String key) {
  final segments = key.split('/').where((s) => s.isNotEmpty).toList();
  if (segments.length < 2) return '';
  final dirs = [
    for (final segment in segments.sublist(0, segments.length - 1))
      segment.toLowerCase(),
  ];
  for (final name in [
    hubCollectionModuleDir,
    hubCollectionJsDir,
    hubCollectionPyDir,
    hubCollectionXbpqDir,
  ]) {
    if (dirs.contains(name)) return name;
  }
  return '';
}

Uint8List _archiveFileBytes(ArchiveFile file) =>
    Uint8List.fromList(file.content);

Future<HubImportReport> importArchiveEntries(
  Archive archive, {
  required AppRepository repository,
  required LocalStore store,
  JsSourceService? js,
  PySourceService? py,
  bool clearBeforeImport = false,
}) async {
  final moduleFiles = <({String name, Uint8List bytes})>[];
  final jsFiles = <({String name, Uint8List bytes})>[];
  final pyFiles = <({String name, Uint8List bytes})>[];
  final xbpqFiles = <String>[];

  for (final file in archive) {
    if (!file.isFile) continue;
    final key = file.name
        .replaceAll(r'\', '/')
        .replaceFirst(RegExp(r'^\./'), '');
    if (key.startsWith('__MACOSX') || p.posix.basename(key).startsWith('._')) {
      continue;
    }
    final name = p.posix.basename(key);
    final lower = name.toLowerCase();
    if (key.toLowerCase() == hubCollectionManifest) continue;
    final content = _archiveFileBytes(file);
    final bucket = _archiveBucketOf(key);
    if (bucket == hubCollectionModuleDir) {
      if (lower.endsWith('.zip') || lower.endsWith('.idjplugin')) {
        moduleFiles.add((name: name, bytes: content));
      }
    } else if (bucket == hubCollectionJsDir) {
      if (lower.endsWith('.js') || lower.endsWith('.zip')) {
        jsFiles.add((name: name, bytes: content));
      }
    } else if (bucket == hubCollectionPyDir) {
      if (lower.endsWith('.py') || lower.endsWith('.zip')) {
        pyFiles.add((name: name, bytes: content));
      }
    } else if (bucket == hubCollectionXbpqDir) {
      if (lower.endsWith('.json') || lower.endsWith('.txt')) {
        xbpqFiles.add(utf8.decode(content, allowMalformed: true));
      }
    } else if (!key.contains('/')) {
      if (lower.endsWith('.zip') || lower.endsWith('.idjplugin')) {
        moduleFiles.add((name: name, bytes: content));
      } else if (lower.endsWith('.js')) {
        jsFiles.add((name: name, bytes: content));
      } else if (lower.endsWith('.py')) {
        pyFiles.add((name: name, bytes: content));
      } else if (lower.endsWith('.json') && _looksLikeXbpqJson(content)) {
        xbpqFiles.add(utf8.decode(content, allowMalformed: true));
      }
    }
  }

  return _installCollected(
    moduleFiles: moduleFiles,
    jsFiles: jsFiles,
    pyFiles: pyFiles,
    xbpqFiles: xbpqFiles,
    repository: repository,
    store: store,
    js: js,
    py: py,
    clearBeforeImport: clearBeforeImport,
  );
}

bool _looksLikeModuleArchive(Uint8List bytes) {
  try {
    final archive = ZipDecoder().decodeBytes(bytes);
    return archive.files.any(
      (file) => file.isFile && _looksLikeModuleManifestName(file.name),
    );
  } catch (_) {
    return false;
  }
}

bool _looksLikeModuleManifestName(String entryName) {
  return p.posix.basename(entryName) == 'manifest.json';
}

bool _looksLikeModuleManifest(Uint8List bytes) {
  try {
    final decoded = jsonDecode(utf8.decode(bytes, allowMalformed: true));
    return decoded is Map &&
        decoded['id'] is String &&
        decoded['format'] != 'guoapp-source-collection';
  } catch (_) {
    return false;
  }
}

bool _looksLikeXbpqJson(Uint8List bytes) {
  try {
    final decoded = jsonDecode(utf8.decode(bytes, allowMalformed: true));
    if (decoded is! Map) return false;
    if (decoded['format'] == 'guoapp-source-collection') return false;
    if (decoded.containsKey('rule')) return true;
    if (decoded.containsKey('sites')) {
      final sites = decoded['sites'];
      if (sites is List &&
          sites.isNotEmpty &&
          sites.every(
            (item) => item is Map && item['api'] != null && item['url'] == null,
          )) {
        return false;
      }
      return true;
    }
    if (decoded['sources'] is List) {
      final sources = decoded['sources'] as List;
      return sources.any((item) => item is Map && item['rule'] != null);
    }
    return false;
  } catch (_) {
    return false;
  }
}

SourceHubKind? _scriptSubscriptionKind(String text, SourceHubKind? hint) {
  if (hint == SourceHubKind.js) return SourceHubKind.js;
  if (hint == SourceHubKind.py) return SourceHubKind.py;
  try {
    final decoded = jsonDecode(text);
    if (decoded is Map) {
      final url = decoded['url']?.toString().toLowerCase() ?? '';
      if (url.endsWith('.py')) return SourceHubKind.py;
      if (url.endsWith('.js')) return SourceHubKind.js;
      final list = decoded['sources'];
      if (list is List && list.isNotEmpty) {
        var pyCount = 0, jsCount = 0;
        for (final item in list) {
          final u = item is Map
              ? item['url']?.toString().toLowerCase() ?? ''
              : '';
          if (u.endsWith('.py')) pyCount++;
          if (u.endsWith('.js')) jsCount++;
        }
        if (pyCount > 0 && pyCount >= jsCount) return SourceHubKind.py;
        if (jsCount > 0) return SourceHubKind.js;
      }
    }
  } catch (_) {}
  return null;
}

/// 按类型安装已摊平的文件；本地加载与合集恢复共用同一条链路。
Future<HubImportReport> _installCollected({
  required List<({String name, Uint8List bytes})> moduleFiles,
  required List<({String name, Uint8List bytes})> jsFiles,
  required List<({String name, Uint8List bytes})> pyFiles,
  required List<String> xbpqFiles,
  required AppRepository repository,
  required LocalStore store,
  JsSourceService? js,
  PySourceService? py,
  bool clearBeforeImport = false,
}) async {
  var modules = 0, jsCount = 0, pyCount = 0, xbpq = 0;
  final failures = <String>[];
  final beforeSites = hubSiteIdSnapshot(store);
  final tempDir = await getTemporaryDirectory();
  final staging = Directory(
    p.join(tempDir.path, 'source-hub-${DateTime.now().microsecondsSinceEpoch}'),
  );
  await staging.create(recursive: true);

  try {
    if (xbpqFiles.isNotEmpty) {
      for (final content in xbpqFiles) {
        try {
          if (clearBeforeImport) await repository.resetCustomSources();
          final result = await repository.importCustomSources(content);
          final addedList = result['added'] as List? ?? const [];
          final updatedList = result['updated'] as List? ?? const [];
          final failedList = [
            for (final item in (result['failed'] as List? ?? const [])) '$item',
          ];
          final skippedList = [
            for (final item in (result['skipped'] as List? ?? const []))
              '$item',
          ];
          await store.syncCustomSources(await repository.customSources());
          xbpq += addedList.length + updatedList.length;
          if (failedList.isNotEmpty) {
            failures.add('XBPQ 失败：${failedList.join('；')}');
          }
          if (addedList.isEmpty && updatedList.isEmpty) {
            failures.add(
              skippedList.isNotEmpty
                  ? 'XBPQ 未导入新站源：${skippedList.take(5).join('；')}'
                  : 'XBPQ 配置未识别到可导入的站点规则',
            );
          }
        } catch (failure) {
          failures.add('XBPQ：$failure');
        }
      }
    }

    if (moduleFiles.isNotEmpty) {
      final paths = <String>[];
      for (final file in moduleFiles) {
        final target = File(
          p.join(staging.path, '${modules + paths.length}-${file.name}'),
        );
        await target.writeAsBytes(file.bytes);
        paths.add(target.path);
      }
      try {
        final prepared = await repository.prepareModules(files: paths);
        if (prepared.isEmpty) {
          failures.add('模块包：压缩包内未识别到可安装的模块');
        }
        for (final item in prepared) {
          if (!item.ok) {
            failures.add('模块 ${item.displayName}：${item.error}');
            continue;
          }
          try {
            await applyModuleInstall(repository, store, item.module!);
            modules++;
          } catch (failure) {
            failures.add('模块 ${item.module!.name}：$failure');
          }
        }
      } catch (failure) {
        failures.add('模块包：$failure');
      }
    }

    if (jsFiles.isNotEmpty) {
      final service = js ?? JsSourceService.current;
      if (service == null) {
        failures.add('JS 沙箱未启动，JS 源没有导入');
      } else {
        if (clearBeforeImport) await service.clearAll();
        for (final file in jsFiles) {
          try {
            if (file.name.toLowerCase().endsWith('.zip')) {
              final result = await service.importZip(file.bytes);
              jsCount += result.imported.length;
              failures.addAll(result.failed);
              if (result.imported.isEmpty && result.error.isNotEmpty) {
                failures.add('JS ${file.name}：${result.error}');
              }
            } else {
              final result = await service.import(
                utf8.decode(file.bytes, allowMalformed: true),
                file.name,
              );
              if (result.success) {
                jsCount++;
              } else {
                failures.add('JS ${file.name}：${result.error}');
              }
            }
          } catch (failure) {
            failures.add('JS ${file.name}：$failure');
          }
        }
      }
    }

    if (pyFiles.isNotEmpty) {
      final service = py ?? PySourceService.current;
      if (service == null) {
        failures.add('PY 沙箱未启动，PY 源没有导入');
      } else {
        if (clearBeforeImport) await service.clearAll();
        for (final file in pyFiles) {
          try {
            if (file.name.toLowerCase().endsWith('.zip')) {
              final result = await service.importZip(file.bytes);
              pyCount += result.imported.length;
              failures.addAll(result.failed);
              if (result.imported.isEmpty && result.error.isNotEmpty) {
                failures.add('PY ${file.name}：${result.error}');
              }
            } else {
              final result = await service.import(
                utf8.decode(file.bytes, allowMalformed: true),
                file.name,
              );
              if (result.success) {
                pyCount++;
              } else {
                failures.add('PY ${file.name}：${result.error}');
              }
            }
          } catch (failure) {
            failures.add('PY ${file.name}：$failure');
          }
        }
      }
    }
  } finally {
    try {
      if (await staging.exists()) await staging.delete(recursive: true);
    } catch (_) {}
  }
  JsSourceGateway.instance.refreshSources();
  PySourceGateway.instance.refreshSources();
  store.sourcesChanged();
  return HubImportReport(
    modules: modules,
    js: jsCount,
    py: pyCount,
    xbpq: xbpq,
    failures: failures,
    addedSiteIds: newHubSiteIds(beforeSites, hubSiteIdSnapshot(store)),
  );
}

enum LocalZipRoute { module, collection, jsZip, pyZip }

LocalZipRoute classifyLocalZipRoute(Archive archive, SourceHubKind? hint) {
  final entries =
      [
        for (final file in archive)
          if (file.isFile)
            (
              key: file.name
                  .replaceAll(r'\', '/')
                  .replaceFirst(RegExp(r'^\./'), ''),
              file: file,
            ),
      ].where((entry) {
        return !entry.key.startsWith('__MACOSX') &&
            !p.posix.basename(entry.key).startsWith('._');
      }).toList();

  var hasModuleManifest = false;
  var hasNestedModuleZip = false;
  var hasJs = false;
  var hasPy = false;
  var hasXbpq = false;
  for (final entry in entries) {
    final lower = entry.key.toLowerCase();
    if (lower.endsWith('.js')) hasJs = true;
    if (lower.endsWith('.py')) hasPy = true;
    final bytes = _archiveFileBytes(entry.file);
    if (_looksLikeModuleManifestName(entry.key) &&
        _looksLikeModuleManifest(bytes)) {
      hasModuleManifest = true;
    }
    if (lower.endsWith('.zip') && _looksLikeModuleArchive(bytes)) {
      hasNestedModuleZip = true;
    }
    final isRootOrXbpqDir =
        !entry.key.contains('/') ||
        _archiveBucketOf(entry.key) == hubCollectionXbpqDir;
    if (isRootOrXbpqDir &&
        lower.endsWith('.json') &&
        _looksLikeXbpqJson(bytes)) {
      hasXbpq = true;
    }
  }
  if (hasModuleManifest) return LocalZipRoute.module;

  final buckets = <String>{
    for (final entry in entries) _archiveBucketOf(entry.key),
  }..remove('');
  if (buckets.isNotEmpty) return LocalZipRoute.collection;

  if (hasNestedModuleZip || hasXbpq) return LocalZipRoute.collection;
  if (hint == SourceHubKind.py && hasPy) return LocalZipRoute.pyZip;
  if (hint == SourceHubKind.js && hasJs) return LocalZipRoute.jsZip;
  if (hasPy && !hasJs) return LocalZipRoute.pyZip;
  if (hasJs && !hasPy) return LocalZipRoute.jsZip;
  return LocalZipRoute.module;
}

Future<HubImportReport> importLocalSourceFile(
  File file, {
  SourceHubKind? hint,
  required AppRepository repository,
  required LocalStore store,
  JsSourceService? js,
  PySourceService? py,
}) async {
  final bytes = await file.readAsBytes();
  return importLocalSourceData(
    p.basename(file.path),
    bytes,
    hint: hint,
    sourcePath: file.path,
    repository: repository,
    store: store,
    js: js,
    py: py,
  );
}

Future<HubImportReport> _importLocalScriptJson(
  SourceHubKind kind,
  String text, {
  required String fileName,
  String? sourcePath,
  required LocalStore store,
  JsSourceService? js,
  PySourceService? py,
}) async {
  final beforeSites = hubSiteIdSnapshot(store);
  var count = 0;
  final failures = <String>[];
  if (kind == SourceHubKind.py) {
    final service = py ?? PySourceService.current;
    if (service == null) {
      return const HubImportReport(failures: ['PY 沙箱未启动，PY 源没有导入']);
    }
    final result = await service.importLocalSubscription(
      text,
      configPath: sourcePath,
    );
    count = result.imported.length;
    failures.addAll(result.failed);
    if (result.imported.isEmpty && result.error.isNotEmpty) {
      failures.add('PY $fileName：${result.error}');
    }
  } else {
    final service = js ?? JsSourceService.current;
    if (service == null) {
      return const HubImportReport(failures: ['JS 沙箱未启动，JS 源没有导入']);
    }
    final result = await service.importLocalSubscription(
      text,
      configPath: sourcePath,
    );
    count = result.imported.length;
    failures.addAll(result.failed);
    if (result.imported.isEmpty && result.error.isNotEmpty) {
      failures.add('JS $fileName：${result.error}');
    }
  }
  if (count == 0 && failures.isEmpty) {
    failures.add('$fileName：没有导入任何新源');
  }
  JsSourceGateway.instance.refreshSources();
  PySourceGateway.instance.refreshSources();
  store.sourcesChanged();
  return HubImportReport(
    js: kind == SourceHubKind.js ? count : 0,
    py: kind == SourceHubKind.py ? count : 0,
    failures: failures,
    addedSiteIds: newHubSiteIds(beforeSites, hubSiteIdSnapshot(store)),
  );
}

Future<HubImportReport> importLocalSourceData(
  String fileName,
  Uint8List bytes, {
  SourceHubKind? hint,
  String? sourcePath,
  required AppRepository repository,
  required LocalStore store,
  JsSourceService? js,
  PySourceService? py,
}) async {
  final lower = fileName.toLowerCase();

  Future<HubImportReport> run({
    List<({String name, Uint8List bytes})> moduleFiles = const [],
    List<({String name, Uint8List bytes})> jsFiles = const [],
    List<({String name, Uint8List bytes})> pyFiles = const [],
    List<String> xbpqFiles = const [],
  }) => _installCollected(
    moduleFiles: moduleFiles,
    jsFiles: jsFiles,
    pyFiles: pyFiles,
    xbpqFiles: xbpqFiles,
    repository: repository,
    store: store,
    js: js,
    py: py,
  );

  if (lower.endsWith('.json')) {
    final text = utf8.decode(bytes, allowMalformed: true);
    if (!_looksLikeXbpqJson(bytes)) {
      final scriptKind = _scriptSubscriptionKind(text, hint);
      if (scriptKind != null) {
        return _importLocalScriptJson(
          scriptKind,
          text,
          fileName: fileName,
          sourcePath: sourcePath,
          store: store,
          js: js,
          py: py,
        );
      }
    }
    return run(xbpqFiles: [text]);
  }
  if (lower.endsWith('.js')) {
    return run(jsFiles: [(name: fileName, bytes: bytes)]);
  }
  if (lower.endsWith('.py')) {
    return run(pyFiles: [(name: fileName, bytes: bytes)]);
  }
  if (lower.endsWith('.zip') || lower.endsWith('.idjplugin')) {
    Archive? archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } catch (_) {}
    final route = archive != null
        ? classifyLocalZipRoute(archive, hint)
        : LocalZipRoute.module;
    if (route == LocalZipRoute.collection && archive != null) {
      return importArchiveEntries(
        archive,
        repository: repository,
        store: store,
        js: js,
        py: py,
      );
    }
    if (route == LocalZipRoute.jsZip) {
      return run(jsFiles: [(name: fileName, bytes: bytes)]);
    }
    if (route == LocalZipRoute.pyZip) {
      return run(pyFiles: [(name: fileName, bytes: bytes)]);
    }
    return run(moduleFiles: [(name: fileName, bytes: bytes)]);
  }
  throw FormatException('不支持的文件类型：$fileName');
}

/// `Download/xiaoguo` 下的热加载目录。
class LocalSourceDirectories {
  const LocalSourceDirectories({
    required this.root,
    required this.module,
    required this.js,
    required this.py,
  });

  final String root;
  final String module;
  final String js;
  final String py;
}

Future<LocalSourceDirectories> localSourceDirectories() async {
  final downloads = Platform.isAndroid
      ? '/storage/emulated/0/Download'
      : (await getDownloadsDirectory())?.path ??
            (await getApplicationDocumentsDirectory()).path;
  final root = p.join(downloads, 'xiaoguo');
  return LocalSourceDirectories(
    root: root,
    module: p.join(root, 'module'),
    js: p.join(root, 'js'),
    py: p.join(root, 'py'),
  );
}

/// 保证 module / js / py 三个文件夹存在，方便用户直接拷文件进去。
Future<LocalSourceDirectories> ensureLocalSourceDirectories() async {
  final dirs = await localSourceDirectories();
  for (final path in [dirs.module, dirs.js, dirs.py]) {
    await Directory(path).create(recursive: true);
  }
  return dirs;
}

/// 一个待安装的热加载文件。
class LocalSourceFile {
  const LocalSourceFile({
    required this.name,
    required this.path,
    required this.kind,
    this.size = 0,
    this.modified,
    this.folder = '',
    this.uri = '',
  });

  final String name;
  final String path;
  final SourceHubKind kind;
  final int size;
  final DateTime? modified;
  final String folder;
  final String uri;

  bool get isSaf => uri.isNotEmpty;

  String get sizeLabel {
    if (size <= 0) return '—';
    if (size < 1024) return '$size B';
    if (size < 1024 * 1024) return '${(size / 1024).toStringAsFixed(1)} KB';
    return '${(size / 1024 / 1024).toStringAsFixed(1)} MB';
  }
}

({SourceHubKind kind, String folder})? classifyLocalSourceEntry(
  String name,
  String relativeDir,
) {
  if (name.startsWith('._') || name.startsWith('.')) return null;
  final lower = name.toLowerCase();
  final segments = [
    for (final segment in relativeDir.replaceAll(r'\', '/').split('/'))
      if (segment.trim().isNotEmpty) segment.toLowerCase(),
  ];
  for (final folder in const ['module', 'js', 'py', 'xbpq']) {
    if (!segments.contains(folder)) continue;
    switch (folder) {
      case 'module':
        if (lower.endsWith('.zip') || lower.endsWith('.idjplugin')) {
          return (kind: SourceHubKind.module, folder: 'module');
        }
      case 'js':
        if (lower.endsWith('.js') ||
            lower.endsWith('.zip') ||
            lower.endsWith('.json')) {
          return (kind: SourceHubKind.js, folder: 'js');
        }
      case 'py':
        if (lower.endsWith('.py') ||
            lower.endsWith('.zip') ||
            lower.endsWith('.json')) {
          return (kind: SourceHubKind.py, folder: 'py');
        }
      case 'xbpq':
        if (lower.endsWith('.json') || lower.endsWith('.txt')) {
          return (kind: SourceHubKind.xbpq, folder: 'xbpq');
        }
    }
    return null;
  }
  if (segments.isEmpty) {
    if (lower.endsWith('.zip') || lower.endsWith('.idjplugin')) {
      return (kind: SourceHubKind.module, folder: '');
    }
    if (lower.endsWith('.js')) return (kind: SourceHubKind.js, folder: '');
    if (lower.endsWith('.py')) return (kind: SourceHubKind.py, folder: '');
    if (lower.endsWith('.json')) return (kind: SourceHubKind.xbpq, folder: '');
  }
  return null;
}

Future<List<LocalSourceFile>> scanLocalSourceFiles({
  String? rootOverride,
}) async {
  final root = rootOverride ?? (await localSourceDirectories()).root;
  final moduleDir = p.join(root, 'module');
  final jsDir = p.join(root, 'js');
  final pyDir = p.join(root, 'py');
  final found = <LocalSourceFile>[];

  void scan(String path, String relativeDir, int depth) {
    final directory = Directory(path);
    final List<FileSystemEntity> entities;
    try {
      if (!directory.existsSync()) return;
      entities = directory.listSync(followLinks: false);
    } catch (_) {
      return;
    }
    for (final entity in entities) {
      final name = p.basename(entity.path);
      if (entity is Directory) {
        if (depth < 3) {
          final childRel = relativeDir.isEmpty ? name : '$relativeDir/$name';
          scan(entity.path, childRel, depth + 1);
        }
        continue;
      }
      if (entity is! File) continue;
      final entry = classifyLocalSourceEntry(name, relativeDir);
      if (entry == null) continue;
      try {
        found.add(
          LocalSourceFile(
            name: name,
            path: entity.path,
            kind: entry.kind,
            folder: entry.folder,
            size: entity.lengthSync(),
            modified: entity.lastModifiedSync(),
          ),
        );
      } catch (_) {}
    }
  }

  scan(moduleDir, 'module', 1);
  scan(jsDir, 'js', 1);
  scan(pyDir, 'py', 1);
  scan(root, '', 3);
  found.sort((a, b) {
    final left = a.modified, right = b.modified;
    if (left != null && right != null && left != right)
      return right.compareTo(left);
    return a.path.compareTo(b.path);
  });
  return found;
}

const _safTreeUriKey = 'source_hub_saf_tree_uri';
const _safTreeNameKey = 'source_hub_saf_tree_name';

Future<Map<String, String>?> pickLocalSourceTree() async {
  final picked = await AppDevice.openSourceTree();
  if (picked == null) return null;
  final uri = picked['uri'] as String? ?? '';
  if (uri.isEmpty) return null;
  final name = picked['name'] as String? ?? uri;
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString(_safTreeUriKey, uri);
  await prefs.setString(_safTreeNameKey, name);
  return {'uri': uri, 'name': name};
}

Future<Map<String, String>?> savedLocalSourceTree() async {
  final prefs = await SharedPreferences.getInstance();
  final uri = prefs.getString(_safTreeUriKey) ?? '';
  if (uri.isEmpty) return null;
  return {'uri': uri, 'name': prefs.getString(_safTreeNameKey) ?? uri};
}

Future<void> clearLocalSourceTree() async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.remove(_safTreeUriKey);
  await prefs.remove(_safTreeNameKey);
}

Future<List<LocalSourceFile>> scanSafLocalSourceFiles(String treeUri) async {
  final rows = await AppDevice.listSourceTree(treeUri);
  final found = <LocalSourceFile>[];
  for (final row in rows) {
    final name = row['name'] as String? ?? '';
    final relativeDir = row['relativeDir'] as String? ?? '';
    final uri = row['uri'] as String? ?? '';
    if (name.isEmpty || uri.isEmpty) continue;
    final entry = classifyLocalSourceEntry(name, relativeDir);
    if (entry == null) continue;
    final modifiedMs = row['lastModified'] as int? ?? 0;
    found.add(
      LocalSourceFile(
        name: name,
        path: uri,
        uri: uri,
        kind: entry.kind,
        folder: entry.folder,
        size: (row['size'] as num?)?.toInt() ?? 0,
        modified: modifiedMs > 0
            ? DateTime.fromMillisecondsSinceEpoch(modifiedMs)
            : null,
      ),
    );
  }
  found.sort((a, b) {
    final left = a.modified, right = b.modified;
    if (left != null && right != null && left != right)
      return right.compareTo(left);
    return a.name.compareTo(b.name);
  });
  return found;
}

/// 一键恢复默认：删除所有用户安装的源，恢复随包内置源。
///
/// 内置红果模块、JS 内置 hongguo.js、PY 内置 wangpan.py / cctv.py 会重新装回；
/// 用户自定义 XBPQ、TVBox 订阅与用户脚本 / 模块全部清空。
Future<HubImportReport> restoreDefaultSources({
  required AppRepository repository,
  required LocalStore store,
  JsSourceService? js,
  PySourceService? py,
}) async {
  final failures = <String>[];
  var removed = 0;
  try {
    final result = await repository.resetModules();
    removed += result.removed.length;
  } catch (failure) {
    failures.add('小果模块：$failure');
  }
  try {
    final customs = await repository.customSources();
    await repository.resetCustomSources();
    await store.syncCustomSources(await repository.customSources());
    removed += customs.length;
  } catch (failure) {
    failures.add('自定义 XBPQ：$failure');
  }
  try {
    await repository.tvboxClear();
    store.sourcesChanged();
  } catch (failure) {
    failures.add('XBPQ 订阅：$failure');
  }

  final jsService = js ?? JsSourceService.current;
  if (jsService != null) {
    try {
      await jsService.clearAll();
      for (final preset in kPresetJsSources) {
        final script = await preset.loadScript();
        await jsService.import(script, preset.fileName);
      }
      await jsService.switchSource('hongguo');
      JsSourceGateway.instance.refreshSources();
      removed++;
    } catch (failure) {
      failures.add('JS 沙箱：$failure');
    }
  }
  final pyService = py ?? PySourceService.current;
  if (pyService != null) {
    try {
      await pyService.clearAll();
      await pyService.restoreBundled();
      PySourceGateway.instance.refreshSources();
      if (pyService.activeSourceId.isEmpty) {
        final first = pyService.sources.isEmpty
            ? ''
            : pyService.sources.first.id;
        if (first.isNotEmpty) await pyService.switchSource(first);
      }
      removed++;
    } catch (failure) {
      failures.add('PY 沙箱：$failure');
    }
  }
  var layout = store.sourceLayout;
  for (final site in SourceSite.allValues) {
    layout = layout.withoutAssignment(site.id);
  }
  await store.saveSourceLayout(layout);
  store.sourcesChanged();
  return HubImportReport(subscriptions: removed, failures: failures);
}

/// 下载在线压缩包 / 订阅 JSON 的字节。
Future<Uint8List> downloadHubBytes(String url) async {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || !(uri.scheme == 'http' || uri.scheme == 'https')) {
    throw FormatException('请输入有效的 http(s) 地址');
  }
  final response = await http.get(uri).timeout(const Duration(seconds: 30));
  if (response.statusCode < 200 || response.statusCode >= 300) {
    throw AppFailure('下载失败：HTTP ${response.statusCode}');
  }
  return Uint8List.fromList(response.bodyBytes);
}

Future<String> importXbpqHubSubscription(
  String url, {
  required AppRepository repository,
  required LocalStore store,
}) async {
  final trimmed = url.trim();
  if (trimmed.isEmpty) throw const FormatException('请输入 XBPQ 订阅地址');
  Object? customError;
  try {
    final result = await repository.importCustomSources(trimmed);
    final added = (result['added'] as List? ?? const []).length;
    final updated = (result['updated'] as List? ?? const []).length;
    final failed = [
      for (final item in (result['failed'] as List? ?? const [])) '$item',
    ];
    if (added + updated > 0) {
      await store.syncCustomSources(await repository.customSources());
      store.sourcesChanged();
      final parts = <String>[
        if (added > 0) '新增 $added',
        if (updated > 0) '更新 $updated',
      ];
      final failureText = failed.isEmpty
          ? ''
          : '；失败 ${failed.length} 项：${failed.take(3).join('；')}';
      return '已导入 XBPQ 源 ${added + updated} 个（${parts.join('、')}）$failureText';
    }
    final skipped = result['skipped'] as List? ?? const [];
    customError = failed.isNotEmpty
        ? failed.take(3).join('；')
        : skipped.isNotEmpty
        ? '$skipped'.replaceAll('[', '').replaceAll(']', '')
        : null;
  } catch (error) {
    customError = error;
  }

  try {
    final tvbox = await repository.tvboxSubscribe(trimmed);
    store.sourcesChanged();
    final count = (tvbox['supportedCount'] as num?)?.toInt() ?? 0;
    if (count > 0) return 'XBPQ 订阅已导入，支持 $count 个站源';
  } catch (_) {}
  throw AppFailure(
    '未从订阅中识别到可导入的站源${customError != null ? '（$customError）' : ''}',
  );
}

/// 在线仓库和订阅的统一导入入口。
///
/// 根据类型与地址后缀自动分派：`.zip` 走压缩包导入，其余按类型走订阅或仓库。
Future<String> importHubUrl(
  SourceHubKind kind,
  String url, {
  required AppRepository repository,
  required LocalStore store,
  JsSourceService? js,
  PySourceService? py,
  Future<List<ModuleIndexEntry>?> Function(List<ModuleIndexEntry>)?
  onPickModules,
}) async {
  final trimmed = url.trim();
  final lower = trimmed.toLowerCase();
  final isZip = lower.endsWith('.zip');
  if (kind == SourceHubKind.module && !isZip) {
    final repos = await repository.moduleRepositories();
    final existing = [...repos.repositories];
    var active = existing.indexWhere((item) => item.url == trimmed);
    if (active < 0) {
      active = existing.length;
      existing.add(ModuleRepository(name: '自定义仓库', url: trimmed));
    }
    await repository.saveModuleRepositories(existing, active);
    final index = await repository.moduleIndex();
    if (index.entries.isEmpty) return '仓库已启用，但暂时没有可用模块';
    if (onPickModules == null) {
      return '仓库已启用，共 ${index.entries.length} 个模块，可在「已安装」里检查更新';
    }
    final picked = await onPickModules(index.entries);
    if (picked == null || picked.isEmpty) {
      return '仓库已启用，共 ${index.entries.length} 个模块';
    }
    var count = 0;
    final failures = <String>[];
    for (final entry in picked) {
      try {
        final module = await repository.prepareModule(
          indexed: entry.id,
          bundled: entry.bundled,
        );
        await applyModuleInstall(repository, store, module);
        count++;
      } catch (failure) {
        failures.add('${entry.name}：$failure');
      }
    }
    store.sourcesChanged();
    return '仓库已启用，已导入 $count 个模块${failures.isEmpty ? '' : '；失败：${failures.join('；')}'}';
  }
  if (isZip) {
    final bytes = await downloadHubBytes(trimmed);
    final segments = Uri.tryParse(trimmed)?.pathSegments ?? const <String>[];
    final uriName = segments.isEmpty ? '' : segments.last;
    final report = await importLocalSourceData(
      uriName.toLowerCase().endsWith('.zip') ? uriName : 'package.zip',
      bytes,
      hint: kind,
      repository: repository,
      store: store,
      js: js,
      py: py,
    );
    return report.summary;
  }
  switch (kind) {
    case SourceHubKind.xbpq:
      return importXbpqHubSubscription(
        trimmed,
        repository: repository,
        store: store,
      );
    case SourceHubKind.js:
    case SourceHubKind.py:
      throw StateError('订阅需要先选择条目，请在页面上通过订阅选择器导入');
    case SourceHubKind.module:
      throw StateError('模块仓库地址无效');
    case SourceHubKind.subscription:
      final result = await repository.tvboxSubscribe(trimmed);
      store.sourcesChanged();
      return '订阅已导入';
  }
}

/// 卸载单个源（内置源不可卸载，订阅源需整条订阅一起清）。
Future<void> uninstallHubSource(
  HubSourceItem item, {
  required AppRepository repository,
  required LocalStore store,
  JsSourceService? js,
  PySourceService? py,
}) async {
  switch (item.kind) {
    case SourceHubKind.module:
      if (item.builtin) throw StateError('内置站源不支持卸载');
      if (repository.supportsDownloads) {
        try {
          await repository.controlDownloads('pauseSource', id: item.id);
        } catch (_) {}
      }
      await repository.uninstallModule(item.id);
      await store.saveSourceLayout(
        store.sourceLayout.withoutAssignment(item.id),
      );
      store.sourcesChanged();
    case SourceHubKind.xbpq:
      await repository.removeCustomSource(item.id);
      await store.syncCustomSources(await repository.customSources());
      await store.saveSourceLayout(
        store.sourceLayout.withoutAssignment(item.id),
      );
    case SourceHubKind.js:
      final service = js ?? JsSourceService.current;
      if (service == null) throw StateError('JS 沙箱未启动');
      final meta = service.sourceById(jsSourceScriptId(item.id));
      if (meta == null) throw StateError('找不到 JS 脚本源');
      await service.removeSource(meta.id);
      JsSourceGateway.instance.refreshSources();
      store.sourcesChanged();
      await store.saveSourceLayout(
        store.sourceLayout.withoutAssignment(item.id),
      );
    case SourceHubKind.py:
      final service = py ?? PySourceService.current;
      if (service == null) throw StateError('PY 沙箱未启动');
      final meta = service.sourceById(pySourceScriptId(item.id));
      if (meta == null) throw StateError('找不到 PY 脚本源');
      final path = service.pathOf(meta.id) ?? '';
      await service.removeSource(meta.id);
      if (path.isNotEmpty) await PyBridge.dispose(path);
      PySourceGateway.instance.refreshSources();
      store.sourcesChanged();
      await store.saveSourceLayout(
        store.sourceLayout.withoutAssignment(item.id),
      );
    case SourceHubKind.subscription:
      await repository.tvboxClear();
      store.sourcesChanged();
  }
}
