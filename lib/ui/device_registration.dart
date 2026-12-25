import 'dart:async';

import 'package:flutter/material.dart';

import '../core_bridge.dart';
import '../local_store.dart';
import '../models.dart';
import 'app_scope.dart';
import 'settings/settings_page.dart';
import 'widgets/focus_ring.dart';

var _devicesReady = false;

class DeviceRegistrationGate extends StatefulWidget {
  const DeviceRegistrationGate({
    super.key,
    required this.store,
    required this.child,
  });
  final LocalStore store;
  final Widget child;

  @override
  State<DeviceRegistrationGate> createState() => _DeviceRegistrationGateState();
}

class _DeviceRegistrationGateState extends State<DeviceRegistrationGate> {
  @override
  void initState() {
    super.initState();
    if (!_devicesReady) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _open());
    }
  }

  Future<void> _open() async {
    if (!mounted) return;
    final repository = AppScope.of(context).repository;
    final pending = <SourceSite>[
      for (final site in SourceSite.values.where((site) => site.devices))
        if (!await repository.sourceDevices(site.id).catchError((_) => false))
          site,
    ];
    var ready = pending.isEmpty;
    if (!ready && mounted) {
      ready =
          await showDialog<bool>(
            context: context,
            barrierDismissible: false,
            builder: (_) => _RegistrationDialog(
              repository: repository,
              store: widget.store,
              sources: pending,
            ),
          ) ??
          false;
    }
    if (ready && mounted) setState(() => _devicesReady = true);
  }

  @override
  Widget build(BuildContext context) => _devicesReady
      ? widget.child
      : const Scaffold(body: Center(child: CircularProgressIndicator()));
}

class _RegistrationDialog extends StatefulWidget {
  const _RegistrationDialog({
    required this.repository,
    required this.store,
    required this.sources,
  });
  final AppRepository repository;
  final LocalStore store;
  final List<SourceSite> sources;

  @override
  State<_RegistrationDialog> createState() => _RegistrationDialogState();
}

class _RegistrationDialogState extends State<_RegistrationDialog> {
  static const _maxAttempts = 4;
  static const _backoffs = [
    Duration(milliseconds: 900),
    Duration(milliseconds: 1800),
    Duration(milliseconds: 3500),
  ];

  String? _error;
  int _attempt = 0;
  bool _running = false;

  @override
  void initState() {
    super.initState();
    unawaited(_register());
  }

  Future<void> _register() async {
    if (!mounted || _running) return;
    _running = true;
    String? error;
    try {
      for (var attempt = 1; attempt <= _maxAttempts; attempt++) {
        if (!mounted) return;
        if (attempt > 1) {
          setState(() => _error = null);
          await Future<void>.delayed(_backoffs[attempt - 2]);
          if (!mounted) return;
        }
        setState(() {
          _attempt = attempt;
          _error = null;
        });
        try {
          var ready = true;
          for (final site in widget.sources) {
            // 另一进程或后台请求可能已经注册成功，先查再注册，避免重复刷设备。
            final registered = await widget.repository.sourceDevices(site.id)
                .catchError((_) => false);
            if (registered == true) continue;
            ready =
                await widget.repository.sourceDevices(site.id, register: true) &&
                ready;
          }
          if (ready) {
            if (mounted) Navigator.pop(context, true);
            return;
          }
          error = '设备注册未完成，请重试';
        } catch (failure) {
          error = '$failure';
        }
      }
    } finally {
      _running = false;
    }
    if (mounted) {
      setState(() => _error = error ?? '设备注册未完成，请重试');
    }
  }

  Future<void> _openProxy() async {
    await openProxySettings(context, widget.store);
    if (mounted) await _register();
  }

  /// 注册失败时允许用户先进入应用，后台再补注册，避免网络异常把软件卡死。
  Future<void> _skip() async {
    final repository = widget.repository;
    final sources = widget.sources;
    unawaited(
      Future<void>.delayed(const Duration(seconds: 5)).then((_) async {
        for (final site in sources) {
          try {
            if (await repository.sourceDevices(site.id)) continue;
            await repository.sourceDevices(site.id, register: true);
          } catch (_) {
            // 后台补注册失败不影响已经进入应用的用户，下次启动会再试。
          }
        }
      }),
    );
    if (mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: Text(error == null ? '正在注册设备...' : '设备注册失败'),
        content: error == null
            ? Row(
                spacing: 16,
                children: [
                  const SizedBox.square(
                    dimension: 24,
                    child: CircularProgressIndicator(strokeWidth: 3),
                  ),
                  Flexible(
                    child: Text(
                      '正在注册${widget.sources.map((site) => site.name).join('、')}的设备（第 $_attempt/$_maxAttempts 次尝试），完成后自动进入',
                    ),
                  ),
                ],
              )
            : Text('$error\n\n已尝试 $_maxAttempts 次。可以直接重试，或在网络设置中修改代理后重试，也可以先进入应用（后台会继续尝试）。'),
        actions: error == null
            ? [
                TextButton(
                  onPressed: _skip,
                  child: const Text('跳过'),
                ),
              ]
            : [
                FocusRing(
                  radius: 20,
                  child: TextButton(
                    onPressed: _openProxy,
                    child: const Text('网络设置'),
                  ),
                ),
                FocusRing(
                  radius: 20,
                  child: TextButton(
                    onPressed: _skip,
                    child: const Text('跳过并进入'),
                  ),
                ),
                FocusRing(
                  radius: 20,
                  child: FilledButton(
                    autofocus: true,
                    onPressed: _register,
                    child: const Text('重试'),
                  ),
                ),
              ],
      ),
    );
  }
}
