import 'dart:convert';
import 'dart:math';

import 'hgx_async_transform.dart';
import 'hgx_source_package.dart';

/// 把「内嵌了 HGhubX 包的沙箱脚本」拼成可直接 `evaluate` 的整段脚本。
///
/// 只有纯 Dart 依赖：装载用 [HgxSandboxAdapter]（负责读 asset），
/// 离线调试用 `tool/hgx_stage.dart`，两边共用这一份拼装逻辑。
class HgxScriptBuilder {
  HgxScriptBuilder._();

  /// 异步改写的缓存（键是插件源码本身）。改写一次几十毫秒，源被反复装载时
  /// 没必要重复做；随机种子不缓存，每次装载现取。
  static final Map<String, String> _rewritten = {};

  /// 拼出沙箱脚本；包坏了或改写不动时返回一段「只抛可读错误」的脚本，
  /// 让界面显示原因而不是「JS 脚本加载失败」。
  static String build(String script, String prelude) {
    final package = HgxSourcePackage.fromStoredScript(script);
    if (package == null) {
      return [
        '(function () {',
        "throw new Error('这个 HGhubX 源包已损坏，请重新导入 hg.json');",
        '})();',
        '',
      ].join('\n');
    }
    String rewritten;
    try {
      rewritten = _rewritten[package.code] ??= HgxAsyncTransform.apply(
        package.code,
      );
      if (_rewritten.length > 2) _rewritten.remove(_rewritten.keys.first);
    } catch (error) {
      final detail = error is HgxTransformException
          ? error.message
          : error.toString();
      return [
        '(function () {',
        "throw new Error('这个 HGhubX 源包无法转换：${_escape(detail)}');",
        '})();',
        '',
      ].join('\n');
    }
    final manifestJson = jsonEncode(package.manifest);
    return [
      '(function () {',
      prelude,
      // 必须挂到 globalThis：适配层是读 `globalThis.__hgxEntropy` 取种子的，
      // 写成 `var` 只在 IIFE 里可见，种子就白给了。
      'globalThis.__hgxEntropy = ${jsonEncode(entropy())};',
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
  static String entropy() {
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
