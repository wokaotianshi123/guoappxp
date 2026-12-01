import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../../core_bridge.dart';
import '../app_scope.dart';

/// iDuanJu 插件账号入口：扫码登录或网页登录，登录态存在插件 Cookie 罐里。
///
/// 红果、爱果这类插件把 `permissions.login` 与账号函数写进清单，宿主负责
/// 调 `authQrStart` / `authQrPoll` / `accountProfile`，网页登录则把内嵌
/// 浏览器里拿到的 Cookie 交回核心（`idjImportCookies`）。
class IdjAccountButton extends StatefulWidget {
  const IdjAccountButton({
    super.key,
    required this.source,
    required this.sourceName,
    required this.admin,
    this.revision = 0,
    this.style,
  });

  final String source;
  final String sourceName;
  final bool admin;
  final int revision;
  final ButtonStyle? style;

  @override
  State<IdjAccountButton> createState() => _IdjAccountButtonState();
}

class _IdjAccountButtonState extends State<IdjAccountButton> {
  Map<String, dynamic> _info = const {};
  bool _busy = false;

  AppRepository get _repository => AppScope.of(context).repository;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void didUpdateWidget(IdjAccountButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source != widget.source ||
        oldWidget.revision != widget.revision) {
      _load();
    }
  }

  Future<void> _load() async {
    final source = widget.source;
    try {
      final info = await _repository.idjAccountInfo(source);
      if (mounted && widget.source == source) setState(() => _info = info);
    } catch (_) {}
  }

  Future<void> _open() async {
    if (_busy || !widget.admin) return;
    final changed = await showIdjAccountDialog(
      context,
      source: widget.source,
      sourceName: widget.sourceName,
    );
    if (changed == true) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final profile = _info['profile'];
    final loggedIn =
        profile is Map && profile['loggedIn'] == true;
    final nickname = profile is Map ? '${profile['nickname'] ?? ''}'.trim() : '';
    final label = loggedIn && nickname.isNotEmpty
        ? nickname
        : widget.admin
        ? '登录账号'
        : '需登录';
    return FilledButton.tonalIcon(
      style: widget.style,
      onPressed: widget.admin ? _open : null,
      icon: Icon(loggedIn ? Icons.verified_user : Icons.login_rounded),
      label: Text(label),
    );
  }
}

/// 打开账号页；返回 true 表示登录态发生了变化。
Future<bool?> showIdjAccountDialog(
  BuildContext context, {
  required String source,
  required String sourceName,
}) => showDialog<bool>(
  context: context,
  barrierDismissible: false,
  builder: (_) => _IdjAccountDialog(source: source, sourceName: sourceName),
);

class _IdjAccountDialog extends StatefulWidget {
  const _IdjAccountDialog({required this.source, required this.sourceName});

  final String source;
  final String sourceName;

  @override
  State<_IdjAccountDialog> createState() => _IdjAccountDialogState();
}

class _IdjAccountDialogState extends State<_IdjAccountDialog> {
  Map<String, dynamic> _info = const {};
  Map<String, dynamic> _profile = const {};
  bool _loading = true;
  bool _busy = false;
  bool _dirty = false;
  String? _error;
  String _status = '';

  String _qrToken = '';
  Object? _qrExtra;
  Uint8List? _qrImage;
  String _qrUrl = '';
  Timer? _poll;

  AppRepository get _repository => AppScope.of(context).repository;

