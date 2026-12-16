import 'dart:async';

import 'package:duanju_app/android_exo_player.dart';
import 'package:media_kit/media_kit.dart';

/// 记录一次队列推进。
typedef QueueTransition = ({String tag, bool auto});

/// 模拟 Android ExoPlayer 的内核队列能力。
///
/// 继承 [PlatformPlayer]（不是实现），这样能直接挂到 `Player.platform` 上，
/// 让 session 走真实的队列探测路径。
class FakeQueuePlatform extends PlatformPlayer implements SeamlessQueuePlayer {
  FakeQueuePlatform() : super(configuration: const PlayerConfiguration());

  final _controller = StreamController<QueueTransition>.broadcast(sync: true);

  /// 当前集之后已经入队的条目（按顺序）。
  final queued = <SeamlessQueueItem>[];

  var advanced = 0;
  var cleared = 0;
  var setNextCount = 0;

  /// 整批替换队列的次数（预开两集会一次塞两集）。
  var setQueueCount = 0;

  /// 最近一次推进请求里的 play 参数。
  bool? lastPlay;
  final transitions = <QueueTransition>[];

  /// 兼容单集接口的旧字段名：队首那一集。
  String? get nextUrl => queued.isEmpty ? null : queued.first.url;
  String? get nextTag => queued.isEmpty ? null : queued.first.tag;
  Map<String, String> get nextHeaders =>
      queued.isEmpty ? const {} : queued.first.headers;

  bool get hasNext => queued.isNotEmpty;

  @override
  Stream<QueueTransition> get onQueueTransition => _controller.stream;

  @override
  Future<void> setNextItem(
    String url, {
    Map<String, String> headers = const {},
    required String tag,
  }) async {
    setNextCount++;
    queued
      ..clear()
      ..add(SeamlessQueueItem(url: url, headers: headers, tag: tag));
  }

  @override
  Future<void> setQueue(List<SeamlessQueueItem> items) async {
    setQueueCount++;
    queued
      ..clear()
      ..addAll(items);
  }

  @override
  Future<void> clearNextItem() async {
    cleared++;
    queued.clear();
  }

  @override
  Future<bool> advanceNextItem({bool play = true}) async {
    if (queued.isEmpty) return false;
    lastPlay = play;
    final item = queued.removeAt(0);
    advanced++;
    transitions.add((tag: item.tag, auto: true));
    _controller.add((tag: item.tag, auto: true));
    return true;
  }

  @override
  Future<bool> advanceToItem(String tag, {bool play = true}) async {
    final index = queued.indexWhere((item) => item.tag == tag);
    if (index < 0) return false;
    lastPlay = play;
    final item = queued[index];
    queued.removeRange(0, index + 1);
    advanced++;
    transitions.add((tag: item.tag, auto: true));
    _controller.add((tag: item.tag, auto: true));
    return true;
  }

  @override
  Future<int?> networkSpeedBytesPerSecond() async => 1024;

  @override
  Future<Map<String, Object?>?> videoDiagnostics() async => const {
    'backend': 'exoplayer',
    'software': false,
  };

  Future<void> dispose() => _controller.close();
}
