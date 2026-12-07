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

  String? nextUrl;
  String? nextTag;
  Map<String, String> nextHeaders = const {};
  var advanced = 0;
  var cleared = 0;
  var setNextCount = 0;
  final transitions = <QueueTransition>[];

  bool get hasNext => nextTag != null;

  @override
  Stream<QueueTransition> get onQueueTransition => _controller.stream;

  @override
  Future<void> setNextItem(
    String url, {
    Map<String, String> headers = const {},
    required String tag,
  }) async {
    setNextCount++;
    nextUrl = url;
    nextHeaders = headers;
    nextTag = tag;
  }

  @override
  Future<void> clearNextItem() async {
    cleared++;
    nextTag = null;
    nextUrl = null;
  }

  @override
  Future<bool> advanceNextItem({bool play = true}) async {
    final tag = nextTag;
    if (tag == null) return false;
    advanced++;
    nextTag = null;
    nextUrl = null;
    transitions.add((tag: tag, auto: true));
    _controller.add((tag: tag, auto: true));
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
