import 'dart:io';

import 'package:flutter/services.dart';

import 'hgx_script_builder.dart';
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
/// 1. 用 `HgxAsyncTransform` 把「会发请求的函数」改成 `async`，在调用点补
///    `await`（纯词法改写，可单测）；
/// 2. 前置 `assets/sources/hgx_prelude.js`，由它实现 `host.*`（fetch /
///    htmlQuery / crypto / storage）并把包里的 `module.exports` 翻译成沙箱的
///    `spider` 契约；
/// 3. 用 CommonJS 包一层，`module.exports` 原样交出，与 HGhubX 的装载方式一致。
///
/// 只有带 `__hgxMeta` 标记的脚本会走到这里，普通源（含内置 `hongguo.js`）
/// 行为不变。真正的拼装逻辑在 [HgxScriptBuilder]，这里只负责取 asset。
class HgxSandboxAdapter {
  HgxSandboxAdapter._();

  /// 适配层脚本（纯 ES5 + async，直接跑在 QuickJS / JavaScriptCore 里）。
  static const assetPath = 'assets/sources/hgx_prelude.js';

  /// 导入时写进脚本的第一行，用来认领「这是 HGhubX 包」。
  static const metaMarker = 'var __hgxMeta =';

  static String? _prelude;

  /// 判断脚本是否为 HGhubX 转换出来的源。
  ///
  /// 除了正常的带标记脚本，也认「整个文件就是一份 hg.json」的旧格式：
  /// 早期版本 / 手工拷贝进来的源没有标记，不认的话分类条只会剩「全部」。
  static bool looksLikeHgx(String script) {
    if (script.contains(metaMarker)) return true;
    if (HgxSourcePackage.fromStoredScript(script) != null) return true;
    return false;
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

  /// 拼出沙箱可直接 `evaluate` 的整段脚本（[HgxScriptBuilder.build] 的别名，
  /// 方便调用方只依赖适配层这一个入口）。
  static String build(String script, String prelude) =>
      HgxScriptBuilder.build(script, prelude);
}
