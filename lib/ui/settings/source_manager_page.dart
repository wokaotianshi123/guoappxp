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
import '../../source_management.dart';
import '../app_scope.dart';
import '../widgets/bar_button.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/source_group_header.dart';
import 'custom_sources_view.dart';
import 'settings_rows.dart';

/// 分组优化：把模块源、自定义XBPQ、JS / PY 沙箱源放在一张列表里，
/// 支持自定义分组、按组折叠、整组显示 / 隐藏，以及逐个校验和调试。
///
/// 这里不搬运各来源的安装 / 编辑逻辑：自定义源仍然去「自定义XBPQ」编辑，
/// 模块仍然去「自定义模块」更新卸载；这一页负责分组整理、体检，并把校验
/// 失败的源收进「已失效」分组里批量卸载。
class SourceManagerPage extends StatefulWidget {
  const SourceManagerPage({
    super.key,
    required this.store,
    this.embedded = false,
  });
  final LocalStore store;

  /// 作为「源管理」内的页签嵌入时隐藏自身的 AppBar，避免双层标题栏。
  final bool embedded;

  @override
  State<SourceManagerPage> createState() => _SourceManagerPageState();
}

/// 单个站源的校验结果。只保存在本页内存里：站源能否访问会随网络、域名、
/// 上游站点变化，昨天的结果拿来给今天的源贴「无效」标签反而会误导。
class SourceCheckResult {
  const SourceCheckResult({
    required this.ok,
    this.items = 0,
    this.elapsed = 0,
    this.error = '',
  });
  final bool ok;
  final int items;
  final int elapsed;
  final String error;
}

/// 拉一次目录，作为站源的可用性探针。
Future<SourceCheckResult> probeSource(
  AppRepository repository,
  SourceSite site,
) async {
  final watch = Stopwatch()..start();
  try {
    final page = await repository
        .probeSource(site.id)
        .timeout(const Duration(seconds: 25));
    watch.stop();
    return SourceCheckResult(
      ok: true,
      items: page.items.length,
      elapsed: watch.elapsedMilliseconds,
    );
  } catch (error) {
    watch.stop();
    final text = '$error'.trim();
    return SourceCheckResult(
      ok: false,
      elapsed: watch.elapsedMilliseconds,
      error: text.isEmpty ? '未知错误' : text,
    );
  }
}

class _SourceManagerPageState extends State<SourceManagerPage> {
  final Map<String, SourceCheckResult> _checks = {};
  DateTime? _checkedAt;
  bool _checking = false;
  bool _invalidCollapsed = false;
  int _checkedCount = 0;
  int _checkTotal = 0;

  LocalStore get _store => widget.store;
  AppRepository get _repository => AppScope.of(context).repository;

  /// 站源开关与分组配置由管理员维护；普通用户仍可查看和做校验。
  bool get _editable => !_store.locked && _store.profile.admin;

  List<SourceSite> _sources(LocalStore store) => [
    for (final site in store.permittedSources)
      if (site.id.isNotEmpty) site,
  ];

  Future<void> _saveLayout(SourceLayout layout) =>
      saveSetting(context, () => _store.saveSourceLayout(layout));

  Future<void> _setCollapsed(String key, bool value) =>
      saveSetting(context, () => _store.setSourceGroupCollapsed(key, value));

  Future<void> _toggleSource(SourceSite site, bool value) =>
      saveSetting(context, () async {
        await _store.setSourceEnabled(site.id, value);
        if (!value) await _pauseDownloads([site.id]);
      });

  Future<void> _toggleGroup(ManagedSourceGroup group, bool value) =>
      saveSetting(context, () async {
        await _store.setSourcesEnabled([
          for (final site in group.sources) site.id,
        ], value);
        if (!value) {
          await _pauseDownloads([for (final site in group.sources) site.id]);
        }
      });

  /// 关掉模块源时把正在下载的集暂停，和「自定义模块」里的单个开关一致。
  Future<void> _pauseDownloads(Iterable<String> ids) async {
    final repository = _repository;
    if (!repository.supportsDownloads) return;
    for (final id in ids) {
      if (!SourceSite.isModule(id)) continue;
      try {
        await repository.controlDownloads('pauseSource', id: id);
      } catch (_) {
        // 下载服务不可用时不影响站源开关本身。
      }
    }
  }

  Future<void> _checkAll() async {
    if (_checking) return;
    final sources = _sources(_store);
    if (sources.isEmpty) return;
    setState(() {
      _checking = true;
      _checkedCount = 0;
      _checkTotal = sources.length;
      _checks.clear();
    });
    const batchSize = 3;
    final results = <String, SourceCheckResult>{};
    try {
      for (var start = 0; start < sources.length; start += batchSize) {
        final end = start + batchSize < sources.length
            ? start + batchSize
            : sources.length;
        final batch = sources.sublist(start, end);
        final done = await Future.wait([
          for (final site in batch) probeSource(_repository, site),
        ]);
        for (var index = 0; index < batch.length; index++) {
          results[batch[index].id] = done[index];
        }
        if (!mounted) return;
        setState(() {
          _checks
            ..clear()
            ..addAll(results);
          _checkedCount = end;
        });
      }
      if (!mounted) return;
      setState(() {
        _checking = false;
        _checkedAt = DateTime.now();
      });
      final failed = results.values.where((result) => !result.ok).length;
      _show(
        failed == 0
            ? '校验完成：${results.length} 个站源全部正常'
            : '校验完成：${results.length} 个站源中 $failed 个无法访问',
      );
    } catch (error) {
      if (!mounted) return;
      setState(() => _checking = false);
      _show('$error');
    }
  }

