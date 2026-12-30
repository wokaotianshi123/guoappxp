import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../core_bridge.dart';
import '../../js_source/js_source_gateway.dart';
import '../../js_source/js_source_models.dart';
import '../../js_source/js_source_service.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../py_source/py_bridge.dart';
import '../../py_source/py_source_gateway.dart';
import '../../py_source/py_source_models.dart';
import '../../py_source/py_source_service.dart';
import '../../source_hub.dart';
import '../../source_modules.dart';
import '../app_scope.dart';
import '../modules/modules_page.dart';
import '../settings/settings_rows.dart';
import '../settings/source_manager_page.dart';
import '../widgets/focus_ring.dart';
import '../widgets/source_group_header.dart';
import 'hub_widgets.dart';

/// 「已安装」：四类源按当前分组集中展示，逐项支持显示/隐藏、更新检测、
/// 下载导出与卸载，顶部提供「一键恢复默认」。
class InstalledHubTab extends StatefulWidget {
  const InstalledHubTab({
    super.key,
    required this.store,
    this.onOpenGroupManager,
  });
  final LocalStore store;
  final VoidCallback? onOpenGroupManager;

  @override
  State<InstalledHubTab> createState() => _InstalledHubTabState();
}

class _InstalledHubTabState extends State<InstalledHubTab> {
  final Map<String, String> _updates = {};
  List<ModuleIndexEntry> _indexEntries = const [];
  var _busy = false;
  var _checking = false;
  var _checkedAt = '';

