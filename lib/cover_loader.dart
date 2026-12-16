import 'dart:async';

import 'core_bridge.dart';
import 'models.dart';

/// 一次封面请求。可以被多个 [CoverImage] 共享（见 [CoverLoader.request]）。
class CoverRequest {
  CoverRequest._(this._start, this._key);
  final Future<String> Function() _start;
  final String _key;
  final _result = Completer<String>();
  Timer? _delay;

  /// 引用计数：同一张封面被多个 widget 同时要时，只有最后一个放弃才真的取消。
  var _holders = 1;
  bool _started = false;

  Future<String> get file => _result.future;

  /// 再挂一个使用者（共享同一个请求）。
  void retain() => _holders++;

  /// 放弃一个使用者；全部放弃且还没真正开始，就把请求从队列里摘掉。
  void release() {
    if (_result.isCompleted) return;
    _holders--;
    if (_holders > 0) return;
    _cancel();
  }

  /// 无条件取消（页面销毁、换了 drama 时用）。
  void cancel() => _cancel();

  void _cancel() {
    if (_result.isCompleted) return;
    _holders = 0;
    _delay?.cancel();
    CoverLoader._waiting.remove(this);
    CoverLoader._inFlight.remove(_key);
    if (_started) return;
    // 取消的请求没人会 await（调用方已经放手），这里先挂一个空监听，
    // 免得哨兵错误被当成「未捕获异常」打到控制台。
    _result.future.ignore();
    _result.completeError(const CoverCancelled());
  }

  void _run() {
    _started = true;
    CoverLoader._running++;
    _start()
        .then(_result.complete, onError: _result.completeError)
        .whenComplete(() {
          CoverLoader._running--;
          CoverLoader._inFlight.remove(_key);
          CoverLoader._drain();
        });
  }
}

/// 请求被取消时抛出的哨兵错误；调用方（widget）只需当作「没拿到」处理。
class CoverCancelled implements Exception {
  const CoverCancelled();
  @override
  String toString() => '封面请求已取消';
}

/// 封面加载调度：限并发、短暂延迟（快速滚动时直接跳过的项不必下载），
/// 以及对同一张封面的 in-flight 去重。
///
/// 去重的粒度是「同一部剧 + 同一个封面地址」，与内核缓存键一致。首页 /
/// 搜索页 / 追剧页同时出现同一部剧时，之前每个 [CoverImage] 各发一次 IPC
/// 到内核（内核再把同 URL 的下载合并成一次）；现在 Dart 侧就先合成一次，
/// 少掉 N-1 次跨语言调用与文件 stat。
abstract final class CoverLoader {
  static const _limit = 6;
  static const _delay = Duration(milliseconds: 150);
  static final _waiting = <CoverRequest>[];
  static final _inFlight = <String, CoverRequest>{};
  static var _running = 0;

  static String _keyOf(Drama drama) => '${drama.id}\u0000${drama.cover}';

  static Future<String>? cached(AppRepository repository, Drama drama) =>
      repository.coverCached(drama) ? repository.cover(drama) : null;

  /// 取一张封面。同一部剧的同一张封面在并发请求时共享同一个 [CoverRequest]，
  /// 调用方用完要 [CoverRequest.release]（[CoverImage] 已经这么做）。
  static CoverRequest request(AppRepository repository, Drama drama) {
    final key = _keyOf(drama);
    final existing = _inFlight[key];
    if (existing != null) {
      existing.retain();
      return existing;
    }
    final request = CoverRequest._(() => repository.cover(drama), key);
    _inFlight[key] = request;
    request._delay = Timer(_delay, () {
      // 取消过的请求已经从 _inFlight 摘掉，这里再确认一次。
      if (!identical(_inFlight[key], request)) return;
      _waiting.add(request);
      _drain();
    });
    return request;
  }

  /// 仅供测试：当前 in-flight 数量。
  static int get inFlight => _inFlight.length;

  /// 仅供测试：清空调度状态。
  static void reset() {
    for (final request in _inFlight.values) {
      request._delay?.cancel();
    }
    _inFlight.clear();
    _waiting.clear();
    _running = 0;
  }

  static void _drain() {
    while (_running < _limit && _waiting.isNotEmpty) {
      _waiting.removeLast()._run();
    }
  }
}