  void _show(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _debug(SourceSite site) async {
    final layout = _store.sourceLayout;
    final action = await showDialog<_DebugAction>(
      context: context,
      builder: (_) => _SourceDebugDialog(
        repository: _repository,
        site: site,
        group: layout.nameOf(layout.keyOf(site)),
        enabled: _store.sourceEnabled(site.id),
        editable: _editable,
        check: _checks[site.id],
        canEditCustom: SourceSite.isCustomId(site.id),
        onChecked: (result) {
          if (mounted) setState(() => _checks[site.id] = result);
        },
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case _DebugAction.assign:
        await _assignGroup(site);
      case _DebugAction.editCustom:
        await _editCustom(site);
    }
  }

  Future<void> _editCustom(SourceSite site) async {
    CustomSourceSite? existing;
    for (final source in _store.customSources) {
      if (source.id == site.id) existing = source;
    }
    if (existing == null) {
      _show('找不到这个自定义源，可能已被删除；请到「自定义XBPQ」刷新后重试');
      return;
    }
    final changed = await editCustomSource(
      context,
      repository: _repository,
      store: _store,
      existing: existing,
    );
    if (changed != true || !mounted) return;
    try {
      await _store.syncCustomSources(await _repository.customSources());
      _show('${site.name} 已保存');
    } catch (error) {
      _show('$error');
    }
  }

  Future<void> _assignGroup(SourceSite site) async {
    final layout = _store.sourceLayout;
    final groups = layout.groups(_sources(_store), includeEmpty: true);
    final current = layout.keyOf(site);
    final choice = await showDialog<_GroupChoice>(
      context: context,
      builder: (_) => _GroupPickerDialog(
        groups: groups,
        current: current,
        defaultKey: site.classKey,
        defaultName: SourceClass.labelOf(site.classKey),
      ),
    );
    if (!mounted || choice == null) return;
    if (choice.create) {
      final name = await _promptGroupName(title: '新建分组', label: '分组名称');
      if (!mounted || name == null || name.isEmpty) return;
      final key = 'group:${DateTime.now().microsecondsSinceEpoch}';
      await _saveLayout(
        layout.withName(key, name).withAssignment(site.id, key),
      );
      return;
    }
    if (choice.key == null) {
      await _saveLayout(layout.withoutAssignment(site.id));
      return;
    }
    await _saveLayout(layout.withAssignment(site.id, choice.key!));
  }

  Future<String?> _promptGroupName({
    String title = '重命名分组',
    String initial = '',
    bool allowReset = false,
    String label = '分组名称',
  }) => showDialog<String>(
    context: context,
    builder: (_) => _GroupNameDialog(
      title: title,
      initial: initial,
      allowReset: allowReset,
      label: label,
    ),
  );

  Future<void> _manageGroups(List<ManagedSourceGroup> groups) async {
    final result = await showDialog<_GroupManageResult>(
      context: context,
      builder: (_) => _ManageGroupsDialog(
        layout: _store.sourceLayout,
        groups: groups,
        visible: {
          for (final group in groups)
            group.key: group.sources.every(
              (site) => _store.sourceEnabled(site.id),
            ),
        },
      ),
    );
    if (!mounted || result == null) return;
    await _saveLayout(result.layout);
    for (final group in groups) {
      final value = result.visible[group.key];
      final current = group.sources.every(
        (site) => _store.sourceEnabled(site.id),
      );
      if (value == null || value == current) continue;
      await _toggleGroup(group, value);
    }
  }

  Future<void> _moveInvalidToExpired(List<SourceSite> sources) async {
    if (!_editable || sources.isEmpty) return;
    var layout = _store.sourceLayout;
    final expiredName = SourceClass.labelOf(SourceClass.expired);
    final groups = layout.groups(_sources(_store), includeEmpty: true);
    // 用户可能已经用「新建分组」建过同名分组；有就并进去，不再造一个同名的。
    var target = SourceClass.expired;
    if (!groups.any((group) => group.key == SourceClass.expired)) {
      for (final group in groups) {
        if (group.name == expiredName) {
          target = group.key;
          break;
        }
      }
    }
    for (final site in sources) {
      layout = layout.withAssignment(site.id, target);
    }
    // 移过去以后顺手展开，用户马上能看到并继续批量卸载。
    layout = layout.withCollapsed(target, false);
    await _saveLayout(layout);
    _show('已移入「${layout.nameOf(target)}」分组：${sources.length} 个站源');
  }

  Future<void> _batchUninstall(ManagedSourceGroup group) async {
    if (!_editable || group.sources.isEmpty) return;
    final picked = await showDialog<Set<String>>(
      context: context,
      builder: (_) => _UninstallSourcePickerDialog(sources: group.sources),
    );
    if (!mounted || picked == null || picked.isEmpty) return;
    final selected = [
      for (final site in group.sources)
        if (picked.contains(site.id)) site,
    ];
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('确认卸载 ${selected.length} 个站源？'),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('将卸载：${selected.map((site) => site.name).join('、')}'),
                const SizedBox(height: 12),
                const Text(
                  '模块 / XBPQ / JS / PY 源会从本机移除，观看记录仍保留；'
                  '内置站源不会被自动卸载；订阅源只有全部勾选时才会清空整条订阅。',
                  style: TextStyle(fontSize: 12),
                ),
              ],
            ),
          ),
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
    if (!mounted || confirmed != true) return;
    await _uninstallSources(selected);
  }

  Future<void> _uninstallSources(List<SourceSite> sources) async {
    final removed = <String>[];
    final removedIds = <String>{};
    final failures = <String>[];
    var customRemoved = false;
    var subscriptionToClear = false;
    final allSubscriptions = {
      for (final site in _sources(_store))
        if (isSubscriptionId(site.id)) site.id,
    };
    final selectedSubscriptions = {
      for (final site in sources)
        if (isSubscriptionId(site.id)) site.id,
    };
    final clearSubscriptions =
        selectedSubscriptions.isNotEmpty &&
        selectedSubscriptions.length == allSubscriptions.length &&
        allSubscriptions.containsAll(selectedSubscriptions);
    for (final site in sources) {
      try {
        if (SourceSite.isModule(site.id)) {
          if (_repository.supportsDownloads) {
            try {
              await _repository.controlDownloads('pauseSource', id: site.id);
            } catch (_) {
              // 下载服务不可用不影响卸载。
            }
          }
          final result = await _repository.uninstallModules([site.id]);
          if (result.removed.contains(site.id)) {
            _store.sourcesChanged();
            removed.add(site.name);
            removedIds.add(site.id);
          } else {
            failures.add('${site.name}：${result.failures.join('；')}');
          }
        } else if (SourceSite.isCustomId(site.id)) {
          await _repository.removeCustomSource(site.id);
          removed.add(site.name);
          removedIds.add(site.id);
          customRemoved = true;
        } else if (SourceSite.isJsId(site.id)) {
          final service =
              JsSourceService.current ?? JsSourceGateway.instance.service;
          final meta = service.sourceById(jsSourceScriptId(site.id));
          if (meta == null) throw StateError('找不到脚本源');
          await service.removeSource(meta.id);
          JsSourceGateway.instance.refreshSources();
          _store.sourcesChanged();
          removed.add(site.name);
          removedIds.add(site.id);
        } else if (SourceSite.isPyId(site.id)) {
          final service =
              PySourceService.current ?? PySourceGateway.instance.service;
          final meta = service.sourceById(pySourceScriptId(site.id));
          if (meta == null) throw StateError('找不到脚本源');
          final path = service.pathOf(meta.id) ?? '';
          await service.removeSource(meta.id);
          if (path.isNotEmpty) await PyBridge.dispose(path);
          PySourceGateway.instance.refreshSources();
          _store.sourcesChanged();
          removed.add(site.name);
          removedIds.add(site.id);
        } else if (isSubscriptionId(site.id)) {
          if (clearSubscriptions) {
            subscriptionToClear = true;
          } else {
            failures.add('${site.name}：订阅源需全部勾选后统一卸载');
          }
        } else {
          failures.add('${site.name}：内置站源不支持卸载');
        }
      } catch (error) {
        failures.add('${site.name}：$error');
      }
    }
    if (customRemoved) {
      try {
        await _store.syncCustomSources(await _repository.customSources());
      } catch (error) {
        failures.add('自定义源已删除，但本机列表刷新失败：$error');
      }
    }
    if (subscriptionToClear) {
      try {
        await _repository.tvboxClear();
        _store.sourcesChanged();
        for (final site in sources) {
          if (!isSubscriptionId(site.id)) continue;
          removed.add(site.name);
          removedIds.add(site.id);
        }
      } catch (error) {
        failures.add('订阅源卸载失败：$error');
      }
    }
    if (removedIds.isNotEmpty && mounted) {
      // 站源已经不在本机了，顺手清掉它的分组归属，避免以后重装同名源
      // 一开始就落进「已失效」。
      var layout = _store.sourceLayout;
      for (final id in removedIds) {
        layout = layout.withoutAssignment(id);
      }
      await _saveLayout(layout);
      if (mounted) {
        setState(() {
          for (final id in removedIds) {
            _checks.remove(id);
          }
        });
      }
    }
    if (!mounted) return;
    final lines = [
      if (removed.isNotEmpty) '已卸载：${removed.join('、')}',
      if (failures.isNotEmpty) '未卸载：${failures.join('；')}',
    ];
    _show(lines.isEmpty ? '没有可卸载的站源' : lines.join('\n'));
  }

  String get _summary {
    final sources = _sources(_store);
    final layout = _store.sourceLayout;
    final groups = layout.groups(sources, includeEmpty: true).length;
    final checked = _checkedAt == null
        ? ''
        : ' · 上次校验 ${_formatTime(_checkedAt!)}';
    return '共 ${sources.length} 个站源，$groups 个分组$checked';
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _store,
    builder: (context, _) {
      final sources = _sources(_store);
      final layout = _store.sourceLayout;
      final groups = layout.groups(sources, includeEmpty: true);
      final invalid = [
        for (final site in sources)
          if (_checks[site.id]?.ok == false &&
              layout.keyOf(site) != SourceClass.expired)
            site,
      ];
      return Scaffold(
        appBar: widget.embedded
            ? null
            : AppBar(
                title: const Text('分组优化'),
                actions: [
                  BarButton(
                    icon: Icons.fact_check_outlined,
                    tooltip: _checking ? '正在校验站源' : '校验站源',
                    onPressed: _checking || sources.isEmpty ? null : _checkAll,
                  ),
                  BarButton(
                    icon: Icons.account_tree_outlined,
                    tooltip: '分组管理',
                    onPressed: _editable ? () => _manageGroups(groups) : null,
                  ),
                  const SizedBox(width: 8),
                ],
              ),
        body: Column(
          children: [
            if (_checking)
              LinearProgressIndicator(
                value: _checkTotal == 0 ? null : _checkedCount / _checkTotal,
              ),
            Expanded(child: _body(sources, layout, groups, invalid)),
          ],
        ),
      );
    },
  );

  Widget _body(
    List<SourceSite> sources,
    SourceLayout layout,
    List<ManagedSourceGroup> groups,
    List<SourceSite> invalid,
  ) => ListView(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
    children: [
      _Note(_summary),
      if (_checking)
        _Note('正在校验：$_checkedCount / $_checkTotal，失败的站源会先列在「无效站源」，可一键移入「已失效」。'),
      if (_store.locked)
        _Note('本地用户配置读取失败，暂时不能调整站源。')
      else if (!_editable)
        _Note('站源分组和开关由管理员设置；折叠和校验所有人都能用。'),
      if (sources.isEmpty) _Note('还没有可管理的站源。'),
      if (widget.embedded) ...[
        const SizedBox(height: 6),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            spacing: 8,
            children: [
              FilledButton.tonalIcon(
                onPressed: _checking || sources.isEmpty ? null : _checkAll,
                icon: const Icon(Icons.fact_check_outlined, size: 18),
                label: Text(_checking ? '正在校验' : '校验站源'),
              ),
              FilledButton.tonalIcon(
                onPressed: _editable ? () => _manageGroups(groups) : null,
                icon: const Icon(Icons.account_tree_outlined, size: 18),
                label: const Text('分组管理'),
              ),
            ],
          ),
        ),
      ],
      const SizedBox(height: 10),
      if (invalid.isNotEmpty) ...[
        SourceGroupHeader(
          name: '无效站源',
          count: invalid.length,
          collapsed: _invalidCollapsed,
          detail: '上次校验无法访问，点开可逐个调试',
          onToggleCollapsed: () =>
              setState(() => _invalidCollapsed = !_invalidCollapsed),
        ),
        if (!_invalidCollapsed)
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_editable)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: FilledButton.tonalIcon(
                      onPressed: () => _moveInvalidToExpired(invalid),
                      icon: const Icon(Icons.move_to_inbox_outlined),
                      label: const Text('一键移动到失效源'),
                    ),
                  ),
                ),
              SettingsCard(
                children: [for (final site in invalid) _sourceTile(site)],
              ),
            ],
          ),
        const SizedBox(height: 14),
      ],
      for (final group in groups) ...[
        _groupHeader(group, layout),
        if (!layout.isCollapsed(group.key)) ...[
          if (_editable &&
              (group.key == SourceClass.expired ||
                  group.name == SourceClass.labelOf(SourceClass.expired)))
            Padding(
              padding: const EdgeInsets.only(left: 4, right: 4, bottom: 8),
              child: Row(
                spacing: 10,
                children: [
                  Expanded(
                    child: Text(
                      '勾选后可以批量卸载这里的失效源',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: group.sources.isEmpty
                        ? null
                        : () => _batchUninstall(group),
                    icon: const Icon(Icons.delete_sweep_outlined),
                    label: const Text('批量卸载'),
                  ),
                ],
              ),
            ),
          SettingsCard(
            children: [for (final site in group.sources) _sourceTile(site)],
          ),
        ],
        const SizedBox(height: 14),
      ],
    ],
  );

  Widget _groupHeader(ManagedSourceGroup group, SourceLayout layout) {
    final enabled = group.sources.where(
      (site) => _store.sourceEnabled(site.id),
    );
    final hidden = group.sources.length - enabled.length;
    return SourceGroupHeader(
      name: group.name,
      count: group.sources.length,
      collapsed: layout.isCollapsed(group.key),
      detail: hidden == 0
          ? ''
          : hidden == group.sources.length
          ? '整组已隐藏'
          : '$hidden 个已隐藏',
      value: enabled.length == group.sources.length,
      onToggle: _editable ? (value) => _toggleGroup(group, value) : null,
      onToggleCollapsed: _store.locked
          ? null
          : () => _setCollapsed(group.key, !layout.isCollapsed(group.key)),
    );
  }

  Widget _sourceTile(SourceSite site) {
    final colors = Theme.of(context).colorScheme;
    final enabled = _store.sourceEnabled(site.id);
    final check = _checks[site.id];
    final detail = [
      _kindLabel(site),
      site.id,
      if (check != null)
        check.ok
            ? '校验通过 · ${check.items} 条 · ${check.elapsed} ms'
            : '校验失败 · ${check.error}',
    ].join(' · ');
    return TileFocus(
      builder: (focusNode) => ListTile(
        focusNode: focusNode,
        minTileHeight: 72,
        contentPadding: const EdgeInsets.fromLTRB(16, 4, 12, 4),
        title: Row(
          spacing: 8,
          children: [
            Flexible(
              child: Text(
                site.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (check?.ok == false)
              _Badge(
                '无效',
                background: colors.errorContainer,
                foreground: colors.onErrorContainer,
              ),
            if (check != null && check.ok && check.items == 0)
              _Badge(
                '空目录',
                background: colors.secondaryContainer,
                foreground: colors.onSecondaryContainer,
              ),
          ],
        ),
        subtitle: Text(
          detail,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: check?.ok == false
              ? TextStyle(color: colors.error, fontSize: 12)
              : TextStyle(
                  color: colors.onSurfaceVariant,
                  fontSize: 12,
                  height: 1.35,
                ),
        ),
        trailing: ExcludeFocus(
          child: Switch(
            value: enabled,
            onChanged: _editable ? (value) => _toggleSource(site, value) : null,
          ),
        ),
        onTap: () => _debug(site),
      ),
    );
  }
}

String _kindLabel(SourceSite site) {
  if (site.module) return '模块源';
  if (SourceSite.isCustomId(site.id)) return '自定义XBPQ';
  if (SourceSite.isJsId(site.id)) return 'JS 沙箱';
  if (SourceSite.isPyId(site.id)) return 'PY 沙箱';
  return '内置源';
}

String _formatTime(DateTime time) {
  String two(int value) => value.toString().padLeft(2, '0');
  return '${time.year}-${two(time.month)}-${two(time.day)} '
      '${two(time.hour)}:${two(time.minute)}';
}

class _Note extends StatelessWidget {
  const _Note(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 6, 4, 0),
    child: Text(
      text,
      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
        height: 1.5,
      ),
    ),
  );
}

