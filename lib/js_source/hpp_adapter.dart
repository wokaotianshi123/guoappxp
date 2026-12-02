import 'dart:io';

import 'package:flutter/services.dart';

/// HGhub（HPP 1.0）插件在 JS 沙箱里的就地适配层。
///
/// 沙箱只认 CatPaw 的 `spider` 契约：`meta/home/category/detail/play/search`
/// 返回 `vod_*` 字段、线路用 `$$$` 拼接。HPP 插件则是 ES Module：
/// `export const meta` 加 `export default function (hg)`，返回
/// `media/search/home/catalog/…` 能力命名空间。
///
/// 这里在**求值前**做两件事，插件源码本身一字不改：
///
/// 1. 把 ES Module 导出语法改成普通变量（`export const meta` → `const meta`，
///    `export default` → `var __hppFactory =`）；工厂两种写法都支持——
///    `export default function (hg)` 与 `export default hg =>`；
/// 2. 前置 `assets/sources/hpp_prelude.js`，由它补上沙箱缺少的浏览器全局
///    （`URL` / `URLSearchParams` / `atob` / 定时器），实现 `hg.*` 宿主 API，
///    并把插件的命名空间翻译成 `spider`。
///
/// 普通脚本源（含内置的 `hongguo.js`）没有行首 `export`，[wrap] 会原样返回，
/// 行为完全不变。
class HppSandboxAdapter {
  HppSandboxAdapter._();

  /// 适配层脚本（纯 ES5，直接跑在 JavascriptCore 里）。
  static const assetPath = 'assets/sources/hpp_prelude.js';

  static String? _prelude;

  static final RegExp _defaultExportHead = RegExp(
    r'(^|[\r\n])[ \t]*export\s+default\b',
  );

  static final RegExp _metaExport = RegExp(
    r'(^|[\r\n])[ \t]*export\s+const\s+meta\b',
  );

  static final RegExp _defaultExport = RegExp(
    r'(^|[\r\n])[ \t]*export\s+default\s+',
  );

  static final RegExp _namedExport = RegExp(
    r'(^|[\r\n])[ \t]*export\s+(?=(?:const|let|var|function|class|async)\b)',
  );

  /// 判断脚本是否为 HPP 插件。
  ///
  /// 判据只有「行首 `export default`」或「行首 `export const meta`」：
  /// 插件工厂的写法并不统一，`export default function (hg)` 与 `export default hg =>`
  /// 各占一半（61 个插件里 14 个是后者）。以前要求 `default` 后面紧跟
  /// `function`/`(`，箭头函数就被漏掉，脚本原样进沙箱直接报
  /// `SyntaxError: unsupported keyword: export`。
  static bool looksLikeHpp(String script) {
    return _defaultExportHead.hasMatch(script) || _metaExport.hasMatch(script);
  }

  /// HPP 插件返回适配后的脚本，其它脚本原样返回。
  static Future<String> wrap(String script) async {
    if (!looksLikeHpp(script)) return script;
    return build(script, await loadPrelude());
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

  /// 去掉 ES Module 导出语法；`export default` 落到 `__hppFactory`。
  static String stripModuleSyntax(String script) {
    var value = script.replaceAllMapped(
      _defaultExport,
      (match) => '${match[1]}var __hppFactory = ',
    );
    value = value.replaceAllMapped(_namedExport, (match) => match[1] ?? '');
    return value;
  }

  /// 拼出沙箱可直接 `evaluate` 的整段脚本。
  ///
  /// 用立即执行函数包一层：`meta`、`__hppFactory` 和适配层都留在局部作用域，
  /// 只把 `spider` 挂到 `globalThis`，与沙箱后续取值方式一致。
  static String build(String script, String prelude) {
    final source = stripModuleSyntax(script);
    return [
      '(function () {',
      prelude,
      source,
      "if (typeof __hppFactory !== 'function') {",
      "  throw new Error('HGhub 插件缺少 export default 能力工厂');",
      '}',
      'globalThis.spider = __hppMount('
          "typeof meta === 'undefined' ? null : meta, __hppFactory);",
      '})();',
      '',
    ].join('\n');
  }
}
