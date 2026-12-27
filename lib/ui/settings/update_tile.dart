import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_device.dart';
import '../../app_update.dart';
import '../../portable_data.dart';
import '../widgets/focus_ring.dart';
import '../widgets/group_card.dart';

/// 设置 › 关于 里的「检查更新」。
///
/// 检查的是 GitHub Releases（wokaotianshi123/guoappxp）：有新版本就按当前
/// 平台与 ABI 挑安装包，下载链接依次尝试 GitHub 加速前缀，失败再直连。
/// 安卓包下完直接交给系统安装器，桌面端打开安装包，其它平台打开下载页。
enum _UpdateOfferAction { later, browser, install }

class UpdateCheckTile extends StatefulWidget {
  const UpdateCheckTile({super.key, required this.currentVersion});
  final String currentVersion;

  @override
  State<UpdateCheckTile> createState() => _UpdateCheckTileState();
}

class _UpdateCheckTileState extends State<UpdateCheckTile> {
  final _service = UpdateService();
  var _busy = false;
  UpdateCheck? _check;
  String? _error;

  String get _subtitle {
    if (_busy) return '正在检查更新…';
    if (_error case final error?) return error;
    if (_check case final check?) return check.message;
    return widget.currentVersion.isEmpty
        ? '当前版本未知，无法检查更新'
        : '当前版本 ${widget.currentVersion}，点击检查 GitHub 发布';
  }

