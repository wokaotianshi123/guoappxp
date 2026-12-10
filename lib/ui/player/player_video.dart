import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show Factory;
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../android_exo_player.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';
import 'audio_artwork.dart';
import 'playback_handle.dart';

class PlayerVideo extends StatelessWidget {
  const PlayerVideo({
    super.key,
    required this.handle,
    required this.player,
    this.fit = VideoFit.auto,
  });
  final PlaybackHandle handle;
  final Player player;
  final VideoFit fit;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: handle.session,
    builder: (context, _) => StreamBuilder(
      stream: player.stream.tracks,
      initialData: player.state.tracks,
      builder: (context, snapshot) {
        final session = handle.session;
        // ExoPlayer 内核下 `audioOnly` 不可信：它的 Tracks 是我们自己拼的，
        // 视频轨解码不了时也报「无视频」，会误显示封面（#292）。
        // 这里只信「这一集本来就是音频」（session.audio），其余一律给视频区，
        // 真播不出来由内核的无帧检测触发回退 mpv。
        final audio = session.audio ||
            (player.platform is! AndroidExoPlayer &&
                audioOnly(snapshot.requireData));
        return audio
            ? AudioArtwork(drama: session.detail.drama)
            : _video(context);
      },
    ),
  );

  Widget _video(BuildContext context) {
    // Android ExoPlayer 内核走 PlatformView / 纹理渲染，不经过 VideoController。
    final platform = player.platform;
    if (platform is AndroidExoPlayer) {
      return _ExoVideo(
        session: handle.session,
        player: player,
        platform: platform,
        fit: fit,
      );
    }
    final controller = handle.video(player);
    final video = Video(
      controller: controller,
      controls: NoVideoControls,
      fill: Colors.black,
      fit: BoxFit.fill,
      pauseUponEnteringBackgroundMode: false,
    );
    final ratio = MediaQuery.devicePixelRatioOf(context);
    return ColoredBox(
      color: Colors.black,
      child: StreamBuilder(
        stream: player.stream.videoParams,
        initialData: player.state.videoParams,
        builder: (context, snapshot) => LayoutBuilder(
          builder: (context, constraints) {
            final box = constraints.biggest;
            final source = videoDisplaySize(snapshot.requireData);
            final size = source == null || !box.isFinite || box.isEmpty
                ? box
                : fit.size(box, source, ratio);
            final sized = ClipRect(
              child: OverflowBox(
                minWidth: size.width,
                maxWidth: size.width,
                minHeight: size.height,
                maxHeight: size.height,
                child: video,
              ),
            );
            final output = size * ratio;
            if (!Platform.isWindows || !output.isFinite || output.isEmpty) {
              return sized;
            }
            return _OutputSize(
              controller: controller,
              box: output,
              child: sized,
            );
          },
        ),
      ),
    );
  }
}

class _OutputSize extends StatefulWidget {
  const _OutputSize({
    required this.controller,
    required this.box,
    required this.child,
  });
  final VideoController controller;
  final Size box;
  final Widget child;

  @override
  State<_OutputSize> createState() => _OutputSizeState();
}

class _OutputSizeState extends State<_OutputSize> {
  @override
  void initState() {
    super.initState();
    _VideoOutput.request(widget.controller, this, widget.box);
  }

  @override
  void didUpdateWidget(_OutputSize oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _VideoOutput.release(oldWidget.controller, this);
    }
    if (oldWidget.controller != widget.controller ||
        oldWidget.box != widget.box) {
      _VideoOutput.request(widget.controller, this, widget.box);
    }
  }

  @override
  void dispose() {
    _VideoOutput.release(widget.controller, this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _VideoOutput {
  _VideoOutput(this.controller) {
    _subscription = controller.player.stream.videoParams.listen(
      (_) => _schedule(),
    );
  }

  static final _outputs = <VideoController, _VideoOutput>{};

  static void request(VideoController controller, Object owner, Size box) {
    final output = _outputs[controller] ??= _VideoOutput(controller);
    output._boxes[owner] = box;
    output._schedule();
  }

  static void release(VideoController controller, Object owner) {
    final output = _outputs[controller];
    if (output == null) return;
    output._boxes.remove(owner);
    if (output._boxes.isNotEmpty) return;
    output._timer?.cancel();
    unawaited(output._subscription.cancel());
    _outputs.remove(controller);
  }

  final VideoController controller;
  final _boxes = <Object, Size>{};
  late final StreamSubscription<VideoParams> _subscription;
  Timer? _timer;

  void _schedule() {
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 300), _apply);
  }

  void _apply() {
    final params = controller.player.state.videoParams;
    final width = params.dw ?? params.w ?? 0;
    final height = params.dh ?? params.h ?? 0;
    if (width <= 0 || height <= 0 || _boxes.isEmpty) return;
    final scale = math.min(
      1.0,
      _boxes.values
          .map((box) => math.max(box.width / width, box.height / height))
          .reduce(math.max),
    );
    unawaited(
      controller
          .setSize(
            width: math.max(1, (width * scale).round()),
            height: math.max(1, (height * scale).round()),
          )
          .catchError((Object _) {}),
    );
  }
}

