import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_session.dart';
import 'package:duanju_app/playback_stream_proxy.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/player/playback_handle.dart';
import 'package:duanju_app/ui/player/television_player_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_player.dart';
import 'support/fakes.dart';

class _Repository extends FakeRepository {
  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool adBlock = true,
    int routeIndex = -1,
    bool force = false,
  }) async => const PlaybackPlan(
    url: 'https://media.test/a.m3u8',
    session: 's1',
    quality: 1080,
    qualities: [1080],
  );

  @override
  Future<PlaybackPlan?> preload(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
  }) async => null;

  @override
  Future<void> release(String session) async {}
}

/// 音频集不走 VideoController（测试环境没有原生解码器），
/// 这样可以直接渲染整页电视播放器来验证面板与焦点导航。
DramaDetail _audioDetail(Drama drama, {int count = 3}) => DramaDetail(drama, [
  for (var number = 1; number <= count; number++)
    Episode({'currentEpisode': number, 'mediaType': 'audio'}, number),
]);

void main() {
  setUpAll(() => PlaybackStreamProxy.disabled = true);
  tearDownAll(() => PlaybackStreamProxy.disabled = false);

  Future<PlaybackSession> pump(
    WidgetTester tester, {
    required LocalStore store,
    required FakePlayer player,
  }) async {
    final show = drama('show', title: '测试剧');
    final session = PlaybackSession(
      repository: _Repository(),
      store: store,
      detail: _audioDetail(show),
      player: player,
      index: 0,
    );
    await tester.pump();
    player.progress(
      const Duration(seconds: 42),
      duration: const Duration(seconds: 600),
    );
    await tester.pumpWidget(
      AppScope(
        repository: _Repository(),
        formFactor: FormFactor.television,
        child: MaterialApp(
          home: TelevisionPlayerPage(
            handle: PlaybackHandle.forSession(session),
          ),
        ),
      ),
    );
    await tester.pump();
    return session;
  }

  testWidgets('电视播放器面板能打开跳过片头片尾并取当前进度', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final store = await openStore();
    final session = await pump(tester, store: store, player: FakePlayer());

    expect(find.text('跳过片头片尾'), findsOneWidget);
    await tester.tap(find.text('跳过片头片尾'));
    await tester.pump();
    await tester.pump();

    expect(find.text('片头'), findsOneWidget);
    expect(find.text('片尾'), findsOneWidget);

    // 焦点默认落在片头上：确认键取当前进度 42s。
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(session.skipRange.introSeconds, 42);

    // 方向键右 +5s 调到 47s；下移到片尾再确认，取距结尾 600-42=558。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(session.skipRange.introSeconds, 47);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(session.skipRange.outroSeconds, 558);

    // 清除行把区间归零。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(session.skipRange.isEmpty, isTrue);

    session.dispose();
    await tester.pump();
  });
}
