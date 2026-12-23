import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../local_store.dart';
import '../../portable_data.dart';
import '../app_scope.dart';
import '../users/password_dialog.dart';
import '../widgets/focus_ring.dart';
import '../widgets/group_card.dart';
import 'settings_rows.dart';
import 'storage_view.dart';

class DataCard extends StatefulWidget {
  const DataCard({super.key, required this.store, required this.onCleared});
  final LocalStore store;
  final VoidCallback onCleared;

  @override
  State<DataCard> createState() => _DataCardState();
}

class _DataCardState extends State<DataCard> {
  int? _cacheBytes;
  bool _clearing = false;
  bool _loaded = false;
  String _cachePath = '';
  String _savedCacheDirectory = '';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loaded) return;
    _loaded = true;
    _measure();
  }

  Future<void> _measure() async {
    final saved =
        widget.store.preferences.getString(cacheDirectorySetting)?.trim() ?? '';
    final repository = AppScope.of(context).repository;
    final path = await appCacheDirectory().catchError((Object _) => '');
    final bytes = await repository.cacheBytes().catchError((Object _) => -1);
    if (mounted) {
      setState(() {
        _cacheBytes = bytes;
        _cachePath = path;
        _savedCacheDirectory = saved;
      });
    }
  }

  void _toast(String message) => ScaffoldMessenger.of(
    context,
  ).showSnackBar(SnackBar(content: Text(message)));

  Future<void> _clearCache() async {
    setState(() => _clearing = true);
    final messenger = ScaffoldMessenger.of(context);
    await saveSetting(context, () async {
      await AppScope.of(context).repository.clearCache();
      PaintingBinding.instance.imageCache
        ..clear()
        ..clearLiveImages();
      messenger.showSnackBar(const SnackBar(content: Text('缓存已清理')));
    });
    if (!mounted) return;
    setState(() => _clearing = false);
    widget.onCleared();
    await _measure();
  }

  Future<void> _pickCacheDirectory() async {
    final target0 = await FilePicker.getDirectoryPath(dialogTitle: '选择缓存目录');
    if (target0 == null || !mounted) return;
    final target = p.normalize(p.absolute(target0));
    final repository = AppScope.of(context).repository;
    final support = (await getApplicationSupportDirectory()).path;
    final downloads = await repository.downloadDirectory().catchError(
      (Object _) => '',
    );
    bool covers(String root) =>
        root.isNotEmpty && (p.equals(target, root) || p.isWithin(target, root));
    if (!mounted) return;
    if (covers(support) || covers(downloads)) {
      _toast('不能选择包含应用数据或下载内容的目录');
      return;
    }
    try {
      final probe = File(
        p.join(
          target,
          '.guoapp-write-${DateTime.now().microsecondsSinceEpoch}',
        ),
      );
      await probe.writeAsString('', flush: true);
      await probe.delete();
    } on FileSystemException {
      if (mounted) _toast('此目录无法写入，请换一个目录');
      return;
    }
    if (!mounted) return;
    await saveSetting(context, () async {
      await widget.store.preferences.setString(cacheDirectorySetting, target);
    });
    if (!mounted) return;
    setState(() => _savedCacheDirectory = target);
    _toast('缓存目录已更改，重启应用后生效；旧缓存可在「清理缓存」中释放');
  }

  Future<void> _resetCacheDirectory() async {
    await saveSetting(context, () async {
      await widget.store.preferences.remove(cacheDirectorySetting);
    });
    if (!mounted) return;
    setState(() => _savedCacheDirectory = '');
    _toast('已恢复默认缓存目录，重启应用后生效');
  }

  Future<void> _deleteAll() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除全部数据？'),
        content: const Text(
          '将删除所有用户、追剧、观看记录、设置、已安装模块、缓存和已下载的视频，无法恢复。已导出到相册的视频保留。完成后应用会退出。',
        ),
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
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.error,
                foregroundColor: Theme.of(context).colorScheme.onError,
              ),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('删除'),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final store = widget.store;
    if (store.adminProtected &&
        !await showPasswordDialog(
          context,
          title: '验证管理员',
          onSubmit: store.verifyAdmin,
        )) {
      return;
    }
    if (!mounted) return;
    final repository = AppScope.of(context).repository;
    final navigator = Navigator.of(context, rootNavigator: true);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => const PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            spacing: 20,
            children: [
              CircularProgressIndicator(),
              Expanded(child: Text('正在删除，请保持应用运行…')),
            ],
          ),
        ),
      ),
    );
    List<String> leftover;
    try {
      leftover = await store.eraseAll(repository.deleteAllData);
    } catch (failure) {
      navigator.pop();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$failure')));
      }
      return;
    }
    navigator.pop();
    if (leftover.isEmpty && !Platform.isIOS) exit(0);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: const Text('数据已删除'),
          content: SelectableText(
            [
              if (leftover.isNotEmpty)
                '以下文件没能删除，请退出后手动删除：\n${leftover.join('\n')}',
              if (Platform.isIOS) '请从后台划掉应用后重新打开。',
            ].join('\n\n'),
          ),
          actions: [
            if (!Platform.isIOS)
              FilledButton(
                autofocus: true,
                onPressed: () => exit(0),
                child: const Text('退出应用'),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final admin = widget.store.profile.admin;
    final bytes = _cacheBytes;
    final pending =
        _savedCacheDirectory.isNotEmpty && _savedCacheDirectory != _cachePath;
    return SettingsCard(
      children: [
        if (desktopPlatform && _cachePath.isNotEmpty)
          SettingsTile(
            title: '缓存目录',
            subtitle: pending
                ? '$_cachePath\n已改为 $_savedCacheDirectory，重启应用后生效'
                : _cachePath,
            trailing: FocusRing(
              radius: 999,
              child: IconButton(
                tooltip: '复制路径',
                onPressed: () =>
                    Clipboard.setData(ClipboardData(text: _cachePath)),
                icon: const Icon(Icons.copy_rounded),
              ),
            ),
          ),
        if (desktopPlatform) ...[
          SettingsTile(
            title: '更改缓存目录',
            subtitle: '海报、目录和榜单缓存改存到这里，重启应用后生效',
            enabled: !_clearing,
            onTap: _pickCacheDirectory,
          ),
          if (_savedCacheDirectory.isNotEmpty)
            SettingsTile(
              title: '恢复默认缓存目录',
              subtitle: pending ? '重启应用后生效' : '正在使用自定义目录',
              enabled: !_clearing,
              onTap: _resetCacheDirectory,
            ),
        ],
        SettingsTile(
          title: '清理缓存',
          subtitle: [
            if (bytes != null) '已用 ${storageSize(bytes)}',
            '海报、目录和榜单会重新加载',
          ].join(' · '),
          enabled: !_clearing,
          onTap: _clearCache,
        ),
        SettingsTile(
          title: '删除全部数据',
          subtitle: admin ? '删除用户、记录、设置、模块、缓存和已下载的视频，完成后退出应用' : '需要管理员',
          enabled: admin,
          onTap: _deleteAll,
        ),
      ],
    );
  }
}
