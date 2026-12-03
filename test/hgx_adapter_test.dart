import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/js_source/hgx_adapter.dart';
import 'package:duanju_app/js_source/hgx_source_package.dart';
import 'package:flutter_test/flutter_test.dart';

/// 装载适配层：把已转换的源包脚本拼成沙箱能直接 `evaluate` 的一段代码。
///
/// 关键约束是「只加不改」：普通脚本、HPP 插件都必须原样返回，只有带
/// `__hgxMeta` 标记的 HGhubX 源才走这里。
void main() {
  String packageScript() {
    final package = HgxSourcePackage(
      manifest: {
        'id': 'com.example.demo',
        'name': '示例源',
        'version': '1.0.0',
        'network': {
          'origins': ['https://api.example.com'],
        },
      },
      code: '''
function load(url) {
  const resp = host.fetch({ url: url });
  return resp.text;
}
module.exports = {
  home() {
    return JSON.parse(load("https://api.example.com/home"));
  },
};
''',
    );
    return package.toScript();
  }

  test('普通脚本不会被认领', () {
    const plain = 'var spider = { meta: { id: "x", name: "y" } };';
    expect(HgxSandboxAdapter.looksLikeHgx(plain), isFalse);
  });

  test('HGhubX 脚本能被认领', () {
    expect(HgxSandboxAdapter.looksLikeHgx(packageScript()), isTrue);
  });

  test('普通脚本 wrap 后一字不改', () async {
    const plain = 'var spider = { meta: { id: "x", name: "y" } };';
    expect(await HgxSandboxAdapter.wrap(plain), plain);
  });

  test('HGhubX 脚本被拼成「适配层 + 异步改写 + 挂载」', () async {
    final prepared = await HgxSandboxAdapter.wrap(packageScript());
    expect(prepared, contains('__hgxCreateHost('));
    expect(prepared, contains('globalThis.spider = __hgxMount('));
    expect(prepared, contains('async function load(url)'));
    expect(prepared, contains('await host.fetch('));
    expect(prepared, contains('com.example.demo'));
    // 变量名不能和适配层里的 `__hgxMod`（P-256 取模）撞名。
    expect(prepared, isNot(contains('var __hgxMod')));
  });

  test('manifest 以 JSON 字面量传入，中文不会被转义坏掉', () async {
    final prepared = await HgxSandboxAdapter.wrap(packageScript());
    final match = RegExp(r'__hgxMount\((\{.*?\}), ').firstMatch(prepared);
    expect(match, isNotNull);
    final decoded = jsonDecode(match!.group(1)!) as Map<String, dynamic>;
    expect(decoded['name'], '示例源');
  });

  test('包损坏时给出可读报错而不是静默失败', () async {
    const broken = 'var __hgxMeta = { id: "x", name: "y" };\n';
    final prepared = await HgxSandboxAdapter.wrap(broken);
    expect(prepared, contains('throw new Error('));
    expect(prepared, contains('重新导入'));
  });

  test('适配层不依赖 BigInt（应用内嵌引擎没有这个全局）', () {
    final prelude = File('assets/sources/hgx_prelude.js').readAsStringSync();
    // 注释里提到 BigInt 没关系，只查真正会被执行的代码。
    final code = prelude
        .replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '')
        .replaceAll(RegExp(r'//[^\n]*'), '');
    expect(code.contains('BigInt'), isFalse);
  });
}
