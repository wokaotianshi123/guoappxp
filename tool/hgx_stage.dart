// 手工验证脚本（不参与正式测试）：把 hg.json 走一遍真实导入 + 装载流程，
// 产出一段可在 Node 里求值的脚本，用来核对适配层拼装是否正确。
//
//   dart run tool/hgx_stage.dart <hg.json> <输出.js>
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:duanju_app/js_source/hgx_async_transform.dart';
import 'package:duanju_app/js_source/hgx_source_package.dart';

void main(List<String> args) {
  if (args.isEmpty) {
    stderr.writeln('用法：dart run tool/hgx_stage.dart <hg.json> [输出.js]');
    exit(2);
  }
  final input = args[0];
  final output = args.length > 1 ? args[1] : 'hgx_staged.js';
  final text = File(input).readAsStringSync();
  final package = HgxSourcePackage.tryParse(text);
  if (package == null) {
    stderr.writeln('不是 HGhubX 源包');
    exit(1);
  }
  stdout.writeln('id=${package.id} name=${package.name} v=${package.version}');
  final script = package.toScript();
  final roundTrip = HgxSourcePackage.fromScript(script);
  stdout.writeln(
    'round-trip: ${roundTrip?.id} / ${roundTrip?.name} / code=${roundTrip?.code.length}',
  );
  final manifestJson = jsonEncode(package.manifest);
  final prelude = File('assets/sources/hgx_prelude.js').readAsStringSync();
  final rewritten = HgxAsyncTransform.apply(package.code);
  final entropy = base64Url.encode(List<int>.generate(32, (_) => Random().nextInt(256))).replaceAll('=', '');
  final staged = [
    '(function () {',
    prelude,
    'var __hgxEntropy = ${jsonEncode(entropy)};',
    'var __hgxBootHost = __hgxCreateHost($manifestJson);',
    'var __hgxBootModule = { exports: {} };',
    '(function (module, exports, host) {',
    rewritten,
    '})(__hgxBootModule, __hgxBootModule.exports, __hgxBootHost);',
    'var __hgxBootSource = (__hgxBootModule.exports && Object.keys(__hgxBootModule.exports).length)',
    '  ? __hgxBootModule.exports',
    '  : (globalThis.source || __hgxBootModule.exports);',
    'globalThis.spider = __hgxMount($manifestJson, __hgxBootSource);',
    '})();',
    '',
  ].join('\n');
  File(output).writeAsStringSync(staged);
  stdout.writeln('staged ${staged.length} chars -> $output');
}