class _Badge extends StatelessWidget {
  const _Badge(this.text, {required this.background, required this.foreground});
  final String text;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: background,
      borderRadius: BorderRadius.circular(6),
    ),
    child: Text(
      text,
      style: Theme.of(context).textTheme.labelSmall?.copyWith(
        color: foreground,
        fontWeight: FontWeight.w600,
      ),
    ),
  );
}

/// 站源详情里可以发起的两个跳转；详情只负责调试，不直接改安装 / 编辑状态。
enum _DebugAction { assign, editCustom }

class _SourceDebugDialog extends StatefulWidget {
  const _SourceDebugDialog({
    required this.repository,
    required this.site,
    required this.group,
    required this.enabled,
    required this.editable,
    required this.check,
    required this.canEditCustom,
    required this.onChecked,
  });
  final AppRepository repository;
  final SourceSite site;
  final String group;
  final bool enabled;
  final bool editable;
  final SourceCheckResult? check;
  final bool canEditCustom;
  final ValueChanged<SourceCheckResult> onChecked;

  @override
  State<_SourceDebugDialog> createState() => _SourceDebugDialogState();
}

class _SourceDebugDialogState extends State<_SourceDebugDialog> {
  SourceCheckResult? _result;
  bool _running = false;

  @override
  void initState() {
    super.initState();
    _result = widget.check;
  }