  bool get _supported => _info['login'] == true;
  bool get _qrSupported => _info['qr'] == true;
  String get _loginUrl => '${_info['loginUrl'] ?? ''}'.trim();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load(autostart: true);
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _load({bool autostart = false}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final info = await _repository.idjAccountInfo(widget.source);
      if (!mounted) return;
      setState(() {
        _info = info;
        final profile = info['profile'];
        _profile = profile is Map ? Map<String, dynamic>.from(profile) : const {};
        _loading = false;
      });
      if (autostart &&
          _profile['loggedIn'] != true &&
          _supported &&
          _qrSupported) {
        await _startQr();
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  bool get _loggedIn => _profile['loggedIn'] == true;

  Future<void> _startQr() async {
    _poll?.cancel();
    setState(() {
      _busy = true;
      _error = null;
      _status = '正在获取登录二维码…';
      _qrImage = null;
      _qrUrl = '';
      _qrToken = '';
    });
    try {
      final result = await _repository.idjAccountAction(widget.source, 'qrStart');
      if (!mounted) return;
      final image = '${result['qrImage'] ?? ''}'.trim();
      setState(() {
        _busy = false;
        _qrToken = '${result['token'] ?? ''}';
        _qrExtra = result['extra'];
        _qrUrl = '${result['qrUrl'] ?? ''}'.trim();
        if (image.isNotEmpty) {
          final raw = image.contains('base64,')
              ? image.substring(image.indexOf('base64,') + 7)
              : image;
          try {
            _qrImage = base64Decode(raw);
          } catch (_) {
            _qrImage = null;
          }
        }
        if (_qrToken.isEmpty && _qrImage == null && _qrUrl.isEmpty) {
          _status = '插件没有返回二维码';
        } else if (_qrImage == null && _qrUrl.isNotEmpty) {
          _status = '请在手机浏览器打开二维码链接：$_qrUrl';
        } else {
          _status = '请用对应 App 扫码登录';
        }
      });
      if (_qrToken.isNotEmpty) {
        _poll = Timer.periodic(const Duration(milliseconds: 1600), (_) {
          _pollOnce();
        });
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = '';
        _error = '$error';
      });
    }
  }

  Future<void> _pollOnce() async {
    if (_busy || !mounted || _qrToken.isEmpty) return;
    _busy = true;
    try {
      final result = await _repository.idjAccountAction(
        widget.source,
        'qrPoll',
        {'token': _qrToken, 'extra': _qrExtra},
      );
      if (!mounted) return;
      final status = '${result['status'] ?? ''}'.toLowerCase();
      switch (status) {
        case 'confirmed':
          _poll?.cancel();
          final profile = result['profile'];
          setState(() {
            _busy = false;
            _dirty = true;
            _status = '';
            if (profile is Map) {
              _profile = Map<String, dynamic>.from(profile);
            } else {
              _profile = const {'loggedIn': true};
            }
          });
          await _load();
          return;
        case 'expired':
          _poll?.cancel();
          setState(() {
            _busy = false;
            _status = '二维码已过期';
          });
          return;
        case 'scanned':
          setState(() => _status = '已扫码，请在手机上确认');
          break;
        case 'waiting':
          break;
        default:
          final message = '${result['message'] ?? ''}'.trim();
          if (message.isNotEmpty) setState(() => _status = message);
      }
      if (mounted) setState(() => _busy = false);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = '等待扫码…（$error）';
      });
    }
  }

  Future<void> _webLogin() async {
    final url = _loginUrl;
    if (url.isEmpty) {
      setState(() => _error = '插件没有声明登录页');
      return;
    }
    final cookies = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => _PluginLoginWebView(
          url: url,
          title: '${widget.sourceName} 登录',
        ),
      ),
    );
    if (!mounted || cookies == null || cookies.trim().isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
      _status = '正在导入登录状态…';
    });
    try {
      final profile = await _repository.idjImportCookies(
        widget.source,
        url,
        cookies,
      );
      if (!mounted) return;
      setState(() {
        _busy = false;
        _dirty = true;
        _status = profile['loggedIn'] == true
            ? ''
            : '网页已打开，但没有读到登录态；请确认网页里已登录后再点「完成登录」';
        if (profile['loggedIn'] == true) _profile = profile;
      });
      if (profile['loggedIn'] == true) await _load();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = '';
        _error = '$error';
      });
    }
  }

  Future<void> _logout() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _repository.idjAccountAction(widget.source, 'logout');
      if (!mounted) return;
      setState(() {
        _busy = false;
        _dirty = true;
        _status = '';
        _profile = const {'loggedIn': false};
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = '$error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final name = '${_profile['nickname'] ?? ''}'.trim();
    final subtitle = '${_profile['subtitle'] ?? ''}'.trim();
    final avatar = '${_profile['avatar'] ?? ''}'.trim();
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(_dirty);
      },
      child: AlertDialog(
        title: Text(widget.sourceName),
        content: SizedBox(
          width: 360,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_loading)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (!_supported)
                  Text('这个插件没有声明账号能力，无法登录。')
                else if (_loggedIn) ...[
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: avatar.isEmpty
                        ? const CircleAvatar(child: Icon(Icons.person))
                        : CircleAvatar(
                            backgroundImage: NetworkImage(avatar),
                          ),
                    title: Text(name.isEmpty ? '已登录' : name),
                    subtitle: subtitle.isEmpty ? null : Text(subtitle),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '登录态保存在本机插件的 Cookie 里，退出会同时清空插件 Cookie 与存储。',
                    style: theme.textTheme.bodySmall,
                  ),
                ] else ...[
                  if (_qrImage != null)
                    Center(
                      child: Container(
                        color: Colors.white,
                        padding: const EdgeInsets.all(8),
                        child: Image.memory(
                          _qrImage!,
                          width: 220,
                          height: 220,
                          fit: BoxFit.contain,
                          gaplessPlayback: true,
                        ),
                      ),
                    ),
                  if (_status.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(_status, textAlign: TextAlign.center),
                    ),
                  if (_qrSupported) ...[
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _startQr,
                      icon: const Icon(Icons.qr_code_2),
                      label: const Text('刷新二维码'),
                    ),
                  ],
                  if (_loginUrl.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _webLogin,
                      icon: const Icon(Icons.public),
                      label: const Text('在网页中登录'),
                    ),
                  ],
                  if (!_qrSupported && _loginUrl.isEmpty)
                    Text('这个插件既没有扫码也没有登录页，无法登录。'),
                ],
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(
                      _error!,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          if (_loggedIn)
            TextButton(
              onPressed: _busy ? null : _logout,
              child: const Text('退出登录'),
            ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(_dirty),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }
}