/// ExoPlayer 内核的画面输出。
///
/// 两种渲染路径二选一：
/// - SurfaceView 直通（Android 10+ 硬解）：原生 Surface 直接出图，零拷贝，支持帧率匹配；
/// - Flutter 纹理：软解或系统不支持直通时走这条，需要自己处理裁剪与旋转。
class _ExoVideo extends StatefulWidget {
  const _ExoVideo({
    required this.session,
    required this.player,
    required this.platform,
    this.fit = VideoFit.auto,
  });

  final PlaybackSession session;
  final Player player;
  final AndroidExoPlayer platform;
  final VideoFit fit;

  @override
  State<_ExoVideo> createState() => _ExoVideoState();
}

class _ExoVideoState extends State<_ExoVideo> {
  final _subscriptions = <StreamSubscription<dynamic>>[];
  bool _wakelock = false;

  /// 播放页可见时的进度采样间隔。离开页面（底部控制条 / 后台）会降到
  /// [_idleProgressInterval]，够保存进度就行，别一直 500ms 唤醒。
  static const _activeProgressInterval = Duration(milliseconds: 500);
  static const _idleProgressInterval = Duration(seconds: 2);

  @override
  void initState() {
    super.initState();
    // 播放页挂上了：按正常频率推进度。
    unawaited(
      widget.platform
          .setProgressInterval(_activeProgressInterval)
          .catchError((Object _) {}),
    );
    _bind();
  }

