import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../core_bridge.dart';
import '../../js_source/js_source_gateway.dart';
import '../../js_source/js_source_models.dart';
import '../../js_source/js_source_service.dart';
import '../../local_store.dart';
import '../../py_source/py_source_gateway.dart';
import '../../py_source/py_source_models.dart';
import '../../py_source/py_source_service.dart';
import '../../source_hub.dart';
import '../app_scope.dart';
import '../settings/settings_rows.dart';
import '../widgets/focus_ring.dart';
import '../widgets/group_card.dart';
import 'hub_widgets.dart';

/// 「备份与恢复」：勾选已安装的四类源导出为合集 zip，导入合集 zip 恢复。
class BackupHubTab extends StatefulWidget {
  const BackupHubTab({super.key, required this.store});
  final LocalStore store;

  @override
  State<BackupHubTab> createState() => _BackupHubTabState();
}

class _BackupHubTabState extends State<BackupHubTab> {
  Set<String> _selected = const {};
  var _busy = false;

  AppRepository get _repository => AppScope.of(context).repository;
  JsSourceService? get _js => JsSourceService.current;
  PySourceService? get _py => PySourceService.current;

  List<HubSourceItem> _sources() => collectInstalledSources(widget.store);

  Future<void> _run(Future<void> Function() work) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await work();
    } catch (failure) {
      hubToast(context, '$failure');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickSources() async {
    final items = _sources();
    if (items.isEmpty) {
      hubToast(context, '还没有可导出的源');
      return;
    }
    final picked = await pickHubSourceIds(
      context,
      title: '选择要备份的源',
      items: [
        for (final item in items)
          (id: item.id, name: item.name, group: '${item.kind.label} · ${item.groupName}'),
      ],
      initial: _selected,
    );
    if (picked != null && mounted) setState(() => _selected = picked);
  }

  Future<void> _export() => _run(() async {
    final sources = _sources();
    final selected = _selected.isEmpty
        ? sources
        : [for (final item in sources) if (_selected.contains(item.id)) item];
    if (selected.isEmpty) throw StateError('请先勾选要导出的源');
    final moduleIds = <String>[];
    final jsIds = <String>[];
    final pyIds = <String>[];
    var includeXbpq = false;
    for (final item in selected) {
      switch (item.kind) {
        case SourceHubKind.module:
          moduleIds.add(item.id);
        case SourceHubKind.js:
          jsIds.add(jsSourceScriptId(item.id));
        case SourceHubKind.py:
          pyIds.add(pySourceScriptId(item.id));
        case SourceHubKind.xbpq:
          includeXbpq = true;
        case SourceHubKind.subscription:
          break;
      }
    }
    final bytes = await buildSourceCollection(
      repository: _repository,
      js: _js,
      py: _py,
      includeXbpq: includeXbpq,
      moduleIds: moduleIds,
      jsIds: jsIds,
      pyIds: pyIds,
    );
    final stamp = DateTime.now().toIso8601String().substring(0, 10);
    final saved = await FilePicker.saveFile(
      fileName: 'guoapp-sources-$stamp.zip',
      bytes: bytes,
      mimeType: 'application/zip',
    );
    if (saved != null) hubToast(context, '已导出 ${selected.length} 个源到 $saved');
  });

  Future<void> _restore() => _run(() async {
    final picked = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['zip'],
      dialogTitle: '选择源合集 zip',
    );
    if (picked.isEmpty) return;
    final file = picked.first;
    final Uint8List bytes;
    if (file.path != null) {
      bytes = await File(file.path!).readAsBytes();
    } else {
      final size = await file.length() ?? 0;
      if (size > 128 * 1024 * 1024) throw StateError('合集包过大');
      bytes = Uint8List.fromList(await file.readAsBytes());
    }
    final report = await importSourceCollection(
      bytes,
      repository: _repository,
      store: widget.store,
      js: _js,
      py: _py,
    );
    JsSourceGateway.instance.refreshSources();
    PySourceGateway.instance.refreshSources();
    widget.store.sourcesChanged();
    hubToast(context, report.summary);
  });

  @override
  Widget build(BuildContext context) {
    final sources = _sources();
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        const Text(
          '导出选定的 XBPQ、小果模块、JS / PY 源，打包成一个合集 zip；'
          '恢复时导入这个合集 zip，即可按类型自动重新安装。',
          style: TextStyle(fontSize: 13),
        ),
        const SizedBox(height: 12),
        SettingsCard(
          children: [
            SettingsTile(
              title: '选择要备份的源',
              subtitle: _selected.isEmpty
                  ? '未勾选时导出全部（共 ${sources.length} 个）'
                  : '已勾选 ${_selected.length} 个',
              trailing: TextButton(
                onPressed: _busy ? null : _pickSources,
                child: const Text('勾选'),
              ),
            ),
            SettingsTile(
              icon: Icons.archive_outlined,
              title: '导出合集 zip',
              subtitle: '包含所选模块包、JS / PY 脚本与自定义 XBPQ 配置',
              onTap: _busy ? null : _export,
            ),
          ],
        ),
        const SizedBox(height: 12),
        SettingsCard(
          children: [
            SettingsTile(
              icon: Icons.restore_from_trash_outlined,
              title: '导入合集 zip 恢复',
              subtitle: '按 module/、js/、py/、xbpq/ 目录自动分派安装',
              onTap: _busy ? null : _restore,
            ),
          ],
        ),
        if (_busy)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Center(child: LinearProgressIndicator()),
          ),
      ],
    );
  }
}
