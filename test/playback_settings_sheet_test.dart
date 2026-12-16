import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_session.dart';
import 'package:duanju_app/playback_stream_proxy.dart';
import 'package:duanju_app/ui/player/playback_sheets.dart';
import 'package:duanju_app/ui/theme/app_theme.dart';
import 'package:flutter/material.dart';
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

void main() {
  setUpAll(() => PlaybackStreamProxy.disabled = true);
  tearDownAll(() => PlaybackStreamProxy.disabled = false);

  testWidgets('播放设置面板带跳过片头片尾，一键取当前进度能写进区间', (tester) async {
    final store = await openStore();
    final show = drama('show', title: '测试剧');
    final player = FakePlayer();
    final session = PlaybackSession(
      repository: _Repository(),
      store: store,
      detail: dramaDetail(show, count: 2),
      player: player,
      index: 0,
    );
    await tester.pump();
    player.progress(
      const Duration(seconds: 42),
      duration: const Duration(seconds: 600),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(
          const Color(0xFF6750A4),
          Brightness.dark,
          television: false,
        ),
        home: Scaffold(
          body: PlaybackSettings(session: session, onFailure: () {}),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('跳过片头片尾'), findsOneWidget);
    expect(find.text('片头'), findsOneWidget);
    expect(find.text('片尾'), findsOneWidget);

    // 「片头」那一行的取当前进度按钮：42s。
    await tester.tap(find.byTooltip('设为当前进度').first);
    await tester.pump();
    expect(session.skipRange.introSeconds, 42);
    expect(store.dramaSkip(show.id).introSeconds, 42);

    session.dispose();
    await tester.pump();
  });
}