  Future<void> _checkForUpdate() async {
    if (_busy || widget.currentVersion.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final check = await _service.check(
        currentVersion: widget.currentVersion,
        platform: defaultTargetPlatform,
        abi: await AppDevice.nativeAbi(),
        // Windows 便携版的 exe 旁边有 userdata 目录，只能下便携版 zip。
        portable: Platform.isWindows && portableDataPath != null,
      );
      if (!mounted) return;
      setState(() {
        _busy = false;
        _check = check;
      });
      switch (check.status) {
        case UpdateStatus.available:
          await _offerDownload(check);
        case UpdateStatus.upToDate || UpdateStatus.missingAsset:
          _notify(check.message);
        case UpdateStatus.failed:
          _notify(check.message);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = '检查更新失败：$error';
      });
      _notify('检查更新失败：$error');
    }
  }

  void _notify(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _offerDownload(UpdateCheck check) async {
    final asset = check.asset;
    if (asset == null) return;
    // iOS 只能打开发布页让用户自己侧载，不白下载上百 MB 的 ipa。
    final canInstall = !Platform.isIOS;
    final action = await showDialog<_UpdateOfferAction>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('发现新版本 ${check.latest}'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              Text('当前版本 ${check.current}。'),
              Text('安装包：${asset.name}（${formatUpdateSize(asset.size)}）'),
              if (check.digestChanged == true)
                const Text('这个安装包的 sha256 与上次下载的不同，是本版本重新出的包。'),
              Text(
                canInstall
                    ? '下载会依次尝试可用的 GitHub 加速前缀，全部失败后改用 GitHub 原链接。也可改用浏览器下载。'
                    : 'iOS 需要自己侧载 ipa，这里只打开发布页，也可用浏览器下载。',
              ),
              if (asset.sha256.isNotEmpty)
                Text(
                  'sha256：${asset.sha256}',
                  style: Theme.of(dialogContext).textTheme.bodySmall,
                ),
            ],
          ),
        ),
        actionsOverflowDirection: VerticalDirection.down,
        actions: [
          FocusRing(
            radius: 20,
            child: TextButton(
              onPressed: () =>
                  Navigator.pop(dialogContext, _UpdateOfferAction.later),
              child: const Text('稍后'),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton.tonalIcon(
              onPressed: () =>
                  Navigator.pop(dialogContext, _UpdateOfferAction.browser),
              icon: const Icon(Icons.open_in_browser_rounded, size: 18),
              label: const Text('用浏览器下载'),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton(
              autofocus: true,
              onPressed: () =>
                  Navigator.pop(dialogContext, _UpdateOfferAction.install),
              child: Text(canInstall ? '下载并安装' : '打开下载页'),
            ),
          ),
        ],
      ),
    );
    if (action == null || action == _UpdateOfferAction.later || !mounted)
      return;
    if (action == _UpdateOfferAction.browser) {
      try {
        await openUpdateAssetInBrowser(asset);
      } catch (error) {
        _notify('$error');
      }
      return;
    }
    if (!canInstall) {
      // iOS 装不了 ipa（需要电脑或侧载工具），只把发布页打开。
      try {
        await openUpdatePage();
      } catch (error) {
        _notify('$error');
      }
      return;
    }
    await _downloadAndInstall(check, asset);
  }

  Future<void> _downloadAndInstall(UpdateCheck check, UpdateAsset asset) async {
    final progress = ValueNotifier<(int, int)>((0, asset.size));
    final cancellation = UpdateDownloadCancellation();
    var confirming = false;
    Completer<void>? confirmDone;

    Future<void> requestCancel() async {
      if (confirming || cancellation.cancelled) return;
      confirming = true;
      final done = Completer<void>();
      confirmDone = done;
      final accepted = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('取消更新？'),
          content: const Text('升级包还在下载，取消后本次不会继续更新。'),
          actions: [
            FocusRing(
              radius: 20,
              child: TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('继续下载'),
              ),
            ),
            FocusRing(
              radius: 20,
              child: FilledButton(
                autofocus: true,
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('取消更新'),
              ),
            ),
          ],
        ),
      );
      confirming = false;
      if (accepted == true) cancellation.cancel();
      if (!done.isCompleted) done.complete();
      if (identical(confirmDone, done)) confirmDone = null;
    }

    final dialog = showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): () =>
              unawaited(requestCancel()),
        },
        child: Focus(
          autofocus: true,
          child: PopScope(
            canPop: false,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop) unawaited(requestCancel());
            },
            child: AlertDialog(
              title: Text('正在下载 ${asset.name}'),
              content: ValueListenableBuilder<(int, int)>(
                valueListenable: progress,
                builder: (context, value, _) {
                  final (received, total) = value;
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 12,
                    children: [
                      LinearProgressIndicator(
                        value: total > 0 ? received / total : null,
                      ),
                      Text(formatUpdateProgress(received, total)),
                      Text(
                        '依次尝试可用的 GitHub 加速前缀，全部失败后改用 GitHub 原链接。',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      Text(
                        '按返回键或 Esc 可取消更新。',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );

    File? file;
    Object? failure;
    var cancelled = false;
    try {
      file = await _service.download(
        asset,
        onProgress: (received, total) => progress.value = (received, total),
        cancel: cancellation,
      );
      if (cancellation.cancelled) {
        cancelled = true;
      } else {
        await _service.rememberDownloaded(check);
      }
    } catch (error) {
      if (cancellation.cancelled) {
        cancelled = true;
      } else {
        failure = error;
      }
    }
    // 下载恰好结束时用户可能正停在取消确认框上。先等确认框关闭，避免
    // pop 把确认框当成下载进度框关掉，留下一个关不掉的进度弹窗。
    final pendingConfirm = confirmDone;
    if (pendingConfirm != null) await pendingConfirm.future;
    if (cancellation.cancelled) cancelled = true;
    if (mounted) Navigator.of(context, rootNavigator: true).pop();
    await dialog;
    progress.dispose();
    if (!mounted) return;
    if (cancelled) {
      _notify('已取消更新');
      return;
    }
    if (failure != null) {
      _notify('下载失败：$failure');
      return;
    }
    await _install(file!);
  }

  Future<void> _install(File file) async {
    final portable = Platform.isWindows && portableDataPath != null;
    try {
      final outcome = await installUpdatePackage(file, portable: portable);
      _notify(switch (outcome) {
        UpdateInstallOutcome.installing => '已交给系统安装，完成后重新打开应用',
        UpdateInstallOutcome.manual =>
          portable
              ? '升级包已下载，解压后覆盖旧目录（userdata 保留即可继续使用）'
              : '升级包已下载，请在打开的页面里手动安装',
      });
    } catch (error) {
      _notify('升级包已下载到 ${file.path}，但$error');
    }
  }

  @override
  Widget build(BuildContext context) => SettingsTile(
    title: '检查更新',
    subtitle: _subtitle,
    enabled: !_busy && widget.currentVersion.isNotEmpty,
    trailing: _busy
        ? const SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : null,
    onTap: _busy ? null : _checkForUpdate,
  );
}
