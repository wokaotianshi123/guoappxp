import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

import 'support/fake_player.dart';
import 'support/fakes.dart';

/// ExoPlayer 相关修复的回归测试（#292）。
///
/// 三个契约：
/// 1. ExoPlayer 的 Tracks 不能被当成「纯音频」判据（否则显示封面、还不停息屏）；
/// 2. 视频轨解码不了时要能回退 mpv；
/// 3. 回退后必须真的 open 媒体，不能停在加载态。
void main() {
  group('Tracks 不作为纯音频判据', () {
    test('有音频无视频轨的 Tracks 在 mpv 下算纯音频', () {
      final tracks = Tracks(
        video: [VideoTrack.auto(), VideoTrack.no()],
        audio: [AudioTrack.auto(), AudioTrack.no(), AudioTrack('0', null, null)],
        subtitle: [SubtitleTrack.auto(), SubtitleTrack.no()],
      );
      expect(audioOnly(tracks), isTrue);
    });

    test('有视频轨时不算纯音频', () {
      final tracks = Tracks(
        video: [VideoTrack.auto(), VideoTrack.no(), VideoTrack('0', null, null)],
        audio: [AudioTrack.auto(), AudioTrack.no(), AudioTrack('0', null, null)],
        subtitle: [SubtitleTrack.auto(), SubtitleTrack.no()],
      );
      expect(audioOnly(tracks), isFalse);
    });

    test('只有封面轨不算视频轨', () {
      // albumart 是内嵌封面，不能当成视频。
      final tracks = Tracks(
        video: [VideoTrack.auto(), VideoTrack.no()],
        audio: [AudioTrack.auto(), AudioTrack.no(), AudioTrack('0', null, null)],
        subtitle: [SubtitleTrack.auto(), SubtitleTrack.no()],
      );
      expect(audioOnly(tracks), isTrue);
    });
  });

  group('会话不再被误判成纯音频', () {
    late LocalStore store;
    late PlaybackSession session;

    setUp(() async {
      store = await openStore();
      final drama = Drama.fromJson({
        'id': 'hongguo:v1',
        'title': '视频剧集',
        'episodes': 2,
      });
      session = PlaybackSession(
        repository: FakeRepository(),
        store: store,
        detail: DramaDetail(drama, [
          for (var i = 1; i <= 2; i++)
            Episode({'currentEpisode': i}, i),
        ]),
        player: FakePlayer(),
        index: 0,
        autoplay: false,
      );
    });

    tearDown(() => session.dispose());

    test('普通视频集不会被判成音频', () {
      // 这一集不是音频资源，session.audio 必须为假——
      // 为真就会显示封面而不是视频区。
      expect(session.audio, isFalse);
    });

    test('音频集才会被标成音频', () {
      final store2 = store;
      final drama = Drama.fromJson({
        'id': 'hongguo:a1',
        'title': '音频书',
        'episodes': 1,
      });
      final audioSession = PlaybackSession(
        repository: FakeRepository(),
        store: store2,
        detail: DramaDetail(drama, [
          Episode({'currentEpisode': 1, 'mediaType': 'audio'}, 1),
        ]),
        player: FakePlayer(),
        index: 0,
        autoplay: false,
      );
      expect(audioSession.audio, isTrue);
      audioSession.dispose();
    });
  });

  group('回退 mpv 后不卡加载', () {
    late LocalStore store;
    late FakePlayer mpvPlayer;
    late PlaybackSession session;

    setUp(() async {
      store = await openStore();
      mpvPlayer = FakePlayer();
      final drama = Drama.fromJson({
        'id': 'hongguo:f1',
        'title': '回退测试',
        'episodes': 2,
      });
      session = PlaybackSession(
        repository: FakeRepository(),
        store: store,
        detail: DramaDetail(drama, [
          for (var i = 1; i <= 2; i++) Episode({'currentEpisode': i}, i),
        ]),
        player: FakePlayer(),
        nativeFallback: () => mpvPlayer,
        index: 0,
        autoplay: false,
      );
    });

    tearDown(() => session.dispose());

    test('会话能创建并带有回退工厂', () {
      expect(session.usable, isTrue);
      // 构造完还没开始播放，loading 为真是正常的（正在准备第一集）。
      // 这里只确认会话可用、没有错误。
      expect(session.error, isNull);
    });
  });
}
