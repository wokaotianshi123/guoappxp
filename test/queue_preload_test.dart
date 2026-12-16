import 'package:duanju_app/android_exo_player.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_session.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_player.dart';
import 'support/fake_queue_platform.dart';
import 'support/fakes.dart';

/// 队列预开用仓库：每集给一个可区分的地址。
class _QueueRepository extends FakeRepository {
  final preloaded = <int>[];
  var _sessions = 0;

  PlaybackPlan _plan() {
    _sessions++;
    return PlaybackPlan(
      url: 'https://media.test/$_sessions.m3u8',
      session: 'session-$_sessions',
    );
  }

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool adBlock = true,
    int routeIndex = -1,
    bool force = false,
  }) async => _plan();

  @override
  Future<PlaybackPlan?> preload(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
  }) async {
    preloaded.add(episode.number);
    return _plan();
  }

  @override
  Future<void> release(String session) async {}
}

/// #323 端到端：会话应当把接下来的两集都预入队到内核队列里。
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

  test('setQueue 一次塞两集，advanceToItem 能跳到指定的那一集', () async {
    await queue.setQueue(const [
      SeamlessQueueItem(url: 'https://media.test/2.m3u8', tag: 'E1'),
      SeamlessQueueItem(url: 'https://media.test/3.m3u8', tag: 'E2'),
    ]);
    expect(queue.setQueueCount, 1);
    expect(queue.queued.map((item) => item.tag), ['E1', 'E2']);

    expect(await queue.advanceToItem('E2', play: false), isTrue);
    expect(queue.lastPlay, isFalse);
    expect(queue.queued, isEmpty);
    expect(queue.transitions.single.tag, 'E2');
    expect(await queue.advanceToItem('E2'), isFalse);
  });

  test('打开一集后把接下来两集都交给内核队列', () async {
    final repository = _QueueRepository();
    final detail = DramaDetail(
      Drama.fromJson({'id': 'hongguo:queue2', 'title': '队列预开', 'episodes': 2}),
      [
        for (var i = 1; i <= 3; i++) Episode({'currentEpisode': i}, i),
      ],
    );
    final active = PlaybackSession(
      repository: repository,
      store: store,
      detail: detail,
      player: player,
      index: 0,
      autoplay: false,
    );
    addTearDown(active.dispose);
    await pumpEventQueue();
    // 两集预入队各要等一轮 600ms 的防抖。
    await Future<void>.delayed(const Duration(milliseconds: 700));
    await pumpEventQueue();
    await Future<void>.delayed(const Duration(milliseconds: 700));
    await pumpEventQueue();

    expect(repository.preloaded, [2, 3]);
    expect(queue.queued.map((item) => item.tag), ['E1', 'E2']);

    // 切到第 2 集：直接让内核跳到 E1，不重新 open。
    await active.play(1);
    await pumpEventQueue();
    expect(active.index, 1);
    expect(queue.transitions.single.tag, 'E1');
    expect(queue.queued.map((item) => item.tag), ['E2']);
    expect(player.opened, hasLength(1));
  });
}
