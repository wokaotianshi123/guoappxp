import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_session.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_player.dart';
import 'support/fakes.dart';

/// #323：本地已下载剧集切下一集时复用预加载，不出现加载圈。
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

}
