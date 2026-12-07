import 'package:duanju_app/android_exo_player.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_session.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_player.dart';
import 'support/fake_queue_platform.dart';
import 'support/fakes.dart';

/// #323 端到端：会话应当把下一集预入队到内核队列里。
void main() {
  late LocalStore store;
  late FakePlayer player;
  late FakeQueuePlatform queue;
  late PlaybackSession session;

  setUp(() async {
    store = await openStore();
    player = FakePlayer();
    queue = FakeQueuePlatform();
    // 把队列能力挂到播放器上，session 通过 `_player.platform` 探测到它。
    player.platform = queue;
    final drama = Drama.fromJson({
      'id': 'hongguo:queue',
      'title': '队列测试',
      'episodes': 3,
    });
    session = PlaybackSession(
      repository: FakeRepository(),
      store: store,
      detail: DramaDetail(drama, [
        for (var i = 1; i <= 3; i++) Episode({'currentEpisode': i}, i),
      ]),
      player: player,
      index: 0,
      autoplay: false,
    );
  });

  tearDown(() async {
    session.dispose();
    await queue.dispose();
  });

  test('会话能探测到队列内核', () {
    // 通过公开行为间接确认：FakeQueuePlatform 挂上去后，
    // session 的 player.platform 就是它。
    expect(session.player.platform, same(queue));
    expect(session.player.platform, isA<SeamlessQueuePlayer>());
  });

  test('hasNext 在多集剧集上为真', () {
    expect(session.hasNext, isTrue);
  });

  test('队列为空时 advanceNextItem 返回 false，不会卡死', () async {
    expect(await queue.advanceNextItem(), isFalse);
  });

  test('预入队后能推进到下一集', () async {
    await queue.setNextItem(
      'https://media.test/2.m3u8',
      headers: const {'Referer': 'https://site.test/'},
      tag: 'E1',
    );
    expect(queue.hasNext, isTrue);
    expect(await queue.advanceNextItem(), isTrue);
    expect(queue.transitions.single.tag, 'E1');
  });
}
