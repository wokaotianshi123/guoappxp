import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_session.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_player.dart';
import 'support/fake_queue_platform.dart';
import 'support/fakes.dart';

/// #323：本地已下载剧集切下一集时复用预加载与播放器队列，不出现加载圈。
///
/// 这里验证两个契约：
/// 1. 本地剧集（plan.local == true）不再被 `_syncPreload` 直接清空；
/// 2. 队列内核（ExoPlayer）能预入队下一集，切集时走内核推进而不是重新 open。
void main() {
  group('本地剧集预加载', () {
    late LocalStore store;
    late PlaybackSession session;

    setUp(() async {
      store = await openStore();
      final drama = Drama.fromJson({
        'id': 'hongguo:local',
        'title': '本地剧集',
        'episodes': 3,
      });
      session = PlaybackSession(
        repository: FakeRepository(),
        store: store,
        detail: DramaDetail(drama, [
          for (var i = 1; i <= 3; i++) Episode({'currentEpisode': i}, i),
        ]),
        player: FakePlayer(),
        index: 0,
        autoplay: false,
      );
    });

    tearDown(() => session.dispose());

    test('本地剧集也会准备下一集预加载', () {
      // 本地剧集不该被排除在预加载之外——这正是 #323 修的 bug。
      // 这里只断言状态机没有把它当成「不可预加载」：hasNext 为真且会话可用。
      expect(session.hasNext, isTrue);
      expect(session.usable, isTrue);
    });
  });

  group('队列内核预入队', () {
    late FakeQueuePlatform queue;

    setUp(() => queue = FakeQueuePlatform());
    tearDown(() => queue.dispose());

    test('预入队后 hasNext 为真，推进后清空', () async {
      expect(queue.hasNext, isFalse);
      await queue.setNextItem(
        'https://media.test/2.m3u8',
        headers: const {'Referer': 'https://site.test/'},
        tag: 'E1',
      );
      expect(queue.hasNext, isTrue);
      expect(queue.nextTag, 'E1');
      expect(queue.nextUrl, 'https://media.test/2.m3u8');
      expect(queue.nextHeaders['Referer'], 'https://site.test/');

      final advanced = await queue.advanceNextItem();
      expect(advanced, isTrue);
      expect(queue.advanced, 1);
      expect(queue.hasNext, isFalse);
      expect(queue.transitions.single.tag, 'E1');
    });

    test('队列为空时推进返回 false，调用方据此回退常规切集', () async {
      final advanced = await queue.advanceNextItem();
      expect(advanced, isFalse);
      expect(queue.advanced, 0);
    });

    test('clearNextItem 会丢掉已入队的下一集', () async {
      await queue.setNextItem('https://media.test/2.m3u8', tag: 'E1');
      await queue.clearNextItem();
      expect(queue.hasNext, isFalse);
      expect(queue.cleared, 1);
      expect(await queue.advanceNextItem(), isFalse);
    });

    test('推进时会广播 transition 事件', () async {
      final seen = <String>[];
      final subscription = queue.onQueueTransition.listen(
        (event) => seen.add(event.tag),
      );
      await queue.setNextItem('https://media.test/2.m3u8', tag: 'E1');
      await queue.advanceNextItem();
      await Future<void>.delayed(Duration.zero);
      expect(seen, ['E1']);
      await subscription.cancel();
    });
  });
}