  Future<void> _probe() async {
    if (_running) return;
    setState(() {
      _running = true;
      _result = null;
    });
    final result = await probeSource(widget.repository, widget.site);
    if (!mounted) return;
    setState(() {
      _running = false;
      _result = result;
    });
    widget.onChecked(result);
  }

  String get _resultText {
    final result = _result;
    if (result == null) return '还没有校验结果';
    if (!result.ok) {
      return '失败：${result.error}（${result.elapsed} ms）';
    }
    return '成功：${result.items} 条，耗时 ${result.elapsed} ms'
        '${result.items == 0 ? '；目录为空，站点可能改版或暂时无内容' : ''}';
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    final site = widget.site;
    final failed = _result?.ok == false;
    Widget row(String label, String value) => Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 10,
        children: [
          SizedBox(
            width: 64,
            child: Text(
              label,
              style: text.labelLarge?.copyWith(color: colors.onSurfaceVariant),
            ),
          ),
          Expanded(child: Text(value)),
        ],
      ),
    );
    return AlertDialog(
      title: Text(site.name),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (site.description.isNotEmpty)
                Text(
                  site.description,
                  style: text.bodyMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              row('标识', site.id),
              row('来源', _kindLabel(site)),
              row('分组', widget.group),
              row('状态', widget.enabled ? '已显示' : '已隐藏'),
              row('校验', _running ? '正在拉取目录…' : _resultText),
              if (failed)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    '可以直接点「编辑该源」修改站点地址或爬虫规则；'
                    '模块源可以到「自定义模块」更新版本。',
                    style: text.bodySmall?.copyWith(color: colors.error),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        if (widget.editable)
          FocusRing(
            radius: 20,
            child: TextButton(
              onPressed: _running
                  ? null
                  : () => Navigator.pop(context, _DebugAction.assign),
              child: const Text('修改分组'),
            ),
          ),
        if (widget.canEditCustom)
          FocusRing(
            radius: 20,
            child: TextButton(
              onPressed: () => Navigator.pop(context, _DebugAction.editCustom),
              child: const Text('编辑该源'),
            ),
          ),
        FocusRing(
          radius: 20,
          child: FilledButton.tonal(
            onPressed: _running ? null : _probe,
            child: Text(_running ? '校验中…' : '测试拉取'),
          ),
        ),
        FocusRing(
          radius: 20,
          child: TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ),
      ],
    );
  }
}

