import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'core_bridge.dart';
import 'js_source/js_source_service.dart';
import 'local_store.dart';
import 'py_source/py_source_service.dart';

/// 备份里脚本包 / 模块包这些「文件型」内容的采集与恢复。
///
/// 用户、记录、设置由 [LocalStore] 负责；这里补上它够不着的东西：
/// 自定义 XBPQ（核心登记表）、JS / PY 沙箱脚本（应用支持目录）、
/// 已安装模块（核心模块目录）。全部塞进同一个备份 JSON，换设备时一个
/// 文件就能把站源、脚本和模块一起带走，不依赖模块仓库还在不在线。

/// 采集附加段：`customSources` / `jsSources` / `pySources` / `moduleArchive`。
///
/// 每一段都独立 try：某个沙箱没启动或没有模块时跳过该段，不能让整份备份失败。
Future<Map<String, Object?>> collectBackupExtras(
  AppRepository repository,
) async {
  final extras = <String, Object?>{};

  try {
    final content = await repository.exportCustomSources();
    if (content.trim().isNotEmpty) extras['customSources'] = content;
  } catch (_) {
    // 没有自定义 XBPQ，或这个后端不支持自定义源。
  }

  final js = JsSourceService.current;
  if (js != null && js.initialized && js.sources.isNotEmpty) {
    try {
      extras['jsSources'] = {
        'active': js.activeSourceId,
        'archive': base64Encode(js.exportZip()),
      };
    } catch (_) {
      // 脚本读不全时不写半份包，备份里只保留站源标识。
    }
  }

  final py = PySourceService.current;
  if (py != null && py.initialized && py.sources.isNotEmpty) {
    try {
      extras['pySources'] = {
        'active': py.activeSourceId,
        'archive': base64Encode(py.exportZip()),
      };
    } catch (_) {}
  }

  try {
    final export = await repository.exportModules();
    if (export.bytes.isNotEmpty) {
      extras['moduleArchive'] = base64Encode(export.bytes);
    }
  } catch (_) {
    // 一个模块都没装（核心会直接报错），或后端不支持导出。
  }
  return extras;
}

/// 恢复附加段的结果，用来拼恢复后的提示。
class BackupExtrasReport {
  const BackupExtrasReport({
    this.customSources = 0,
    this.scripts = 0,
    this.modules = 0,
    this.failures = const [],
  });

  final int customSources;
  final int scripts;
  final int modules;

  /// 形如 `JS demo.js（缺少 meta）`，直接显示给用户。
  final List<String> failures;

  bool get ok => failures.isEmpty;
}

/// 按备份内容恢复自定义 XBPQ、JS / PY 脚本与模块包。
///
/// 顺序有讲究：自定义源先重建（站源开关在设置里已经恢复好），再装脚本源，
/// 最后装模块——模块的站源标识可能和备份里刚恢复的开关同名，装上就有内容。
Future<BackupExtrasReport> applyBackupExtras(
  AppRepository repository,
  LocalStore store,
  Map<String, dynamic> data, {
  Directory? cache,
}) async {
  final failures = <String>[];
  var customSources = 0;
  var scripts = 0;
  var modules = 0;

  final custom = data['customSources'];
  if (custom is String && custom.trim().isNotEmpty) {
    final wanted = _customSites(custom);
    if (wanted == null) {
      failures.add('自定义XBPQ：备份内容无法解析，本机已有源保持不变');
    } else {
      try {
        if (wanted.isEmpty) {
          // 备份里没有自定义源：清空，别把本机的旧源留在新配置里。
          await repository.resetCustomSources();
        } else {
          // 先导入一次验证内容能解析，再清空重建；坏文件不会把本机源清掉。
          await repository.importCustomSources(custom);
          await repository.resetCustomSources();
          await repository.importCustomSources(custom);
          customSources = wanted.length;
        }
        await store.syncCustomSources(await repository.customSources());
      } catch (failure) {
        failures.add('自定义XBPQ：$failure');
      }
    }
  }

  final js = JsSourceService.current;
  if (data['jsSources'] != null) {
    if (js == null) {
      failures.add('JS 沙箱未启动，JS 脚本没有恢复');
    } else {
      final result = await _restoreArchive(
        'JS',
        data['jsSources'],
        clear: js.clearAll,
        install: (bytes) async {
          final report = await js.importZip(bytes);
          return (
            imported: report.imported.length,
            failed: report.failed,
            error: report.error,
          );
        },
        activate: js.switchSource,
      );
      scripts += result.imported;
      failures.addAll(result.failures);
    }
  }

  final py = PySourceService.current;
  if (data['pySources'] != null) {
    if (py == null) {
      failures.add('PY 沙箱未启动，PY 脚本没有恢复');
    } else {
      final result = await _restoreArchive(
        'PY',
        data['pySources'],
        clear: py.clearAll,
        install: (bytes) async {
          final report = await py.importZip(bytes);
          return (
            imported: report.imported.length,
            failed: report.failed,
            error: report.error,
          );
        },
        activate: py.switchSource,
      );
      scripts += result.imported;
      failures.addAll(result.failures);
    }
  }

  final archive = data['moduleArchive'];
  if (archive is String && archive.isNotEmpty) {
    final result = await _restoreModules(repository, archive, cache: cache);
    modules += result.installed;
    failures.addAll(result.failures);
    if (result.installed > 0) store.sourcesChanged();
    // 全部装好就不必再走旧版「下次启动到仓库补装」那一步。
    if (result.failures.isEmpty) store.clearRestoredModules();
  }

  return BackupExtrasReport(
    customSources: customSources,
    scripts: scripts,
    modules: modules,
    failures: failures,
  );
}

