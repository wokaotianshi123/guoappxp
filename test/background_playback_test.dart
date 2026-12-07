import 'package:duanju_app/background_playback.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_session.dart';
import 'package:duanju_app/ui/player/playback_handle.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_player.dart';
import 'support/fakes.dart';

/// 用 FakePlayer 起一个真实 PlaybackSession，验证「退出播放页后继续播放」
/// 的控制器行为契约（dock / take / stop / 环境同步）。
void main() {
  late LocalStore store;
  late FakeRepository repository;
  late PlaybackSession session;
  late PlaybackHandle handle;
  late Drama drama;

  setUp(() async {
    store = await openStore();
    repository = FakeRepository();
    drama = Drama.fromJson({
      'id': 'hongguo:d1',
      'title': '测试剧',
      'episodes': 3,
    });
    final detail = DramaDetail(drama, [
      for (var i = 1; i <= 3; i++) Episode({'currentEpisode': i}, i),
    ]);
    session = PlaybackSession(
      repository: repository,
      store: store,
      detail: detail,
      player: FakePlayer(),
      index: 0,
      autoplay: false,
    );
    handle = PlaybackHandle.forSession(session);
  });

  tearDown(() {
    // PlaybackSession 释放时会把持有的 store 一起收掉，这里不再重复释放。
    session.dispose();
  });

  test('dock 之后会话进入停靠态，usable 保持为真', () {
    final controller = BackgroundPlaybackController();
    controller.dock(handle);

    expect(controller.active, isTrue);
    expect(controller.session, same(session));
    expect(session.docked, isTrue);
    expect(session.usable, isTrue);
    controller.dispose();
  });

  test('take 交回会话，不销毁播放器', () {
    final controller = BackgroundPlaybackController();
    controller.dock(handle);

    final taken = controller.take();
    expect(taken, same(handle));
    expect(controller.active, isFalse);
    expect(session.docked, isFalse);
    // 交回后会话仍可用，播放页能直接接着播。
    expect(session.usable, isTrue);
    controller.dispose();
  });

  test('takeMatching 只交回同一部剧', () {
    final controller = BackgroundPlaybackController();
    controller.dock(handle);

    expect(controller.takeMatching('other'), isNull);
    expect(controller.active, isTrue);
    expect(controller.takeMatching(drama.id), same(handle));
    controller.dispose();
  });

  test('matchesDrama 按剧集 id 与集数匹配', () {
    final controller = BackgroundPlaybackController();
    controller.dock(handle);

    expect(controller.matchesDrama(drama.id), isTrue);
    expect(controller.matchesDrama('other'), isFalse);
    expect(controller.matchesDrama(drama.id, episodeCount: 3), isTrue);
    expect(controller.matchesDrama(drama.id, episodeCount: 99), isFalse);
    controller.dispose();
  });

  test('应用退到后台时停靠会话继续保持', () {
    final controller = BackgroundPlaybackController();
    controller.dock(handle);

    controller.syncAppLifecycle(AppLifecycleState.paused);
    expect(controller.active, isTrue);
    expect(session.docked, isTrue);

    controller.syncAppLifecycle(AppLifecycleState.resumed);
    expect(controller.active, isTrue);
    controller.dispose();
  });

  test('切到电视形态时收掉停靠会话', () {
    final controller = BackgroundPlaybackController();
    controller.dock(handle);

    controller.syncEnvironment(
      locked: false,
      television: true,
      profileEpoch: store.profileEpoch,
    );
    expect(controller.active, isFalse);
    expect(session.docked, isFalse);
    controller.dispose();
  });

  test('锁屏时收掉停靠会话', () {
    final controller = BackgroundPlaybackController();
    controller.dock(handle);

    controller.syncEnvironment(
      locked: true,
      television: false,
      profileEpoch: store.profileEpoch,
    );
    expect(controller.active, isFalse);
    controller.dispose();
  });

  test('资料为空时收掉停靠会话', () {
    final controller = BackgroundPlaybackController();
    controller.dock(handle);

    controller.syncEnvironment(
      locked: false,
      television: false,
      profileEpoch: null,
    );
    expect(controller.active, isFalse);
    controller.dispose();
  });

  test('dispose 会解除停靠标记', () {
    final controller = BackgroundPlaybackController();
    controller.dock(handle);

    controller.dispose();
    expect(session.docked, isFalse);
  });
}
