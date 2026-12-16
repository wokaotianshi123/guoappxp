import 'dart:io';

import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../android_exo_player.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../media_engine.dart';
import '../../models.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';

Player _mpvPlayer() => Player(
  configuration: const PlayerConfiguration(
    bufferSize: 32 * 1024 * 1024,
    logLevel: MPVLogLevel.error,
  ),
);

/// Android ExoPlayer 内核。单实例队列无感连播由 Kotlin 侧维护，
/// Dart 只负责把播放列表喂进去。
Player _exoPlayer({required bool software, required bool lowMemory}) {
  final configuration = const PlayerConfiguration();
  return Player(
    configuration: configuration,
    platformPlayer: AndroidExoPlayer(
      configuration: configuration,
      software: software,
      lowMemory: lowMemory,
    ),
  );
}

class PlaybackHandle {
  PlaybackHandle({
    required AppRepository repository,
    required LocalStore store,
    required DramaDetail detail,
    required int index,
    double position = 0,
    bool autoplay = true,
    bool preopen = true,
    bool television = false,
  }) {
    // 媒体引擎改成惰性初始化了，这里必须兜底：没起来就现场拉起，
    // 拉不起来直接抛，让上层显示「播放内核初始化失败」而不是崩溃。
    MediaEngine.ensureMediaEngineSync();
    final preferences = store.playbackPreferences;
    final decoder = preferences.televisionDecoder;
    final useExoPlayer =
        Platform.isAndroid &&
        preferences.androidEngine == AndroidPlayerEngine.exoplayer;
    final Player main;
    final Player? standby;
    final Player Function()? standbyFactory;
    if (useExoPlayer) {
      // ExoPlayer 自己维护接下来的两集队列，不需要另起待机播放器。
      main = _exoPlayer(
        software: decoder == TelevisionDecoder.software,
        lowMemory: television,
      );
      standby = null;
      standbyFactory = null;
    } else {
      main = _mpv(decoder);
      standby = preopen ? _mpv(decoder) : null;
      // 第二台待机播放器：当前集之后预开两集，切集时直接换机播放。
      standbyFactory = preopen ? () => _mpv(decoder) : null;
    }
    session = PlaybackSession(
      repository: repository,
      store: store,
      detail: detail,
      player: main,
      standby: standby,
      standbyFactory: standbyFactory,
      // ExoPlayer 打不开时自动回退 mpv，用户无感（#144）。
      nativeFallback: useExoPlayer ? () => _mpv(decoder) : null,
      index: index,
      position: position,
      autoplay: autoplay,
    );
  }

  /// 接管一个已经存在的会话（底部迷你控制条点回播放页时用），
  /// 不新建播放器，播放位置和线路都保留。
  PlaybackHandle.forSession(this.session);

  late final PlaybackSession session;
  final _videos = <Player, VideoController>{};

  VideoController video(Player player) =>
      _videos[player] ??= VideoController(player);

  Player _mpv(TelevisionDecoder decoder) {
    final player = _mpvPlayer();
    final configuration = VideoControllerConfiguration(
      enableHardwareAcceleration: true,
    );
    _videos[player] = VideoController(player, configuration: configuration);
    return player;
  }

  void dispose() => session.dispose();
}