/// 解析备份里的自定义源列表；格式不认识时返回 null（交给调用方按失败处理）。
List<Object?>? _customSites(String content) {
  try {
    final decoded = jsonDecode(content);
    if (decoded is Map && decoded['sites'] is List) {
      return (decoded['sites'] as List).whereType<Map>().toList();
    }
    // 兼容只写一层的 `{name,url}` 行：有没有站点留给核心判断。
    if (decoded is Map && decoded.containsKey('url')) return [decoded];
  } catch (_) {}
  return null;
}

Future<({int imported, List<String> failures})> _restoreArchive(
  String label,
  Object? section, {
  required Future<void> Function() clear,
  required Future<({int imported, List<String> failed, String error})> Function(
    Uint8List bytes,
  )
  install,
  required Future<bool> Function(String id) activate,
}) async {
  if (section is! Map || section['archive'] is! String) {
    return (imported: 0, failures: const <String>[]);
  }
  try {
    final bytes = base64Decode(section['archive'] as String);
    // 先清空：恢复是「替换」，不是往旧脚本上叠加。
    await clear();
    final result = await install(bytes);
    final failures = [
      for (final item in result.failed) '$label $item',
      if (result.imported == 0 && result.error.isNotEmpty)
        '$label：${result.error}',
    ];
    final active = section['active'];
    if (active is String && active.isNotEmpty) {
      try {
        if (!await activate(active)) {
          failures.add('$label 没能启用备份里的站源');
        }
      } catch (failure) {
        failures.add('$label 启用源：$failure');
      }
    }
    return (imported: result.imported, failures: failures);
  } catch (failure) {
    return (imported: 0, failures: ['$label 脚本：$failure']);
  }
}

Future<({int installed, List<String> failures})> _restoreModules(
  AppRepository repository,
  String archive, {
  Directory? cache,
}) async {
  File? file;
  final failures = <String>[];
  var installed = 0;
  try {
    final directory = Directory(
      p.join((cache ?? await getTemporaryDirectory()).path, 'backup-modules'),
    );
    await directory.create(recursive: true);
    file = File(
      p.join(
        directory.path,
        'modules-${DateTime.now().microsecondsSinceEpoch}.zip',
      ),
    );
    await file.writeAsBytes(base64Decode(archive), flush: true);
    // 核心能直接展开「合集 zip」，逐个模块包也认，传一个文件就行。
    final prepared = await repository.prepareModules(files: [file.path]);
    for (final item in prepared) {
      if (!item.ok) {
        failures.add(
          '模块 ${item.displayName}：${item.error.isEmpty ? '无法安装' : item.error}',
        );
        continue;
      }
      try {
        await repository.installModule(item.module!.token);
        installed++;
      } catch (failure) {
        failures.add('模块 ${item.displayName}：$failure');
      }
    }
  } catch (failure) {
    failures.add('模块包：$failure');
  } finally {
    if (file != null) {
      try {
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
  }
  return (installed: installed, failures: failures);
}