  AppRepository get _repository => AppScope.of(context).repository;
  JsSourceService? get _js => JsSourceService.current;
  PySourceService? get _py => PySourceService.current;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadIndex());
  }

  Future<void> _loadIndex() async {
    try {
      final index = await _repository.moduleIndex();
      if (mounted) setState(() => _indexEntries = index.entries);
    } catch (_) {}
  }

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

  List<HubSourceItem> _sources() => collectInstalledSources(
    widget.store,
    builtinModuleIds: {
      'hongguo',
      for (final entry in _indexEntries)
        if (entry.bundled) entry.id,
    },
  );

  /// 一键检查所有已安装源是否有新版（模块查仓库索引，JS/PY 查各自订阅）。
  Future<void> _checkUpdates() async {
    if (_checking) return;
    setState(() {
      _checking = true;
      _updates.clear();
    });
    try {
      await _loadIndex();
      final moduleIndex = latestModuleIndexEntries(_indexEntries);
      final js = _js;
      final py = _py;
      await Future.wait([
        if (js != null) js.checkUpdates(force: true),
        if (py != null) py.checkUpdates(force: true),
      ]);
      final sources = _sources();
      final installedVersions = <String, String>{
        if (sources.any((item) => item.kind == SourceHubKind.module))
          for (final module in await _repository.modules())
            module.id: module.version,
      };
      final next = <String, String>{};
      for (final item in sources) {
        switch (item.kind) {
          case SourceHubKind.module:
            final entry = moduleIndex[item.id];
            final installedVersion = installedVersions[item.id] ?? '';
            if (entry != null &&
                isNewerModuleVersion(entry.version, installedVersion)) {
              next[item.id] = '可更新到 ${entry.version}';
            }
          case SourceHubKind.js:
            final update = js?.updateOf(jsSourceScriptId(item.id));
            if (update != null) next[item.id] = update.label;
          case SourceHubKind.py:
            final update = py?.updateOf(pySourceScriptId(item.id));
            if (update != null) next[item.id] = update.label;
          default:
            break;
        }
      }
      if (!mounted) return;
      setState(() {
        _updates
          ..clear()
          ..addAll(next);
        _checkedAt = '刚刚';
      });
      hubToast(
        context,
        next.isEmpty
            ? '更新检测完成：没有发现新版本'
            : '更新检测完成：${next.length} 个源有新版本',
      );
    } catch (failure) {
      hubToast(context, '更新检测失败：$failure');
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  /// 单个源的更新检测 / 更新。
  Future<void> _checkOne(HubSourceItem item) => _run(() async {
    switch (item.kind) {
      case SourceHubKind.module:
        await _loadIndex();
        final entry = latestModuleIndexEntries(_indexEntries)[item.id];
        if (entry == null) {
          _updates.remove(item.id);
          hubToast(context, '在线仓库里没有这个模块的更新信息');
          return;
        }
        final modules = await _repository.modules();
        final installed = [
          for (final module in modules)
            if (module.id == item.id) module,
        ].firstOrNull;
        if (installed != null &&
            isNewerModuleVersion(entry.version, installed.version)) {
          setState(() => _updates[item.id] = '可更新到 ${entry.version}');
          hubToast(context, '${item.name} 可更新到 ${entry.version}');
        } else {
          _updates.remove(item.id);
          hubToast(context, '${item.name} 已是最新');
        }
      case SourceHubKind.js:
        final service = _js;
        if (service == null) throw StateError('JS 沙箱未启动');
        await service.checkUpdates(force: true);
        final update = service.updateOf(jsSourceScriptId(item.id));
        if (update != null) {
          setState(() => _updates[item.id] = update.label);
          hubToast(context, '${item.name} ${update.label}');
        } else {
          _updates.remove(item.id);
          hubToast(context, '${item.name} 已是最新');
        }
      case SourceHubKind.py:
        final service = _py;
        if (service == null) throw StateError('PY 沙箱未启动');
        await service.checkUpdates(force: true);
        final update = service.updateOf(pySourceScriptId(item.id));
        if (update != null) {
          setState(() => _updates[item.id] = update.label);
          hubToast(context, '${item.name} ${update.label}');
        } else {
          _updates.remove(item.id);
          hubToast(context, '${item.name} 已是最新');
        }
      default:
        await probeSource(_repository, SourceSite.byId(item.id));
        hubToast(context, '${item.name} 已校验');
    }
  });

  Future<void> _applyUpdate(HubSourceItem item) => _run(() async {
    switch (item.kind) {
      case SourceHubKind.module:
        final entry = latestModuleIndexEntries(_indexEntries)[item.id];
        if (entry == null) throw StateError('找不到仓库条目');
        final module = await _repository.prepareModule(
          indexed: entry.id,
          bundled: entry.bundled,
        );
        if (module.version.isNotEmpty &&
            isNewerModuleVersion(entry.version, module.version)) {
          throw AppFailure(
            '仓库目标版本为 ${entry.version}，下载到的安装包却是 ${module.version}，已取消更新',
          );
        }
        await _repository.installModule(module.token);
        widget.store.sourcesChanged();
        final installed = [
          for (final row in await _repository.modules())
            if (row.id == item.id) row,
        ].firstOrNull;
        if (installed == null ||
            isNewerModuleVersion(entry.version, installed.version)) {
          throw AppFailure(
            '安装后版本仍为 ${installed?.version ?? '未知'}，未能更新到 ${entry.version}',
          );
        }
        _updates.remove(item.id);
        hubToast(context, '${item.name} 已更新到 ${installed.version}');
        return;
      case SourceHubKind.js:
        final service = _js;
        if (service == null) throw StateError('JS 沙箱未启动');
        final result = await service.applyUpdate(jsSourceScriptId(item.id));
        if (!result.success) throw AppFailure(result.error);
        JsSourceGateway.instance.refreshSources();
        widget.store.sourcesChanged();
      case SourceHubKind.py:
        final service = _py;
        if (service == null) throw StateError('PY 沙箱未启动');
        final scriptId = pySourceScriptId(item.id);
        final path = service.pathOf(scriptId) ?? '';
        final result = await service.applyUpdate(scriptId);
        if (!result.success) throw AppFailure(result.error);
        if (path.isNotEmpty) await PyBridge.dispose(path);
        PySourceGateway.instance.refreshSources();
        widget.store.sourcesChanged();
      default:
        return;
    }
    _updates.remove(item.id);
    hubToast(context, '${item.name} 已更新');
  });

  /// 下载 / 导出单个源。
  Future<void> _exportOne(HubSourceItem item) => _run(() async {
    final stamp = DateTime.now().toIso8601String().substring(0, 10);
    Uint8List bytes;
    switch (item.kind) {
      case SourceHubKind.module:
        final export = await _repository.exportModules(ids: [item.id]);
        bytes = export.bytes;
      case SourceHubKind.js:
        final service = _js;
        if (service == null) throw StateError('JS 沙箱未启动');
        bytes = service.exportZip(ids: [jsSourceScriptId(item.id)]);
      case SourceHubKind.py:
        final service = _py;
        if (service == null) throw StateError('PY 沙箱未启动');
        bytes = service.exportZip(ids: [pySourceScriptId(item.id)]);
      case SourceHubKind.xbpq:
        final content = await _repository.exportCustomSources();
        bytes = Uint8List.fromList(content.codeUnits);
      case SourceHubKind.subscription:
        throw StateError('订阅源由订阅地址提供，请直接保存订阅链接');
    }
    final fileName = hubExportFileName(item, stamp);
    final saved = await FilePicker.saveFile(
      fileName: fileName,
      bytes: bytes,
      mimeType: fileName.endsWith('.zip')
          ? 'application/zip'
          : 'application/json',
    );
    if (saved != null) hubToast(context, '已导出到 $saved');
  });

  Future<void> _showDetails(HubSourceItem item) => _run(() async {
    final modules = await _repository.modules();
    final module = [
      for (final entry in modules)
        if (entry.id == item.id) entry,
    ].firstOrNull;
    if (module == null) throw StateError('找不到模块信息');
    await showHubModuleDetailsDialog(
      context,
      module: module,
      admin: widget.store.profile.admin,
    );
  });

  Future<void> _uninstallOne(HubSourceItem item) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('卸载 ${item.name}？'),
        content: const Text(
          '该源会从本机移除，追剧、观看记录和已下载视频保留；内置源不会被卸载。',
        ),
        actions: [
          FocusRing(
            radius: 20,
            child: TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('取消'),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('卸载'),
            ),
          ),
        ],
      ),
    );
    if (accepted != true) return;
    await _run(() async {
      await uninstallHubSource(
        item,
        repository: _repository,
        store: widget.store,
        js: _js,
        py: _py,
      );
      _updates.remove(item.id);
      hubToast(context, '${item.name} 已卸载');
    });
  }

  Future<void> _restoreDefaults() async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('一键恢复默认？'),
        content: const Text(
          '将删除所有用户安装的 XBPQ、小果模块、JS / PY 源与 XBPQ 订阅，'
          '恢复为随包内置站源。追剧、观看记录与已下载视频保留。此操作不可撤销，'
          '建议先到「备份与恢复」导出合集 zip。',
        ),
        actions: [
          FocusRing(
            radius: 20,
            child: TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('取消'),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('恢复默认'),
            ),
          ),
        ],
      ),
    );
    if (accepted != true) return;
    await _run(() async {
      final report = await restoreDefaultSources(
        repository: _repository,
        store: widget.store,
        js: _js,
        py: _py,
      );
      _updates.clear();
      hubToast(context, report.ok ? '已恢复默认站源' : report.summary);
    });
  }

  Future<void> _toggle(HubSourceItem item, bool value) => saveSetting(
    context,
    () async {
      await widget.store.setSourceEnabled(item.id, value);
      if (!value && _repository.supportsDownloads) {
        try {
          await _repository.controlDownloads('pauseSource', id: item.id);
        } catch (_) {}
      }
    },
  );

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.store,
      builder: (context, _) {
        final sources = _sources();
        final layout = widget.store.sourceLayout;
        final groups = groupHubSources(sources);
        final summary = Text(
          '共 ${sources.length} 个源 · ${groups.length} 个分组'
          '${_checkedAt.isEmpty ? '' : ' · 更新检测 $_checkedAt'}',
          style: const TextStyle(fontSize: 13),
        );
        final buttonStyle = TextButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          visualDensity: VisualDensity.compact,
          minimumSize: const Size(0, 40),
        );
        final actions = [
          if (widget.onOpenGroupManager != null)
            FocusRing(
              radius: 20,
              child: TextButton.icon(
                style: buttonStyle,
                onPressed: widget.onOpenGroupManager,
                icon: const Icon(Icons.account_tree_outlined, size: 18),
                label: const Text('分组优化'),
              ),
            ),
          FocusRing(
            radius: 20,
            child: TextButton.icon(
              style: buttonStyle,
              onPressed: _checking || _busy || sources.isEmpty
                  ? null
                  : _checkUpdates,
              icon: const Icon(Icons.update_rounded, size: 18),
              label: Text(_checking ? '检测中…' : '检查更新'),
            ),
          ),
          FocusRing(
            radius: 20,
            child: TextButton.icon(
              style: buttonStyle,
              onPressed: _busy ? null : _restoreDefaults,
              icon: const Icon(Icons.restore_rounded, size: 18),
              label: const Text('一键恢复默认'),
            ),
          ),
        ];
        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  if (constraints.maxWidth >= 600) {
                    return Row(
                      children: [
                        Expanded(child: summary),
                        ...actions,
                      ],
                    );
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      summary,
                      Wrap(
                        alignment: WrapAlignment.end,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 2,
                        children: actions,
                      ),
                    ],
                  );
                },
              ),
            ),
            if (_checking) const LinearProgressIndicator(),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(0, 0, 0, 32),
                children: [
                  for (final group in groups) ...[
                    SourceGroupHeader(
                      name: group.name,
                      count: group.items.length,
                      collapsed: layout.isCollapsed(group.key),
                      onToggleCollapsed: () =>
                          saveSetting(context, () async {
                            await widget.store.setSourceGroupCollapsed(
                              group.key,
                              !layout.isCollapsed(group.key),
                            );
                          }),
                    ),
                    if (!layout.isCollapsed(group.key)) ...[
                      SettingsCard(
                        children: [
                          for (final item in group.items)
                            _SourceTile(
                              item: item,
                              update: _updates[item.id] ?? '',
                              onToggle: (value) => _toggle(item, value),
                              onDetails:
                                  item.kind == SourceHubKind.module && !_busy
                                  ? () => _showDetails(item)
                                  : null,
                              onCheck: _busy ? null : () => _checkOne(item),
                              onUpdate: _updates.containsKey(item.id)
                                  ? () => _applyUpdate(item)
                                  : null,
                              onExport: _busy ? null : () => _exportOne(item),
                              onUninstall:
                                  item.builtin ||
                                      item.kind ==
                                          SourceHubKind.subscription ||
                                      _busy
                                  ? null
                                  : () => _uninstallOne(item),
                            ),
                        ],
                      ),
                      const SizedBox(height: 12),
                    ],
                  ],
                  if (sources.isEmpty)
                    const Padding(
                      padding: EdgeInsets.all(24),
                      child: Center(child: Text('还没有已安装的源')),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _SourceTile extends StatelessWidget {
  const _SourceTile({
    required this.item,
    required this.update,
    required this.onToggle,
    this.onDetails,
    required this.onCheck,
    required this.onUpdate,
    required this.onExport,
    required this.onUninstall,
  });

  final HubSourceItem item;
  final String update;
  final ValueChanged<bool> onToggle;
  final VoidCallback? onDetails;
  final VoidCallback? onCheck;
  final VoidCallback? onUpdate;
  final VoidCallback? onExport;
  final VoidCallback? onUninstall;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ListTile(
      minTileHeight: 76,
      contentPadding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
      leading: CircleAvatar(
        backgroundColor: colors.secondaryContainer,
        child: Icon(item.kind.icon, size: 20, color: colors.onSecondaryContainer),
      ),
      title: Row(
        spacing: 8,
        children: [
          Expanded(
            child: Text(
              item.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (item.builtin)
            Text('内置', style: TextStyle(fontSize: 11, color: colors.primary)),
        ],
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 4,
        children: [
          Text(
            [
              item.kind.label,
              if (update.isNotEmpty) update,
              if (item.detail.isNotEmpty) item.detail,
            ].join(' · '),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
          ),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              if (onDetails != null)
                _ActionButton(label: '详情', onPressed: onDetails),
              _ActionButton(label: '更新检测', onPressed: onCheck),
              if (onUpdate != null)
                _ActionButton(
                  label: '更新',
                  filled: true,
                  onPressed: onUpdate,
                ),
              _ActionButton(label: '下载导出', onPressed: onExport),
              if (onUninstall != null)
                _ActionButton(
                  label: '卸载',
                  destructive: true,
                  onPressed: onUninstall,
                ),
            ],
          ),
        ],
      ),
      trailing: Switch(
        value: item.enabled,
        onChanged: onToggle,
      ),
    );
  }
}

class _ActionButton extends StatelessWidget {
  const _ActionButton({
    required this.label,
    required this.onPressed,
    this.filled = false,
    this.destructive = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool filled;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final style = filled
        ? FilledButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            textStyle: const TextStyle(fontSize: 12),
          )
        : TextButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            textStyle: const TextStyle(fontSize: 12),
            foregroundColor: destructive ? colors.error : null,
          );
    return FocusRing(
      radius: 999,
      child: filled
          ? FilledButton(onPressed: onPressed, style: style, child: Text(label))
          : TextButton(onPressed: onPressed, style: style, child: Text(label)),
    );
  }
}
