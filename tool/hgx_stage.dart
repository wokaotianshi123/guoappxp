// 手工验证脚本（不参与正式测试）：把 hg.json 走一遍真实导入 + 装载流程，
// 产出一段可在 Node / QuickJS 里求值的脚本，用来核对适配层拼装是否正确。
//
//   dart run tool/hgx_stage.dart <hg.json> [输出.js]
//
// 拼装直接用 HgxScriptBuilder（和线上同一个实现），避免两套代码各自漂移。
import 'dart:io';

import 'package:duanju_app/js_source/hgx_script_builder.dart';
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
  final prelude = File('assets/sources/hgx_prelude.js').readAsStringSync();
  final staged = HgxScriptBuilder.build(script, prelude);
  File(output).writeAsStringSync(staged);
  stdout.writeln('staged ${staged.length} chars -> $output');
}
