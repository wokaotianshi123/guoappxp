import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core_bridge.dart';
import '../../js_source/js_source_gateway.dart';
import '../../js_source/js_source_service.dart';
import '../../local_store.dart';
import '../../py_source/py_source_gateway.dart';
import '../../py_source/py_source_service.dart';
import '../../source_hub.dart';
import '../../subscription_models.dart';
import '../app_scope.dart';
import '../modules/modules_page.dart';
import '../settings/custom_sources_view.dart';
import '../settings/js_sandbox_page.dart';
import '../settings/py_sandbox_page.dart';
import '../settings/settings_rows.dart';
import '../settings/source_group_choice.dart';
import '../settings/subscription_picker_dialog.dart';
import '../shell/app_shell.dart';
import '../widgets/group_card.dart';
import 'hub_widgets.dart';

/// 「在线仓库和订阅」：四类来源的输入、二维码输入与内置预设展示。
///
/// 每个内置预设都带「导入」按钮；用户新增的订阅地址也会记在本机，
/// 下次打开仍显示在这里，可随时重新导入。
class OnlineHubTab extends StatefulWidget {
  const OnlineHubTab({super.key, required this.store});
  final LocalStore store;

  @override
  State<OnlineHubTab> createState() => _OnlineHubTabState();
}

class _OnlineHubTabState extends State<OnlineHubTab> {
  static const _customSubscriptionsKey = 'source_hub_custom_subscriptions';

  final _xbpq = TextEditingController();
  final _module = TextEditingController();
  final _js = TextEditingController();
  final _py = TextEditingController();
  final _custom = <HubPreset>[];
  var _busy = false;
  String? _xbpqCurrent;

