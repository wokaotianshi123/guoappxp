import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

import 'diary_service.dart';

/// 媒体引擎（libmpv）的惰性初始化入口。
///
/// 以前 `main()` 一上来就 `MediaKit.ensureInitialized()`：它会同步加载
/// libmpv，Windows 上是几十 MB 的 DLL，直接把首帧拖后几百毫秒。而用户
/// 打开 App 的第一件事是看列表，不是立刻播放——引擎可以等。
///
/// 现在的策略：
/// - 启动后第一帧渲染完再预热（不挡首屏）；
/// - 真正创建播放器前由 [ensureMediaEngine] 兜底，保证一定就绪；
/// - 加载失败（老电视盒子常见）只记录，等起播时把原因显示出来。
abstract final class MediaEngine {
  static bool _ready = false;
  static bool _started = false;
  static Object? _error;
  static Future<void>? _pending;

  /// 引擎是否已经可用。
  static bool get ready => _ready;

  /// 上一次初始化失败的原因；成功时为 null。
  static Object? get error => _error;

  /// 保证引擎就绪。幂等：重复调用直接返回。
  ///
  /// 失败时抛出原始异常——调用方（PlaybackHandle）会把它记进播放错误，
  /// 界面照常打开，不会像以前那样卡在启动黑屏。
  static Future<void> ensureMediaEngine() async {
    if (_ready) return;
    if (_pending != null) return _pending!;
    _pending = _initialize();
    try {
      await _pending!;
    } finally {
      // 失败后允许下次重试（比如用户换了设备/补了库文件）。
      if (!_ready) _pending = null;
    }
  }

  /// 同步版本：构造播放器前调用，保证 `Player()` 不会因为引擎没起来而崩。
  static void ensureMediaEngineSync() {
    if (_ready) return;
    try {
      MediaKit.ensureInitialized();
      _ready = true;
      _error = null;
    } catch (error, stack) {
      _error = error;
      DiaryService.add('[Media] 播放内核初始化失败：$error');
      debugPrint('MediaKit 初始化失败: $error\n$stack');
      rethrow;
    }
  }

  static Future<void> _initialize() async {
    // ensureInitialized 本身是同步的，这里包一层 async 只是为了能 await。
    ensureMediaEngineSync();
  }

  /// 启动后在空闲时预热，失败静默（起播时会再试一次并显示原因）。
  static void prewarm() {
    if (_ready || _started) return;
    _started = true;
    // 下一帧之后再动手，别和首屏抢主线程。
    unawaited(
      Future<void>(() async {
        try {
          await ensureMediaEngine();
        } catch (_) {}
      }),
    );
  }
}
