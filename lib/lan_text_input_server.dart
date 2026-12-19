import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

const _maxBodyBytes = 32 * 1024;

bool _isPrivateIpv4(String address) {
  final parts = address.split('.');
  if (parts.length != 4) return false;
  final octets = [for (final part in parts) int.tryParse(part)];
  if (octets.any((value) => value == null || value < 0 || value > 255)) {
    return false;
  }
  final a = octets[0]!;
  final b = octets[1]!;
  if (a == 10) return true;
  if (a == 172 && b >= 16 && b <= 31) return true;
  if (a == 192 && b == 168) return true;
  return false;
}

Future<List<String>> _localLanAddresses() async {
  final interfaces = await NetworkInterface.list(
    type: InternetAddressType.IPv4,
    includeLoopback: false,
    includeLinkLocal: false,
  );
  final preferred = <String>[];
  final fallback = <String>[];
  for (final interface in interfaces) {
    for (final address in interface.addresses) {
      final host = address.address;
      if (host.startsWith('169.254.') || host.startsWith('127.')) continue;
      if (_isPrivateIpv4(host)) {
        if (!preferred.contains(host)) preferred.add(host);
      } else if (!fallback.contains(host)) {
        fallback.add(host);
      }
    }
  }
  return [...preferred, ...fallback];
}

/// 电视端链接输入用的局域网回填页：电视展示二维码，手机/电脑通过浏览器
/// 输入长链接后发送回来，避免用遥控器逐个字符输入。
class LanTextInputServer {
  LanTextInputServer._(
    this._server,
    this.token,
    this.addresses,
    this.title,
    this.prompt,
    this.initial,
  ) {
    _server.listen(_handle, onError: (_, _) {});
  }

  final HttpServer _server;
  final String token;
  final List<String> addresses;
  final String title;
  final String prompt;
  final String initial;
  final _received = Completer<String>();
  var _closed = false;

  int get port => _server.port;

  Future<String> get received => _received.future;

  List<String> get urls => [
    for (final host in addresses) 'http://$host:$port/$token/',
  ];

  static Future<LanTextInputServer> start({
    required String title,
    required String prompt,
    String initial = '',
    Future<List<String>> Function()? resolveAddresses,
    InternetAddress? bindAddress,
  }) async {
    final addresses = await (resolveAddresses ?? _localLanAddresses)();
    final server = await HttpServer.bind(
      bindAddress ?? InternetAddress.anyIPv4,
      0,
    );
    final token = _randomToken();
    return LanTextInputServer._(
      server,
      token,
      addresses,
      title,
      prompt,
      initial,
    );
  }

  static String _randomToken() {
    final random = Random.secure();
    return List.generate(
      12,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _server.close(force: true);
  }

  Future<void> _handle(HttpRequest request) async {
    try {
      final segments = request.uri.pathSegments
          .where((segment) => segment.isNotEmpty)
          .toList();
      if (segments.isEmpty || segments.first != token) {
        await _respond(request, HttpStatus.notFound, '页面不存在');
        return;
      }
      final route = segments.length == 1 ? '' : segments.sublist(1).join('/');
      if (request.method == 'GET' && route.isEmpty) {
        await _respond(
          request,
          HttpStatus.ok,
          _pageHtml(token, title, prompt, initial),
          contentType: ContentType.html,
        );
        return;
      }
      if (request.method == 'POST' && route == 'submit') {
        await _handleSubmit(request);
        return;
      }
      await _respond(request, HttpStatus.methodNotAllowed, '不支持的请求');
    } catch (_) {
      try {
        await _respond(request, HttpStatus.internalServerError, '处理失败，请重试');
      } catch (_) {}
    }
  }

  Future<void> _handleSubmit(HttpRequest request) async {
    if (_received.isCompleted) {
      await _respond(request, HttpStatus.conflict, '已发送，请在电视上查看');
      return;
    }
    final bytes = await _readLimited(request, _maxBodyBytes);
    if (bytes == null) {
      await _respond(request, HttpStatus.requestEntityTooLarge, '内容过大');
      return;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(bytes));
    } catch (_) {
      await _respond(request, HttpStatus.badRequest, '提交格式无效');
      return;
    }
    final text = decoded is Map && decoded['text'] is String
        ? (decoded['text'] as String).trim()
        : '';
    if (text.isEmpty) {
      await _respond(request, HttpStatus.badRequest, '内容不能为空');
      return;
    }
    if (!_received.isCompleted) _received.complete(text);
    await _respond(
      request,
      HttpStatus.ok,
      _jsonMessage('已发送到电视，请在电视上确认导入'),
      contentType: ContentType.json,
    );
  }

