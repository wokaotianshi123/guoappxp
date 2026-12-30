import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_build.dart';
import '../../backup_extras.dart';
import '../../boss_key.dart';
import '../../local_store.dart';
import '../../music/music_store.dart';
import '../app_scope.dart';
import '../users/password_dialog.dart';
import '../widgets/focus_ring.dart';

const webDavBackupFileName = '$appSlug-full-backup.json';

Future<String> _fullBackupContent(
  BuildContext context,
  LocalStore store,
) async {
  final repository = AppScope.of(context).repository;
  final List<String> modules;
  try {
    modules = [for (final module in await repository.modules()) module.id];
  } catch (failure) {
    throw StateError('无法读取已安装模块，尚未写出备份文件：$failure');
  }
  // 自定义XBPQ / JS / PY / 模块包都塞进同一个文件，换设备时不用再逐个导。
  final extras = await collectBackupExtras(repository);
  return store.exportBackup(modules: modules, extras: extras);
}

Future<String?> exportBackupFile(BuildContext context, LocalStore store) async {
  final content = await _fullBackupContent(context, store);
  final saved = await FilePicker.saveFile(
    fileName:
        '$appSlug-backup-${DateTime.now().toIso8601String().substring(0, 10)}.json',
    bytes: Uint8List.fromList(utf8.encode(content)),
    mimeType: 'application/json',
  );
  return saved == null ? null : '备份已保存';
}

Future<String?> exportBackupWebDav(
  BuildContext context,
  LocalStore store,
) async {
  final controller = AppScope.of(context).webDavSync;
  if (controller == null || !controller.configured) {
    throw const FormatException('请先在 WebDAV 云同步里配置服务器');
  }
  final content = await _fullBackupContent(context, store);
  await controller.uploadBackup(webDavBackupFileName, content);
  return '全量备份已上传到 WebDAV';
}

Future<String?> _pickBackup() async {
  final file = await FilePicker.pickFile(
    type: FileType.custom,
    allowedExtensions: ['json'],
  );
  if (file == null) return null;
  final size = await file.length();
  if (size == null || size > backupSizeLimit) {
    throw const FormatException('备份文件过大或无法读取');
  }
  return utf8.decode(await file.readAsBytes());
}

String _backupSummary(Map<String, dynamic> data) {
  final modules = (data['modules'] as List?)?.length ?? 0;
  final extras = <String>[
    if (data['customSources'] is String) '自定义XBPQ',
    if (data['jsSources'] is Map) 'JS 脚本',
    if (data['pySources'] is Map) 'PY 脚本',
    if (data['moduleArchive'] is String) '模块包',
    if (data['music'] is Map) '听歌音源与记录',
  ];
  return [
    '包含 ${(data['profiles'] as List).length} 个用户${modules > 0 ? '、$modules 个模块' : ''}'
        '${extras.isEmpty ? '' : '、${extras.join('、')}'}。',
    '将替换本机的用户、追剧、观看记录、设置、自定义XBPQ、脚本源与听歌音源/歌单/最近播放；已下载视频保留。',
    '恢复后使用备份内的管理员密码登录${modules > 0 ? '，模块已随备份保存可直接安装' : ''}。',
  ].join();
}

Future<String?> _applyRestoredContent(
  BuildContext context,
  LocalStore store,
  String content, {
  required String title,
  required String message,
  String action = '恢复',
}) async {
  final data = store.validateBackup(content);
  if (!context.mounted) return null;
  final accepted = await _confirm(
    context,
    title: title,
    message: message,
    action: action,
  );
  if (accepted != true || !context.mounted) return null;
  final repository = AppScope.of(context).repository;
  final navigator = Navigator.of(context);
  final messenger = ScaffoldMessenger.of(context);
  await store.importBackup(content);
  refreshMusicStore();
  // 设置里的偏好（播放器 / 侧栏 / 老板键）由 store 写回，老板键还要重新注册。
  if (_restoredBossKey(data)) {
    try {
      await restoreBossKey();
    } catch (_) {}
  }
  final report = await applyBackupExtras(repository, store, data);
  navigator.popUntil((route) => route.isFirst);
  _notifyRestored(messenger, report);
  return null;
}