/// 「已失效」分组里的批量卸载选择框：先勾选要卸载的站源，再进确认步骤。
class _UninstallSourcePickerDialog extends StatefulWidget {
  const _UninstallSourcePickerDialog({required this.sources});
  final List<SourceSite> sources;

  @override
  State<_UninstallSourcePickerDialog> createState() =>
      _UninstallSourcePickerDialogState();
}

class _UninstallSourcePickerDialogState
    extends State<_UninstallSourcePickerDialog> {
  final Set<String> _selected = {};

  bool get _allSelected =>
      widget.sources.isNotEmpty &&
      widget.sources.every((site) => _selected.contains(site.id));

  bool get _someSelected => _selected.isNotEmpty && !_allSelected;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('批量卸载已失效源'),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '勾选要卸载的站源；内置站源不支持卸载，订阅源需要全选后清空整条订阅。',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 380),
              child: SingleChildScrollView(
                child: Column(
                  children: [
                    CheckboxListTile(
                      value: _allSelected
                          ? true
                          : _someSelected
                          ? null
                          : false,
                      tristate: true,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: Text('全选（${widget.sources.length}）'),
                      onChanged: (_) => setState(() {
                        if (_allSelected) {
                          _selected.clear();
                        } else {
                          _selected.addAll(
                            widget.sources.map((site) => site.id),
                          );
                        }
                      }),
                    ),
                    for (final site in widget.sources)
                      CheckboxListTile(
                        value: _selected.contains(site.id),
                        controlAffinity: ListTileControlAffinity.leading,
                        title: Text(
                          site.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          _kindLabel(site),
                          style: TextStyle(
                            fontSize: 12,
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                        onChanged: (value) => setState(() {
                          if (value == true) {
                            _selected.add(site.id);
                          } else {
                            _selected.remove(site.id);
                          }
                        }),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        FocusRing(
          radius: 20,
          child: TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
        ),
        FocusRing(
          radius: 20,
          child: FilledButton(
            onPressed: _selected.isEmpty
                ? null
                : () => Navigator.pop(context, Set<String>.of(_selected)),
            child: const Text('卸载所选'),
          ),
        ),
      ],
    );
  }
}

/// 目标分组选择结果：[create] 为新建，[key] 为 null 且不是新建表示恢复默认。
class _GroupChoice {
  const _GroupChoice.fallback() : key = null, create = false;
  const _GroupChoice.existing(this.key) : create = false;
  const _GroupChoice.create() : key = null, create = true;
  final String? key;
  final bool create;
}

class _GroupPickerDialog extends StatelessWidget {
  const _GroupPickerDialog({
    required this.groups,
    required this.current,
    required this.defaultKey,
    required this.defaultName,
  });
  final List<ManagedSourceGroup> groups;
  final String current;
  final String defaultKey;
  final String defaultName;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    Widget tile({
      required String title,
      required String subtitle,
      required VoidCallback onTap,
      required bool selected,
      IconData? icon,
    }) => TileFocus(
      builder: (focusNode) => ListTile(
        focusNode: focusNode,
        autofocus: selected,
        selected: selected,
        leading: icon == null ? null : Icon(icon),
        title: Text(title),
        subtitle: Text(subtitle),
        trailing: selected ? const Icon(Icons.check_rounded) : null,
        onTap: onTap,
      ),
    );
    return AlertDialog(
      title: const Text('修改分组'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              tile(
                title: '恢复默认分组',
                subtitle: defaultName.isEmpty ? '按站源类目自动分组' : defaultName,
                selected: current == defaultKey,
                icon: Icons.restart_alt_rounded,
                onTap: () =>
                    Navigator.pop(context, const _GroupChoice.fallback()),
              ),
              for (final group in groups)
                if (group.key != defaultKey)
                  tile(
                    title: group.name,
                    subtitle: '${group.sources.length} 个站源',
                    selected: group.key == current,
                    onTap: () => Navigator.pop(
                      context,
                      _GroupChoice.existing(group.key),
                    ),
                  ),
              tile(
                title: '新建分组…',
                subtitle: '给这个站源起一个新分组名',
                selected: false,
                icon: Icons.create_new_folder_outlined,
                onTap: () =>
                    Navigator.pop(context, const _GroupChoice.create()),
              ),
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  '分组只影响这一页的整理方式，不改变站源的类目和搜索入口。',
                  style: TextStyle(
                    fontSize: 12,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        FocusRing(
          radius: 20,
          child: TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
        ),
      ],
    );
  }
}

class _GroupNameDialog extends StatefulWidget {
  const _GroupNameDialog({
    required this.title,
    required this.initial,
    required this.allowReset,
    required this.label,
  });
  final String title;
  final String initial;
  final bool allowReset;
  final String label;

  @override
  State<_GroupNameDialog> createState() => _GroupNameDialogState();
}

class _GroupNameDialogState extends State<_GroupNameDialog> {
  late final _controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit({bool reset = false}) {
    Navigator.pop(context, reset ? '' : _controller.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    final television = AppScope.of(context).television;
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            FormTextField(
              controller: _controller,
              autofocus: !television,
              decoration: InputDecoration(
                labelText: widget.label,
                hintText: '例如：常用短剧、备用源',
                border: const OutlineInputBorder(),
              ),
              onSubmitted: (_) => _submit(),
            ),
            if (widget.allowReset)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  '留空或点「恢复默认名」使用站源类目自带的名称。',
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
          ],
        ),
      ),
      actions: [
        FocusRing(
          radius: 20,
          child: TextButton(
            autofocus: television,
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
        ),
        if (widget.allowReset)
          FocusRing(
            radius: 20,
            child: TextButton(
              onPressed: () => _submit(reset: true),
              child: const Text('恢复默认名'),
            ),
          ),
        FocusRing(
          radius: 20,
          child: FilledButton(onPressed: _submit, child: const Text('保存')),
        ),
      ],
    );
  }
}

