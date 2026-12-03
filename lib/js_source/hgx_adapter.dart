import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';

import 'hgx_async_transform.dart';
import 'hgx_source_package.dart';

/// HGhubX v1 源包（`hg.json`）在 JS 沙箱里的加载器。
///
/// 两边的差异只有一个，但很致命：HGhubX 的宿主是 Rust + QuickJS，
/// `host.fetch` 是**同步**调用，插件里到处写着
/// `const resp = host.fetch({...}); resp.text`。沙箱这边 `fetch` 只能是
/// Promise，同步取值会拿到 `undefined`。
///
/// 所以装载时做三件事，插件源码一个字不改：
///
/// 1. 用 [HgxAsyncTransform] 把「会发请求的函数」改成 `async`，在调用点补
///    `await`（纯词法改写，可单测）；
/// 2. 前置 `assets/sources/hgx_prelude.js`，由它实现 `host.*`（fetch /
///    htmlQuery / crypto / storage）并把包里的 `module.exports` 翻译成沙箱的
///    `spider` 契约；
/// 3. 用 CommonJS 包一层，`module.exports` 原样交出，与 HGhubX 的装载方式一致。
///
/// 只有带 `__hgxMeta` 标记的脚本会走到这里，普通源（含内置 `hongguo.js`）
/// 行为不变。
class HgxSandboxAdapter {
  HgxSandboxAdapter._();

  /// 适配层脚本（纯 ES5，直接跑在 JavascriptCore 里）。
  static const assetPath = 'assets/sources/hgx_prelude.js';

  /// 导入时写进脚本的第一行，用来认领「这是 HGhubX 包」。
  static const metaMarker = 'var __hgxMeta =';

  static String? _prelude;

  /// 判断脚本是否为 HGhubX 转换出来的源。
  static bool looksLikeHgx(String script) {
    return script.contains(metaMarker) || HgxSourcePackage.fromScript(script) != null;
  }

  /// 读取（并缓存）适配层脚本；纯 Dart 环境回退到本地文件。
  static Future<String> loadPrelude() async {
    final cached = _prelude;
    if (cached != null) return cached;
    String text;
    try {
      text = await rootBundle.loadString(assetPath);
    } catch (_) {
      text = await File(assetPath).readAsString();
    }
    _prelude = text;
    return text;
  }

  /// HGhubX 源返回适配后的脚本，其它脚本原样返回。
  static Future<String> wrap(String script) async {
    if (!looksLikeHgx(script)) return script;
    return build(script, await loadPrelude());
  }

  /// 拼出沙箱可直接 `evaluate` 的整段脚本。
  ///
  /// `__hgxEntropy` 是给适配层的随机数起点：沙箱里没有 `crypto.getRandomValues`，
  /// 握手要用的随机字节由「这颗种子 + 计数器 + 时间」混合 SHA-256 出来。
  static String build(String script, String prelude) {
    final package = HgxSourcePackage.fromScript(script);
    if (package == null) {
      return [
        '(function () {',
        "throw new Error('这个 HGhubX 源包已损坏，请重新导入 hg.json');",
        '})();',
        '',
      ].join('\n');
    }
    final manifestJson = jsonEncode(package.manifest);
    String rewritten;
    try {
      rewritten = HgxAsyncTransform.apply(package.code);
    } catch (error) {
      // 改写失败也要在沙箱里给出可读原因，而不是让 Dart 异常冒到上层变成
      // 「JS 脚本加载失败」。
      return [
        '(function () {',
        "throw new Error('这个 HGhubX 源包无法转换：${_escape('$error')}');",
        '})();',
        '',
      ].join('\n');
    }
    return [
      '(function () {',
      prelude,
      'var __hgxEntropy = ${jsonEncode(_entropy())};',
      'var __hgxBootHost = __hgxCreateHost($manifestJson);',
      // 与 HGhubX 宿主一致：exports 就是 module.exports，另兼容插件把能力表
      // 挂到 globalThis.source 的写法。变量名统一带 Boot 前缀，别和适配层里
      // 的 `__hgxMod`（P-256 取模）撞名。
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
  }

  /// 每次装载换一颗种子：同一台设备多次运行也拿不到相同的握手随机数。
  static String _entropy() {
    final random = Random.secure();
    final bytes = List<int>.generate(32, (_) => random.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  static String _escape(String text) {
    return text
        .replaceAll('\\', r'\\')
        .replaceAll("'", r"\'")
        .replaceAll('\r', ' ')
        .replaceAll('\n', ' ');
  }
}
