import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_device.dart';
import '../../core_bridge.dart';
import '../../js_source/js_source_service.dart';
import '../../local_store.dart';
import '../../py_source/py_source_service.dart';
import '../../source_hub.dart';
import '../app_scope.dart';
import '../settings/settings_rows.dart';
import '../settings/source_group_choice.dart';
import '../widgets/focus_ring.dart';
import '../widgets/group_card.dart';
import 'hub_widgets.dart';

class LocalHubTab extends StatefulWidget {
  const LocalHubTab({super.key, required this.store});
  final LocalStore store;

  @override
  State<LocalHubTab> createState() => _LocalHubTabState();
}

class _LocalHubTabState extends State<LocalHubTab> {
  List<LocalSourceFile> _files = const [];
  LocalSourceDirectories? _dirs;
  Map<String, String>? _safTree;
  String? _safError;
  var _busy = false;

  AppRepository get _repository => AppScope.of(context).repository;
  JsSourceService? get _js => JsSourceService.current;
  PySourceService? get _py => PySourceService.current;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _scan());
  }

  Future<void> _scan() async {
    LocalSourceDirectories? dirs;
    try {
      dirs = await ensureLocalSourceDirectories();
    } catch (_) {
      try {
        dirs = await localSourceDirectories();
      } catch (_) {}
    }
    var files = await scanLocalSourceFiles();
    final saved = await savedLocalSourceTree();
    String? safError;
    if (saved != null) {
      try {
        files = [...files, ...await scanSafLocalSourceFiles(saved['uri']!)];
      } catch (failure) {
        safError = '关联目录读取失败：$failure';
      }
    }
    if (!mounted) return;
    setState(() {
      _dirs = dirs;
      _safTree = saved;
      _safError = safError;
      _files = files;
    });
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
      try {
        await _scan();
      } catch (_) {}
    }
  }

  SourceHubKind _hintOf(String path, String name) {
    final segments = path
        .toLowerCase()
        .replaceAll(r'\', '/')
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList();
    final dir = segments.length >= 2
        ? segments.sublist(0, segments.length - 1)
        : segments;
    final lower = name.toLowerCase();
    if (dir.contains('module') || lower.endsWith('.idjplugin')) {
      return SourceHubKind.module;
    }
    if (lower.endsWith('.js') || dir.contains('js')) return SourceHubKind.js;
    if (lower.endsWith('.py') || dir.contains('py')) return SourceHubKind.py;
    if (lower.endsWith('.zip')) return SourceHubKind.module;
    return SourceHubKind.xbpq;
  }

  Future<void> _installFile(LocalSourceFile file) => _run(() async {
    final report = file.isSaf
        ? await _installSafFile(file)
        : await importLocalSourceFile(
            File(file.path),
            hint: file.kind,
            repository: _repository,
            store: widget.store,
            js: _js,
            py: _py,
          );
    if (!mounted) return;
    hubToast(context, report.summary);
    if (report.addedSiteIds.isNotEmpty) {
      await chooseImportGroup(
        context,
        widget.store,
        report.addedSiteIds,
        title: '导入后设置分组',
      );
    }
  });

  Future<HubImportReport> _installSafFile(LocalSourceFile file) async {
    final bytes = await AppDevice.readDocumentBytes(file.uri);
    if (bytes == null || bytes.isEmpty) {
      throw AppFailure('无法读取 ${file.name}');
    }
    return importLocalSourceData(
      file.name,
      bytes,
      hint: file.kind,
      repository: _repository,
      store: widget.store,
      js: _js,
      py: _py,
    );
  }

  Future<void> _deleteFile(LocalSourceFile file) => _run(() async {
    if (file.isSaf) {
      await AppDevice.deleteDocument(file.uri);
    } else {
      await File(file.path).delete();
    }
    hubToast(context, '已删除 ${file.name}');
  });

  Future<void> _pickTreeDirectory() => _run(() async {
    final picked = await pickLocalSourceTree();
    if (picked == null) return;
    hubToast(context, '已关联目录：${picked['name']}');
  });

  Future<void> _clearTreeDirectory() => _run(() async {
    await clearLocalSourceTree();
    hubToast(context, '已取消关联热加载目录');
  });

  Future<void> _pickFiles() => _run(() async {
    final picked = await FilePicker.pickFiles(
      type: FileType.any,
      dialogTitle: '选择本地源文件或合集 zip（可多选）',
    );
    if (picked.isEmpty) return;
    final reports = <HubImportReport>[];
    final addedSiteIds = <String>{};
    final failures = <String>[];
    for (final item in picked) {
      final name = item.name;
      final lower = name.toLowerCase();
      if (!lower.endsWith('.zip') &&
          !lower.endsWith('.idjplugin') &&
          !lower.endsWith('.js') &&
          !lower.endsWith('.py') &&
          !lower.endsWith('.json')) {
        failures.add('$name：不支持的文件类型');
        continue;
      }
      final path = item.path;
      try {
        final hint = _hintOf(path ?? '', name);
        final report = path != null
            ? await importLocalSourceFile(
                File(path),
                hint: hint,
                repository: _repository,
                store: widget.store,
                js: _js,
                py: _py,
              )
            : await importLocalSourceData(
                name,
                await item.readAsBytes(),
                hint: hint,
                repository: _repository,
                store: widget.store,
                js: _js,
                py: _py,
              );
        reports.add(report);
        addedSiteIds.addAll(report.addedSiteIds);
      } catch (failure) {
        failures.add('$name：$failure');
      }
    }
    if (!mounted) return;
    final summary = <String>[
      for (final report in reports)
        if (report.total > 0 || report.failures.isNotEmpty) report.summary,
      ...failures,
    ];
    hubToast(context, summary.isEmpty ? '没有可安装的源文件' : summary.join('；'));
    if (addedSiteIds.isNotEmpty) {
      await chooseImportGroup(
        context,
        widget.store,
        addedSiteIds.toList(),
        title: '导入后设置分组',
      );
    }
  });

  Future<void> _copyPath(String path) async {
    await Clipboard.setData(ClipboardData(text: path));
    hubToast(context, '路径已复制');
  }

  @override
  Widget build(BuildContext context) {
    final dirs = _dirs;
    final grouped = <String, List<LocalSourceFile>>{
      'module': [
        for (final file in _files)
          if (file.folder == 'module') file,
      ],
      'js': [
        for (final file in _files)
          if (file.folder == 'js') file,
      ],
      'py': [
        for (final file in _files)
          if (file.folder == 'py') file,
      ],
      if (_files.any((file) => file.folder == 'xbpq'))
        'xbpq': [
          for (final file in _files)
            if (file.folder == 'xbpq') file,
        ],
      '根目录 / 合集': [
        for (final file in _files)
          if (file.folder.isEmpty) file,
      ],
    };
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  dirs == null ? '正在定位热加载目录…' : '热加载目录：${dirs.root}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13),
                ),
              ),
              if (Platform.isAndroid)
                FocusRing(
                  radius: 20,
                  child: IconButton(
                    tooltip: '关联热加载文件夹（授权后不受存储权限限制）',
                    onPressed: _busy ? null : _pickTreeDirectory,
                    icon: const Icon(Icons.folder_special_rounded, size: 20),
                  ),
                ),
              FocusRing(
                radius: 20,
                child: TextButton.icon(
                  onPressed: _busy ? null : _scan,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('重新扫描'),
                ),
              ),
              FocusRing(
                radius: 20,
                child: FilledButton.icon(
                  onPressed: _busy ? null : _pickFiles,
                  icon: const Icon(Icons.folder_open_rounded, size: 18),
                  label: const Text('选择本地文件'),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(0, 0, 0, 32),
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(
                  Platform.isAndroid
                      ? '把小果模块 zip 放 module、JS 源放 js、PY 源放 py；总合集 zip 放 xiaoguo 根目录。'
                            '若系统限制直接读取 Download 目录，点右上角文件夹图标授权 xiaoguo 目录即可扫描与安装。'
                      : '把小果模块 zip 放 module、JS 源放 js、PY 源放 py；'
                            '包含三类源的总合集 zip 可直接放 xiaoguo 根目录，也可按 module/、js/、py/ 目录打包后导入。',
                  style: const TextStyle(fontSize: 13),
                ),
              ),
              if (_safTree != null) ...[
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '已关联目录：${_safTree!['name']}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                      TextButton(
                        onPressed: _busy ? null : _clearTreeDirectory,
                        child: const Text('取消关联'),
                      ),
                    ],
                  ),
                ),
              ],
              if (_safError != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                  child: Text(
                    _safError!,
                    style: const TextStyle(
                      fontSize: 12,
                      color: Colors.redAccent,
                    ),
                  ),
                ),
              if (dirs != null) ...[
                const SizedBox(height: 8),
                SettingsCard(
                  children: [
                    for (final entry in {
                      'module 目录': dirs.module,
                      'js 目录': dirs.js,
                      'py 目录': dirs.py,
                    }.entries)
                      SettingsTile(
                        title: entry.key,
                        subtitle: entry.value,
                        trailing: TextButton(
                          onPressed: () => _copyPath(entry.value),
                          child: const Text('复制路径'),
                        ),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              for (final MapEntry(key: label, value: files)
                  in grouped.entries) ...[
                if (files.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                    child: Text(
                      '$label（${files.length}）',
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  SettingsCard(
                    children: [
                      for (final file in files)
                        ListTile(
                          minTileHeight: 68,
                          title: Text(
                            file.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '${file.sizeLabel}${file.modified == null ? '' : ' · ${file.modified}'}',
                            style: const TextStyle(fontSize: 12),
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              FocusRing(
                                radius: 999,
                                child: TextButton(
                                  onPressed: _busy
                                      ? null
                                      : () => _installFile(file),
                                  child: const Text('安装'),
                                ),
                              ),
                              FocusRing(
                                radius: 999,
                                child: TextButton(
                                  onPressed: _busy
                                      ? null
                                      : () => _deleteFile(file),
                                  child: const Text('删除'),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                ],
              ],
              if (_files.isEmpty && !_busy)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: Text('还没有扫描到热加载文件，把源放进上面的目录后点「重新扫描」')),
                ),
              if (_busy)
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Center(child: LinearProgressIndicator()),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