  Future<List<int>?> _readLimited(HttpRequest request, int limit) async {
    final buffer = BytesBuilder(copy: false);
    await for (final chunk in request) {
      if (buffer.length + chunk.length > limit) return null;
      buffer.add(chunk);
    }
    return buffer.takeBytes();
  }

  Future<void> _respond(
    HttpRequest request,
    int status,
    String body, {
    ContentType? contentType,
  }) async {
    request.response
      ..statusCode = status
      ..headers.contentType = contentType ?? ContentType.text
      ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
      ..write(body);
    await request.response.close();
  }
}

String _escapeHtml(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&#39;');

String _pageHtml(String token, String title, String prompt, String initial) {
  final safeTitle = _escapeHtml(title);
  final safePrompt = _escapeHtml(prompt);
  final safeInitial = _escapeHtml(initial);
  return '''<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>$safeTitle</title>
<style>
*{box-sizing:border-box}
body{margin:0;padding:24px 16px;font:16px/1.5 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif;background:#f5f5f7;color:#1d1d1f}
main{max-width:460px;margin:0 auto;display:grid;gap:16px}
h1{margin:0;font-size:22px}
.card{background:#fff;border-radius:16px;padding:18px;box-shadow:0 1px 4px rgba(0,0,0,.06);display:grid;gap:12px}
label{display:grid;gap:6px;font-size:14px;font-weight:500}
textarea{width:100%;padding:12px;border:1px solid #d2d2d7;border-radius:10px;font-size:15px;background:#fff;resize:vertical;font-family:ui-monospace,SFMono-Regular,Menlo,monospace}
button{width:100%;padding:12px;border:0;border-radius:10px;background:#0071e3;color:#fff;font-size:15px;font-weight:600;cursor:pointer}
button:disabled{opacity:.5;cursor:default}
#msg{min-height:24px;font-size:14px;color:#0071e3}
#msg.err{color:#d70015}
.hint{margin:0;font-size:13px;color:#6e6e73}
</style>
</head>
<body>
<main>
<h1>$safeTitle</h1>
<p class="hint">$safePrompt</p>
<form id="form" class="card">
<label>内容
<textarea id="text" rows="6" spellcheck="false" autocapitalize="off" autocomplete="off" placeholder="粘贴或输入链接">$safeInitial</textarea>
</label>
<button id="submit" type="submit">发送到电视</button>
</form>
<div id="msg" role="status"></div>
</main>
<script>
const base = '/$token/';
const form = document.getElementById('form');
const btn = document.getElementById('submit');
const msg = document.getElementById('msg');
function setMsg(text, err) {
  msg.textContent = text;
  msg.className = err ? 'err' : '';
}
form.onsubmit = async (e) => {
  e.preventDefault();
  const text = document.getElementById('text').value.trim();
  if (!text) return setMsg('请先输入内容', true);
  btn.disabled = true;
  try {
    const response = await fetch(base + 'submit', {
      method: 'POST',
      headers: {'Content-Type': 'application/json'},
      body: JSON.stringify({text}),
    });
    const data = await response.json().catch(() => ({}));
    if (!response.ok) throw new Error(data.error || '发送失败，请重试');
    setMsg(data.message || '已发送到电视，请在电视上确认导入', false);
  } catch (error) {
    btn.disabled = false;
    setMsg(error.message || '发送失败，请重试', true);
  }
};
</script>
</body>
</html>''';
}

String _jsonMessage(String message) => jsonEncode({'message': message});