  @override
  void didUpdateWidget(_ExoVideo oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.player != widget.player ||
        oldWidget.session != widget.session) {
      _unbind(oldWidget.session);
      _bind();
    }
  }

  @override
  void dispose() {
    _unbind(widget.session);
    unawaited(WakelockPlus.disable().catchError((Object _) {}));
    // 离开播放页：进度改低频采样。会话可能还在后台 / 迷你条继续播，
    // 不能直接关掉轮询，否则保存进度会拿到旧位置。
    unawaited(
      widget.platform
          .setProgressInterval(_idleProgressInterval)
          .catchError((Object _) {}),
    );
    super.dispose();
  }

  void _bind() {
    widget.session.addListener(_syncWakelock);
    final stream = widget.player.stream;
    _subscriptions.addAll([
      stream.playing.listen((_) => _syncWakelock()),
      stream.buffering.listen((_) => _syncWakelock()),
      stream.completed.listen((_) => _syncWakelock()),
    ]);
    _syncWakelock();
  }

  void _unbind(PlaybackSession session) {
    session.removeListener(_syncWakelock);
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
  }

  /// 播放中（含缓冲）保持屏幕常亮，暂停或出错时释放。
  void _syncWakelock() {
    final state = widget.player.state;
    final session = widget.session;
    final active =
        state.playing ||
        (widget.player == session.player &&
            !session.paused &&
            session.error == null &&
            state.buffering &&
            !state.completed);
    if (active == _wakelock) return;
    _wakelock = active;
    unawaited(
      (active ? WakelockPlus.enable() : WakelockPlus.disable())
          .catchError((Object _) {}),
    );
  }

  @override
  Widget build(BuildContext context) {
    final platform = widget.platform;
    return ListenableBuilder(
      listenable: Listenable.merge([
        platform.surfaceViewId,
        platform.textureId,
        platform.videoCrop,
      ]),
      builder: (context, _) {
        final surfaceViewId = platform.surfaceViewId.value;
        if (surfaceViewId != null) {
          // SurfaceView 也要按比例：默认原视频比例，不拉伸（任务 5）。
          return _fitted(
            context,
            _ExoSurfaceView(
              key: ValueKey(surfaceViewId),
              playerId: surfaceViewId,
            ),
          );
        }
        final textureId = platform.textureId.value;
        if (textureId == null) return const ColoredBox(color: Colors.black);
        final rotation = widget.player.state.videoParams.rotate ?? 0;
        final crop = platform.videoCrop.value;
        final texture = Texture(
          textureId: textureId,
          filterQuality: FilterQuality.low,
        );
        Widget content = texture;
        if (crop.left > 0 ||
            crop.top > 0 ||
            crop.right < 1 ||
            crop.bottom < 1) {
          final widthFactor = (crop.right - crop.left).clamp(0.01, 1.0);
          final heightFactor = (crop.bottom - crop.top).clamp(0.01, 1.0);
          content = ClipRect(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final width = constraints.maxWidth / widthFactor;
                final height = constraints.maxHeight / heightFactor;
                return Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned(
                      left: -crop.left * width,
                      top: -crop.top * height,
                      width: width,
                      height: height,
                      child: texture,
                    ),
                  ],
                );
              },
            ),
          );
        }
        if (rotation % 360 != 0) {
          content = RotatedBox(quarterTurns: (rotation ~/ 90) % 4, child: content);
        }
        return _fitted(context, content);
      },
    );
  }

  /// 按 [VideoFit] 把画面摆进容器。
  ///
  /// 默认 `VideoFit.auto` 会保持原视频比例（等比缩放到容器内），
  /// 不再直接铺满容器——铺满就是拉伸，人物会被拉扁（任务 5）。
  /// 容器尺寸算好之后用 `OverflowBox` 居中裁剪，和 mpv 路径保持同一套算法。
  Widget _fitted(BuildContext context, Widget child) {
    final ratio = MediaQuery.devicePixelRatioOf(context);
    return ColoredBox(
      color: Colors.black,
      child: StreamBuilder(
        stream: widget.player.stream.videoParams,
        initialData: widget.player.state.videoParams,
        builder: (context, snapshot) => LayoutBuilder(
          builder: (context, constraints) {
            final box = constraints.biggest;
            final source = videoDisplaySize(snapshot.requireData);
            final size = source == null || !box.isFinite || box.isEmpty
                ? box
                : widget.fit.size(box, source, ratio);
            return ClipRect(
              child: OverflowBox(
                minWidth: size.width,
                maxWidth: size.width,
                minHeight: size.height,
                maxHeight: size.height,
                child: child,
              ),
            );
          },
        ),
      ),
    );
  }
}

/// SurfaceView 直通渲染（Android 10+ 硬解）。
///
/// 用 PlatformView 把原生 SurfaceView 贴到 Flutter 树里，视频帧不经 Dart 层，
/// 功耗和延迟都比纹理路径低（#328）。
class _ExoSurfaceView extends StatelessWidget {
  const _ExoSurfaceView({super.key, required this.playerId});

  static const _viewType = 'duanju/exo_surface_view';

  final int playerId;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ExcludeFocus(
      child: PlatformViewLink(
        viewType: _viewType,
        surfaceFactory: (context, controller) => AndroidViewSurface(
          controller: controller as AndroidViewController,
          gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
          // transparent：让点击穿透到上层的播放控制层。opaque 会把整块
          // SurfaceView 吃掉手势，播放页的单击/双击/长按全部失效。
          hitTestBehavior: PlatformViewHitTestBehavior.transparent,
        ),
        onCreatePlatformView: (params) {
          final controller = PlatformViewsService.initExpensiveAndroidView(
            id: params.id,
            viewType: _viewType,
            layoutDirection:
                Directionality.maybeOf(context) ?? TextDirection.ltr,
            creationParams: {'playerId': playerId},
            creationParamsCodec: const StandardMessageCodec(),
            onFocus: () => params.onFocusChanged(true),
          );
          controller.addOnPlatformViewCreatedListener(
            params.onPlatformViewCreated,
          );
          unawaited(controller.create());
          return controller;
        },
      ),
    ),
  );
}