Future<String?> restoreBackupFile(
  BuildContext context,
  LocalStore store,
) async {
  final content = await _pickBackup();
  if (content == null || !context.mounted) return null;
  final data = store.validateBackup(content);
  if (!context.mounted) return null;
  return _applyRestoredContent(
    context,
    store,
    content,
    title: '恢复备份？',
    message: _backupSummary(data),
    action: '恢复',
  );
}

Future<String?> restoreBackupWebDav(
  BuildContext context,
  LocalStore store,
) async {
  final controller = AppScope.of(context).webDavSync;
  if (controller == null || !controller.configured) {
    throw const FormatException('请先在 WebDAV 云同步里配置服务器');
  }
  final content = await controller.downloadBackup(webDavBackupFileName);
  if (content == null || !context.mounted) {
    return 'WebDAV 上还没有全量备份文件，请先导出';
  }
  final data = store.validateBackup(content);
  if (!context.mounted) return null;
  return _applyRestoredContent(
    context,
    store,
    content,
    title: '从 WebDAV 恢复全量备份？',
    message: _backupSummary(data),
    action: '恢复',
  );
}

Future<String?> recoverBackupFile(
  BuildContext context,
  LocalStore store,
) async {
  final content = await _pickBackup();
  if (content == null || !context.mounted) return null;
  final data = store.validateBackup(content);
  final accepted = await _confirm(
    context,
    title: '从备份恢复用户与记录？',
    message: '将使用这份备份替换损坏的用户配置、追剧、观看记录、偏好设置、自定义XBPQ、脚本源与听歌音源/歌单/最近播放；已下载视频保留。建议先导出原始配置。',
    action: '继续恢复',
  );
  if (accepted != true || !context.mounted) return null;
  final repository = AppScope.of(context).repository;
  final navigator = Navigator.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final ok = await showPasswordDialog(
    context,
    title: '验证管理员',
    helper: '原配置或备份中的管理员密码',
    onSubmit: (pin) => store.recoverBackup(content, pin: pin),
  );
  if (!ok) return null;
  refreshMusicStore();
  if (_restoredBossKey(data)) {
    try {
      await restoreBossKey();
    } catch (_) {}
  }
  final report = await applyBackupExtras(repository, store, data);
  navigator.popUntil((route) => route.isFirst);
  _notifyRestored(messenger, report);
  return null;
}

Future<String?> exportRecoveryFile(LocalStore store) async {
  final content = await store.exportRecoveryData();
  final saved = await FilePicker.saveFile(
    fileName: '$appSlug-recovery.json',
    bytes: Uint8List.fromList(utf8.encode(content)),
    mimeType: 'application/json',
  );
  return saved == null ? null : '原始配置已保存';
}

bool _restoredBossKey(Map<String, dynamic> data) =>
    data['preferences'] is Map &&
    (data['preferences'] as Map)['bossKey'] is String;

/// 恢复完成后统一提示：成功项报个数，失败项只挑前两条展开，避免刷屏。
void _notifyRestored(
  ScaffoldMessengerState messenger,
  BackupExtrasReport report,
) {
  final parts = <String>[
    if (report.customSources > 0) '${report.customSources} 个自定义XBPQ',
    if (report.scripts > 0) '${report.scripts} 个脚本源',
    if (report.modules > 0) '${report.modules} 个模块',
  ];
  final text = report.ok
      ? ['备份已恢复', if (parts.isNotEmpty) '，已还原${parts.join('、')}', '。'].join()
      : [
          '备份已恢复，但有 ${report.failures.length} 项没还原：',
          report.failures.take(2).join('；'),
          if (report.failures.length > 2) ' 等',
          parts.isEmpty ? '' : '（已还原${parts.join('、')}）',
        ].join();
  messenger.showSnackBar(SnackBar(content: Text(text)));
}

Future<bool?> _confirm(
  BuildContext context, {
  required String title,
  required String message,
  required String action,
}) => showDialog<bool>(
  context: context,
  builder: (context) => AlertDialog(
    title: Text(title),
    content: Text(message),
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
          child: Text(action),
        ),
      ),
    ],
  ),
);
