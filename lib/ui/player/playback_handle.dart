import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../media_engine.dart';
import '../../models.dart';
import '../../playback_session.dart';
import '../../player_setup.dart';

class PlaybackHandle {
  PlaybackHandle({
    required AppRepository repository,
    required LocalStore store,
    required DramaDetail detail,
    required int index,
    double position = 0,
    bool autoplay = true,
    bool preopen = true,
    PlaybackPlan? directPlan,
  }) {
    // 媒体引擎改成惰性初始化了，这里必须兜底：没起来就现场拉起，
    // 拉不起来直接抛，让上层显示「播放内核初始化失败」而不是崩溃。
    MediaEngine.ensureMediaEngineSync();
    final main = _newMpvPlayer();
    final standby = preopen ? _newMpvPlayer() : null;
    // 第二台待机播放器：当前集之后预开两集，切集时直接换机播放。
    // 开启 60 帧补帧时不再扩到第三台：插值渲染吃 GPU/显存，多一台播放器
    // 就多一套 D3D/GL 上下文，容易闪退；保留一台待机仍能无感切下一集。
    final interpolationEnabled =
        store.playbackPreferences.effectiveFrameInterpolation;
    final standbyFactory =
        preopen && !interpolationEnabled ? _newMpvPlayer : null;
    session = PlaybackSession(
      repository: repository,
      store: store,
      detail: detail,
      player: main,
      standby: standby,
      standbyFactory: standbyFactory,
      index: index,
      position: position,
      autoplay: autoplay,
      directPlan: directPlan,
    );
  }

  /// 接管一个已经存在的会话（底部迷你控制条点回播放页时用），
  /// 不新建播放器，播放位置和线路都保留。
  PlaybackHandle.forSession(this.session);

  late final PlaybackSession session;
  final _videos = <Player, VideoController>{};

  VideoController _controllerFor(Player player) =>
      _videos[player] ??= VideoController(
        player,
        configuration: const VideoControllerConfiguration(
          enableHardwareAcceleration: true,
        ),
      );

  Player _newMpvPlayer() {
    final player = createMpvPlayer();
    _controllerFor(player);
    return player;
  }

  VideoController video(Player player) => _controllerFor(player);

  void dispose() => session.dispose();
}