  AppRepository get _repository => AppScope.of(context).repository;
  JsSourceService? get _jsService => JsSourceService.current;
  PySourceService? get _pyService => PySourceService.current;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _xbpq.dispose();
    _module.dispose();
    _js.dispose();
    _py.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(_customSubscriptionsKey) ?? const [];
    final custom = <HubPreset>[];
    for (final row in raw) {
      try {
        final map = jsonDecode(row) as Map<String, dynamic>;
        final kind = SourceHubKind.values.asNameMap()[map['kind']];
        final url = map['url'] as String? ?? '';
        if (kind == null || url.isEmpty) continue;
        custom.add(
          HubPreset(
            kind: kind,
            name: map['name'] as String? ?? url,
            url: url,
            description: '自定义订阅 / 仓库',
          ),
        );
      } catch (_) {}
    }
    final status = await _repository.tvboxStatus().catchError(
      (_) => <String, dynamic>{},
    );
    if (!mounted) return;
    setState(() {
      _custom
        ..clear()
        ..addAll(custom);
      _xbpqCurrent = status['url'] as String?;
    });
  }

  Future<void> _remember(HubPreset preset) async {
    if (builtinHubPresets.any((item) => item.url == preset.url)) return;
    if (_custom.any((item) => item.url == preset.url)) return;
    _custom.add(preset);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_customSubscriptionsKey, [
      for (final item in _custom)
        jsonEncode({
          'kind': item.kind.name,
          'name': item.name,
          'url': item.url,
        }),
    ]);
    if (mounted) setState(() {});
  }

  Future<void> _run(Future<void> Function() work) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await work();
    } catch (failure) {
      hubToast(context, '导入失败：$failure');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runWithGroupPrompt(
    Future<String> Function() action, {
    String prefix = '',
  }) async {
    final before = hubSiteIdSnapshot(widget.store);
    final message = await action();
    if (!mounted) return;
    widget.store.sourcesChanged();
    hubToast(context, '$prefix$message');
    final added = newHubSiteIds(before, hubSiteIdSnapshot(widget.store));
    if (added.isNotEmpty) {
      await chooseImportGroup(context, widget.store, added, title: '导入后设置分组');
    }
  }

  Future<void> _importPreset(HubPreset preset) => _run(() async {
    switch (preset.kind) {
      case SourceHubKind.xbpq:
        await _runWithGroupPrompt(
          () => importXbpqHubSubscription(
            preset.url,
            repository: _repository,
            store: widget.store,
          ),
          prefix: '${preset.name}：',
        );
      case SourceHubKind.subscription:
        final before = hubSiteIdSnapshot(widget.store);
        final result = await _repository.tvboxSubscribe(preset.url);
        widget.store.sourcesChanged();
        final count = (result['supportedCount'] as num?)?.toInt() ?? 0;
        if (!mounted) return;
        hubToast(context, '${preset.name} 已导入，支持 $count 个站源');
        final added = newHubSiteIds(before, hubSiteIdSnapshot(widget.store));
        if (added.isNotEmpty) {
          await chooseImportGroup(
            context,
            widget.store,
            added,
            title: '导入后设置分组',
          );
        }
      case SourceHubKind.module:
        await _runWithGroupPrompt(
          () => importHubUrl(
            SourceHubKind.module,
            preset.url,
            repository: _repository,
            store: widget.store,
            js: _jsService,
            py: _pyService,
            onPickModules: (entries) => pickHubModules(context, entries),
          ),
        );
      case SourceHubKind.js:
      case SourceHubKind.py:
        await _importScriptSubscription(preset.kind, preset.url, preset.name);
    }
  });

  Future<void> _importScriptSubscription(
    SourceHubKind kind,
    String url,
    String label,
  ) async {
    final Future<SubscriptionFetch> Function(String) fetcher;
    final Future<void> Function(String) remember;
    final Future<SubscriptionImportReport> Function(
      List<SubscriptionCandidate>, {
      void Function(SubscriptionProgress)? onProgress,
      bool Function()? isCancelled,
    })
    importSelected;
    final js = _jsService;
    final py = _pyService;
    if (kind == SourceHubKind.js && js != null) {
      fetcher = js.fetchSubscription;
      remember = js.rememberSubscription;
      importSelected = js.importCandidates;
    } else if (kind == SourceHubKind.py && py != null) {
      fetcher = py.fetchSubscription;
      remember = py.rememberSubscription;
      importSelected = py.importCandidates;
    } else {
      throw StateError('${kind.label} 未启动');
    }
    final before = hubSiteIdSnapshot(widget.store);
    Future<void> finishImport(SubscriptionImportReport report) async {
      if (kind == SourceHubKind.js) {
        JsSourceGateway.instance.refreshSources();
      } else {
        PySourceGateway.instance.refreshSources();
      }
      widget.store.sourcesChanged();
      if (!mounted) return;
      hubToast(context, '$label 已导入 ${report.imported.length} 个源');
      final added = newHubSiteIds(before, hubSiteIdSnapshot(widget.store));
      if (added.isNotEmpty) {
        await chooseImportGroup(context, widget.store, added, title: '导入后设置分组');
      }
    }

    final fetch = await fetcher(url);
    if (fetch.error.isNotEmpty) throw AppFailure(fetch.error);
    if (fetch.candidates.isEmpty) {
      throw StateError('这个订阅里没有可导入的源');
    }
    if (!fetch.fromSubscription) {
      final report = await importSelected(fetch.candidates);
      await finishImport(report);
      return;
    }
    await remember(url);
    final report = await showDialog<SubscriptionImportReport>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => SubscriptionPickerDialog(
        title: '选择要导入的 ${kind.label} 源',
        notice: fetch.notice,
        candidates: fetch.candidates,
        onImport: (selected, onProgress, isCancelled) => importSelected(
          selected,
          onProgress: onProgress,
          isCancelled: isCancelled,
        ),
      ),
    );
    if (report == null) return;
    if (kind == SourceHubKind.js) {
      JsSourceGateway.instance.refreshSources();
    } else {
      PySourceGateway.instance.refreshSources();
    }
    widget.store.sourcesChanged();
    if (!mounted) return;
    hubToast(
      context,
      '${label} 已导入 ${report.imported.length} 个源'
      '${report.failed.isEmpty ? '' : '，${report.failed.length} 个失败'}',
    );
    final added = newHubSiteIds(before, hubSiteIdSnapshot(widget.store));
    if (added.isNotEmpty) {
      await chooseImportGroup(context, widget.store, added, title: '导入后设置分组');
    }
  }

  Future<void> _manageRepositories() async {
    try {
      final config = await _repository.moduleRepositories();
      final changed = await showHubRepositoriesDialog(context, config);
      if (changed == null) return;
      await _repository.saveModuleRepositories(
        changed.repositories,
        changed.active,
      );
      hubToast(context, '在线仓库配置已保存');
    } catch (failure) {
      hubToast(context, '管理仓库失败：$failure');
    }
  }

  Future<void> _openAdvanced(String title, WidgetBuilder builder) =>
      openPage<void>(context, (_) => builder(context));

  /// 兼容旧「自定义模块 › 输入下载地址」：每行一个仓库或压缩包地址。
  Future<void> _importBatchModuleUrls() async {
    final controller = TextEditingController();
    String? raw;
    try {
      raw = await showDialog<String>(
        context: context,
        builder: (_) => AlertDialog(
          title: const Text('批量导入模块地址'),
          content: SizedBox(
            width: 420,
            child: TextField(
              controller: controller,
              maxLines: 8,
              decoration: const InputDecoration(
                hintText: '每行一个模块仓库或 zip 下载地址',
                border: OutlineInputBorder(),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, controller.text),
              child: const Text('导入'),
            ),
          ],
        ),
      );
    } finally {
      controller.dispose();
    }
    final urls = [
      for (final line in (raw ?? '').split(RegExp(r'[\r\n]+')))
        if (line.trim().isNotEmpty) line.trim(),
    ];
    if (urls.isEmpty || !mounted) return;
    await _run(() async {
      final before = hubSiteIdSnapshot(widget.store);
      var ok = 0;
      final failures = <String>[];
      for (final url in urls) {
        try {
          await importHubUrl(
            SourceHubKind.module,
            url,
            repository: _repository,
            store: widget.store,
            js: _jsService,
            py: _pyService,
            onPickModules: (entries) => pickHubModules(context, entries),
          );
          ok++;
        } catch (failure) {
          failures.add('$url：$failure');
        }
      }
      widget.store.sourcesChanged();
      if (!mounted) return;
      hubToast(
        context,
        '已导入 $ok / ${urls.length} 个地址'
        '${failures.isEmpty ? '' : '；失败 ${failures.length} 个'}',
      );
      final added = newHubSiteIds(before, hubSiteIdSnapshot(widget.store));
      if (added.isNotEmpty) {
        await chooseImportGroup(context, widget.store, added, title: '导入后设置分组');
      }
      await _load();
    });
  }

  Future<void> _importUrl(SourceHubKind kind, String url, String label) =>
      _run(() async {
        final lower = url.toLowerCase();
        if (!lower.endsWith('.zip') &&
            (kind == SourceHubKind.js || kind == SourceHubKind.py)) {
          await _importScriptSubscription(kind, url, label);
        } else {
          await _runWithGroupPrompt(
            () => importHubUrl(
              kind,
              url,
              repository: _repository,
              store: widget.store,
              js: _jsService,
              py: _pyService,
              onPickModules: (entries) => pickHubModules(context, entries),
            ),
          );
        }
        await _remember(
          HubPreset(kind: kind, name: label, url: url, description: '用户添加'),
        );
        await _load();
      });

  @override
  Widget build(BuildContext context) {
    final presets = [...builtinHubPresets, ..._custom];
    return ListView(
      padding: const EdgeInsets.fromLTRB(0, 8, 0, 32),
      children: [
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 16),
          child: Text(
            '输入 XBPQ 订阅、小果模块仓库或在线压缩包、JS / PY 订阅；'
            '长地址可用扫码输入。内置订阅与仓库在下方逐项列出，点「导入」即可安装。',
            style: TextStyle(fontSize: 13),
          ),
        ),
        const SizedBox(height: 10),
        _SectionCard(
          title: '在线输入',
          children: [
            HubUrlField(
              controller: _xbpq,
              label: 'XBPQ 订阅地址',
              hint: 'https://…/config.json 或合集 zip',
              buttonLabel: '导入 XBPQ 订阅',
              qrTitle: '导入 XBPQ 订阅',
              enabled: !_busy,
              onSubmit: (url) => _importUrl(SourceHubKind.xbpq, url, 'XBPQ 订阅'),
            ),
            HubUrlField(
              controller: _module,
              label: '小果模块仓库 / 在线模块压缩包',
              hint: 'https://…/index.json 或 https://…/modules.zip',
              helper: '支持 index.json 仓库与多个模块打成的合集 zip',
              buttonLabel: '导入模块仓库 / 压缩包',
              qrTitle: '导入小果模块仓库',
              enabled: !_busy,
              onSubmit: (url) =>
                  _importUrl(SourceHubKind.module, url, '小果模块仓库'),
            ),
            HubUrlField(
              controller: _js,
              label: 'JS 订阅 / 在线 JS 源压缩包',
              hint: 'https://…/xiaoguo.json 或 https://…/js.zip',
              helper: '支持订阅 JSON 与多个 JS 源打成的合集 zip',
              buttonLabel: '导入 JS 订阅',
              qrTitle: '导入 JS 订阅',
              enabled: !_busy,
              onSubmit: (url) => _importUrl(SourceHubKind.js, url, 'JS 订阅'),
            ),
            HubUrlField(
              controller: _py,
              label: 'PY 订阅 / 在线 PY 源压缩包',
              hint: 'https://…/xiaoguo.json 或 https://…/py.zip',
              helper: '支持订阅 JSON 与多个 PY 源打成的合集 zip',
              buttonLabel: '导入 PY 订阅',
              qrTitle: '导入 PY 订阅',
              enabled: !_busy,
              onSubmit: (url) => _importUrl(SourceHubKind.py, url, 'PY 订阅'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (_xbpqCurrent != null && _xbpqCurrent!.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              '当前 XBPQ 订阅：$_xbpqCurrent',
              style: const TextStyle(fontSize: 12),
            ),
          ),
        const SizedBox(height: 12),
        _SectionCard(
          title: '内置订阅与仓库',
          children: [
            for (final preset in presets)
              SettingsTile(
                icon: preset.kind.icon,
                title: preset.name,
                subtitle: preset.description.isNotEmpty
                    ? '${preset.description}\n${preset.url}'
                    : preset.url,
                trailing: TextButton(
                  onPressed: _busy ? null : () => _importPreset(preset),
                  child: Text(preset.isRepository ? '导入仓库' : '导入'),
                ),
              ),
          ],
        ),
        const SizedBox(height: 12),
        _SectionCard(
          title: '高级管理',
          children: [
            SettingsTile(
              icon: Icons.storefront_outlined,
              title: '管理在线模块仓库',
              subtitle: '增删、编辑与切换 index.json 仓库',
              onTap: _busy ? null : _manageRepositories,
            ),
            SettingsTile(
              icon: Icons.format_list_bulleted_add,
              title: '批量导入模块地址',
              subtitle: '每行一个仓库或压缩包地址，兼容旧「输入下载地址」',
              onTap: _busy ? null : _importBatchModuleUrls,
            ),
            SettingsTile(
              icon: Icons.dns_outlined,
              title: '管理自定义 XBPQ',
              subtitle: '添加 MacCMS 站点地址或 XBPQ 爬虫规则',
              onTap: _busy
                  ? null
                  : () => _openAdvanced(
                      '管理自定义 XBPQ',
                      (_) => CustomSourcesPage(
                        repository: _repository,
                        store: widget.store,
                      ),
                    ),
            ),
            SettingsTile(
              icon: Icons.key_outlined,
              title: 'JS 官方源签名参数',
              subtitle: '配置或覆盖官方脚本的签名密钥',
              onTap: _busy
                  ? null
                  : () async {
                      final service = _jsService;
                      if (service == null) {
                        hubToast(context, 'JS 沙箱未启动');
                        return;
                      }
                      await showHubJsSigningDialog(context, service);
                    },
            ),
            SettingsTile(
              icon: Icons.javascript_rounded,
              title: 'JS 沙箱诊断',
              subtitle: '粘贴源码、查看沙箱运行记录与脚本管理',
              onTap: _busy
                  ? null
                  : () => _openAdvanced(
                      'JS 沙箱',
                      (_) => JsSandboxPage(store: widget.store),
                    ),
            ),
            SettingsTile(
              icon: Icons.terminal,
              title: 'PY 沙箱管理',
              subtitle: '粘贴源码、导入/导出与订阅管理',
              onTap: _busy
                  ? null
                  : () => _openAdvanced(
                      'PY 沙箱',
                      (_) => PySandboxPage(store: widget.store),
                    ),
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

class _SectionCard extends StatelessWidget {
  const _SectionCard({required this.title, required this.children});
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: Text(
          title,
          style: Theme.of(
            context,
          ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
        ),
      ),
      SettingsCard(children: children),
    ],
  );
}
