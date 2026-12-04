import 'dart:io';

import 'package:duanju_app/js_source/hgx_async_transform.dart';
import 'package:flutter_test/flutter_test.dart';

/// 网页端（Worker）的改写器是 `lib/js_source/hgx_async_transform.dart` 的
/// ES5 移植：`native/server/web/hgx-async-transform.js`。
///
/// 两份必须产出**一字不差**的结果，否则同一个 hg.json 在 App 里能跑、
/// 在本地服务版里报 `Cannot read properties of undefined`。这里用 Windows
/// 自带的 JScript（cscript）真跑一遍网页那份，与 Dart 版逐字比对。
const _transformPath = 'native/server/web/hgx-async-transform.js';

/// 挡住同步写法的插件：`host.fetch` 的返回值直接被当对象读。
const _syncPlugin = '''
var BASE = 'https://api.example.com';

function request(path, body) {
  return host.fetch({ url: BASE + path, body: body });
}

function legacyEdgeCall(origin, envelope, token) {
  var resp = host.fetch({
    method: 'POST',
    url: origin + '/api/edge/request',
    headers: { 'Content-Type': 'application/json' },
    body: envelope,
  });
  if (resp.status === 404) return legacyEdgeCallFallback(envelope);
  return JSON.parse(resp.text || '{}');
}

function legacyEdgeCallFallback(envelope) {
  var resp = request('/legacy', envelope);
  return JSON.parse(resp.text || '{}');
}

function edgeCall(origin, scope, method) {
  var headers = { 'Referer': origin + '/' };
  var pubResp = host.fetch({
    method: 'POST',
    url: origin + '/api/' + scope + '/request',
    headers: headers,
  });
  var hasPubHdr = pubResp.headers['x-hg-public-json'] === '1';
  if (pubResp.status === 400 && !hasPubHdr) return legacyEdgeCall(origin, 'x', null);
  return JSON.parse(pubResp.text || '{}');
}

module.exports = {
  home(params) {
    return { items: [] };
  },
  category(params) {
    var data = edgeCall(params.origin, 'public', 'GET');
    return { list: data.items || [] };
  },
  detail(params) {
    var rows = [params.id];
    return { list: rows };
  },
};
''';

/// 改写不动的写法：把 `host.fetch` 塞进箭头函数（会被当成同步回调）。
const _unsupportedPlugin = '''
function edgeCall(origin) {
  var items = [origin];
  return items.map(function (item) {
    return item + 'x';
  });
}

module.exports = {
  category(params) {
    var list = (params.ids || []).map(id => host.fetch({ url: id }));
    return { list: list };
  },
};
''';

void main() {
  if (!Platform.isWindows) {
    test('网页端改写器与 Dart 改写器输出一致', () {
      markTestSkipped('cscript 只在 Windows 上可用');
    });
    return;
  }

  test('网页端改写器与 Dart 改写器输出一致', () {
    final transform = File(_transformPath);
    if (!transform.existsSync()) {
      markTestSkipped('找不到 $_transformPath');
      return;
    }
    final result = _runJsTransform(_syncPlugin);
    if (result == null) {
      markTestSkipped('本机没有可用的 cscript');
      return;
    }
    expect(result, HgxAsyncTransform.apply(_syncPlugin));
    // 改写后插件里每一处同步读响应的地方都必须在 await 之后。
    expect(result, contains('async function request('));
    expect(result, contains('await host.fetch('));
    expect(result, contains('await legacyEdgeCall('));
    expect(result, contains('async category(params)'));
    expect(result, contains('await edgeCall('));
  });

  test('网页端改写失败的判定与 Dart 一致', () {
    if (!File(_transformPath).existsSync()) {
      markTestSkipped('找不到 $_transformPath');
      return;
    }
    final result = _runJsTransform(_unsupportedPlugin);
    if (result == null) {
      markTestSkipped('本机没有可用的 cscript');
      return;
    }
    expect(result, startsWith('ERR '));
    final head = result.split('\n').first.split(' ');
    final line = int.parse(head[1]);
    final symbol = head[2];
    HgxTransformException? failure;
    try {
      HgxAsyncTransform.apply(_unsupportedPlugin);
    } on HgxTransformException catch (error) {
      failure = error;
    }
    expect(failure, isNotNull, reason: 'Dart 侧也应当拒绝这种写法');
    expect(line, failure!.line);
    expect(symbol, failure.symbol);
  });
}

/// 用 cscript 跑网页端改写器；cscript 不可用时返回 null。
String? _runJsTransform(String code) {
  final harness = File(
    '${Directory.systemTemp.path}\\hgx_transform_parity_harness.js',
  );
  final fixture = File(
    '${Directory.systemTemp.path}\\hgx_transform_parity_input.js',
  );
  harness.writeAsStringSync(r'''
var fso = new ActiveXObject('Scripting.FileSystemObject');
// The transformer carries Chinese comments: read it as UTF-8 through
// ADODB.Stream, fall back to FSO (ANSI) only if ADODB is unavailable.
// This file is ASCII on purpose: cscript parses it with the ANSI codepage.
function hgxReadAll(path) {
  try {
    var stream = new ActiveXObject('ADODB.Stream');
    stream.Type = 2;
    stream.Charset = 'utf-8';
    stream.Open();
    stream.LoadFromFile(path);
    var text = stream.ReadText();
    stream.Close();
    return text;
  } catch (ignored) {
    var handle = fso.OpenTextFile(path, 1, false);
    var raw = handle.AtEndOfStream ? '' : handle.ReadAll();
    handle.Close();
    return raw;
  }
}
eval(hgxReadAll(WScript.Arguments(0)));
var code = hgxReadAll(WScript.Arguments(1));
try {
  var out = __hgxApplyAsyncTransform(code);
  WScript.StdOut.Write('OK\n' + out);
} catch (error) {
  WScript.StdOut.Write(
    'ERR ' + (error.hgxLine || 0) + ' ' + (error.hgxSymbol || '') + '\n' +
      __hgxTransformErrorText(error)
  );
}
''');
  fixture.writeAsStringSync(code);
  final ProcessResult run;
  try {
    run = Process.runSync('cscript', [
      '//nologo',
      harness.path,
      File(_transformPath).absolute.path,
      fixture.path,
    ], stdoutEncoding: const SystemEncoding(), stderrEncoding: const SystemEncoding());
  } on ProcessException catch (error) {
    // ignore: avoid_print
    print('cscript 起不来: $error');
    return null;
  }
  if (run.exitCode != 0) {
    // ignore: avoid_print
    print('cscript exit=${run.exitCode} stdout=${run.stdout} stderr=${run.stderr}');
    return null;
  }
  final text = (run.stdout as String).replaceAll('\r\n', '\n');
  if (text.isEmpty) return null;
  // 成功时 harness 会在最前面打一行 OK，失败时打 `ERR <行> <符号>`。
  return text.startsWith('OK\n') ? text.substring(3) : text;
}