/// 独立的内嵌浏览器登录页：用户在网页里完成登录，点右上角把 Cookie 交回去。
class _PluginLoginWebView extends StatefulWidget {
  const _PluginLoginWebView({required this.url, required this.title});

  final String url;
  final String title;

  @override
  State<_PluginLoginWebView> createState() => _PluginLoginWebViewState();
}

class _PluginLoginWebViewState extends State<_PluginLoginWebView> {
  bool _reading = false;
  String _address = '';

  Future<void> _finish() async {
    if (_reading) return;
    _reading = true;
    try {
      final manager = CookieManager.instance();
      final target = _address.isEmpty ? widget.url : _address;
      final cookies = await manager.getCookies(url: WebUri(target));
      final text = cookies
          .where((cookie) => cookie.name.isNotEmpty)
          .map((cookie) => '${cookie.name}=${cookie.value}')
          .join('; ');
      if (mounted) Navigator.of(context).pop(text);
    } catch (_) {
      if (mounted) Navigator.of(context).pop('');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          TextButton(
            onPressed: _finish,
            child: const Text('完成登录'),
          ),
        ],
      ),
      body: InAppWebView(
        initialUrlRequest: URLRequest(url: WebUri(widget.url)),
        initialSettings: InAppWebViewSettings(
          javaScriptEnabled: true,
          thirdPartyCookiesEnabled: true,
          mediaPlaybackRequiresUserGesture: false,
          supportMultipleWindows: false,
          userAgent:
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/150.0.0.0 Safari/537.36',
        ),
        onLoadStop: (controller, address) {
          if (address == null) return;
          setState(() => _address = address.toString());
        },
      ),
    );
  }
}