class _GroupManageResult {
  const _GroupManageResult(this.layout, this.visible);
  final SourceLayout layout;

  /// 分组键 -> 点「完成」时希望整组显示还是隐藏。
  final Map<String, bool> visible;
}

class _BatchGroupResult {
  const _BatchGroupResult(this.sourceIds, this.targetKey);
  final Set<String> sourceIds;
  final String? targetKey;
}

class _BatchGroupDialog extends StatefulWidget {
  const _BatchGroupDialog({
    required this.layout,
    required this.sources,
    required this.targetKeys,
  });

  final SourceLayout layout;
  final List<SourceSite> sources;
  final List<String> targetKeys;

  @override
  State<_BatchGroupDialog> createState() => _BatchGroupDialogState();
}

class _BatchGroupDialogState extends State<_BatchGroupDialog> {
  final Set<String> _selected = {};
  String _target = '';

  void _toggleAll() {
    setState(() {
      if (_selected.length == widget.sources.length) {
        _selected.clear();
      } else {
        _selected
          ..clear()
          ..addAll(widget.sources.map((site) => site.id));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('调整分组'),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '勾选要调整的站源，再选择目标分组。选择「按站源类型自动分组」会清除自定义归属。',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: colors.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(14),
              ),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  value: _target,
                  isExpanded: true,
                  items: [
                    const DropdownMenuItem(
                      value: '',
                      child: Text('按站源类型自动分组（默认）'),
                    ),
                    for (final key in widget.targetKeys)
                      DropdownMenuItem(
                        value: key,
                        child: Text(widget.layout.nameOf(key)),
                      ),
                  ],
                  onChanged: (value) =>
                      setState(() => _target = value ?? ''),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Text(
                    '已选 ${_selected.length}/${widget.sources.length} 个站源',
                    style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
                  ),
                ),
                TextButton(
                  onPressed: _toggleAll,
                  child: Text(
                    _selected.length == widget.sources.length ? '全不选' : '全选',
                  ),
                ),
              ],
            ),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 320),
              child: SingleChildScrollView(
                child: Column(
                  children: [
                    for (final site in widget.sources)
                      CheckboxListTile(
                        value: _selected.contains(site.id),
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: Text(
                          site.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          '当前：${widget.layout.nameOf(widget.layout.keyOf(site))} · ${site.id}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11),
                        ),
                        onChanged: (checked) => setState(() {
                          if (checked == true) {
                            _selected.add(site.id);
                          } else {
                            _selected.remove(site.id);
                          }
                        }),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        FocusRing(
          radius: 20,
          child: TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
        ),
        FocusRing(
          radius: 20,
          child: FilledButton(
            onPressed: _selected.isEmpty
                ? null
                : () => Navigator.pop(
                    context,
                    _BatchGroupResult(
                      Set<String>.of(_selected),
                      _target.isEmpty ? null : _target,
                    ),
                  ),
            child: const Text('应用'),
          ),
        ),
      ],
    );
  }
}

class _ManageGroupsDialog extends StatefulWidget {
  const _ManageGroupsDialog({
    required this.layout,
    required this.groups,
    required this.visible,
  });
  final SourceLayout layout;
  final List<ManagedSourceGroup> groups;
  final Map<String, bool> visible;

  @override
  State<_ManageGroupsDialog> createState() => _ManageGroupsDialogState();
}

class _ManageGroupsDialogState extends State<_ManageGroupsDialog> {
  late SourceLayout _layout = widget.layout;
  late final Map<String, bool> _visible = {...widget.visible};
  late final List<String> _keys = _initialKeys();

  List<SourceSite> get _allSources => [
    for (final group in widget.groups) ...group.sources,
  ];

  List<String> _initialKeys() {
    final keys = <String>{
      for (final group in widget.groups) group.key,
      ..._layout.names.keys,
    };
    return _layout.arrangeKeys(keys);
  }

  int _count(String key) {
    return _allSources.where((site) => _layout.keyOf(site) == key).length;
  }

  void _move(int index, int delta) {
    final target = index + delta;
    if (target < 0 || target >= _keys.length) return;
    setState(() {
      _keys.insert(target, _keys.removeAt(index));
      _layout = _layout.withGroupOrder(_keys);
    });
  }

  Future<void> _rename(String key) async {
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _GroupNameDialog(
        title: '重命名分组',
        initial: _layout.nameOf(key),
        allowReset: true,
        label: '分组名称',
      ),
    );
    if (!mounted || name == null) return;
    setState(() => _layout = _layout.withName(key, name));
  }

  Future<void> _delete(String key) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('删除分组「${_layout.nameOf(key)}」？'),
        content: const Text('组里的站源会回到各自默认的类目分组，不会卸载或关闭站源。'),
        actions: [
          FocusRing(
            radius: 20,
            child: TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('删除分组'),
            ),
          ),
        ],
      ),
    );
    if (!mounted || accepted != true) return;
    setState(() {
      _keys.remove(key);
      _layout = _layout.withoutGroup(key);
    });
  }

  Future<void> _create() async {
    final name = await showDialog<String>(
      context: context,
      builder: (_) => const _GroupNameDialog(
        title: '新建分组',
        initial: '',
        allowReset: false,
        label: '分组名称',
      ),
    );
    if (!mounted || name == null) return;
    final clean = name.trim();
    if (clean.isEmpty) return;
    final key = 'group:${DateTime.now().microsecondsSinceEpoch}';
    setState(() {
      _layout = _layout.withName(key, clean);
      _keys.add(key);
      _visible[key] = true;
      _layout = _layout.withGroupOrder(_keys);
    });
  }

  Future<void> _adjust() async {
    final sources = _allSources;
    if (sources.isEmpty) return;
    final keys = <String>{
      for (final group in widget.groups) group.key,
      ..._layout.names.keys,
    };
    final targets = _layout.arrangeKeys(keys);
    final result = await showDialog<_BatchGroupResult>(
      context: context,
      builder: (_) => _BatchGroupDialog(
        layout: _layout,
        sources: sources,
        targetKeys: targets,
      ),
    );
    if (!mounted || result == null || result.sourceIds.isEmpty) return;
    final target = result.targetKey;
    setState(() {
      var layout = _layout;
      if (target == null) {
        for (final id in result.sourceIds) {
          layout = layout.withoutAssignment(id);
        }
      } else {
        if (!_keys.contains(target)) _keys.add(target);
        _visible[target] ??= true;
        for (final id in result.sourceIds) {
          layout = layout.withAssignment(id, target);
        }
      }
      _layout = layout;
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('分组管理'),
      content: SizedBox(
        width: 620,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '新建分组、调整顺序、改名或删除自定义分组；也可以在这里整组显示 / 隐藏。',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 10),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 420),
              child: SingleChildScrollView(
                child: Column(
                  children: [
                    for (final (index, key) in _keys.indexed)
                      Card(
                        margin: const EdgeInsets.only(bottom: 8),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(8, 2, 8, 2),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      _layout.nameOf(key),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    Text(
                                      '${_count(key)} 个站源 · '
                                      '${_visible[key] == false ? '已隐藏' : '显示中'}',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: colors.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              FocusRing(
                                radius: 20,
                                child: IconButton(
                                  tooltip: _visible[key] == false
                                      ? '显示整组'
                                      : '隐藏整组',
                                  icon: Icon(
                                    _visible[key] == false
                                        ? Icons.visibility_off_outlined
                                        : Icons.visibility_outlined,
                                  ),
                                  onPressed: () => setState(
                                    () => _visible[key] =
                                        !(_visible[key] ?? true),
                                  ),
                                ),
                              ),
                              FocusRing(
                                radius: 20,
                                child: IconButton(
                                  tooltip: '上移',
                                  icon: const Icon(Icons.arrow_upward_rounded),
                                  onPressed: index == 0
                                      ? null
                                      : () => _move(index, -1),
                                ),
                              ),
                              FocusRing(
                                radius: 20,
                                child: IconButton(
                                  tooltip: '下移',
                                  icon: const Icon(
                                    Icons.arrow_downward_rounded,
                                  ),
                                  onPressed: index == _keys.length - 1
                                      ? null
                                      : () => _move(index, 1),
                                ),
                              ),
                              FocusRing(
                                radius: 20,
                                child: IconButton(
                                  tooltip: '重命名',
                                  icon: const Icon(Icons.edit_outlined),
                                  onPressed: () => _rename(key),
                                ),
                              ),
                              if (!SourceClass.order.contains(key))
                                FocusRing(
                                  radius: 20,
                                  child: IconButton(
                                    tooltip: '删除分组',
                                    icon: Icon(
                                      Icons.delete_outline_rounded,
                                      color: colors.error,
                                    ),
                                    onPressed: () => _delete(key),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        FocusRing(
          radius: 20,
          child: TextButton.icon(
            onPressed: _allSources.isEmpty ? null : _adjust,
            icon: const Icon(Icons.tune_rounded),
            label: const Text('调整分组'),
          ),
        ),
        FocusRing(
          radius: 20,
          child: TextButton.icon(
            onPressed: _create,
            icon: const Icon(Icons.create_new_folder_outlined),
            label: const Text('新建分组'),
          ),
        ),
        FocusRing(
          radius: 20,
          child: TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
        ),
        FocusRing(
          radius: 20,
          child: FilledButton(
            onPressed: () =>
                Navigator.pop(context, _GroupManageResult(_layout, _visible)),
            child: const Text('完成'),
          ),
        ),
      ],
    );
  }
}
