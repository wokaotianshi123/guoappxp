import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import '../../app_device.dart';
import '../../background_playback.dart';
import '../../local_store.dart';
import '../../picture_in_picture.dart';
import '../../playback_session.dart';
import '../app_scope.dart';
import 'audio_player_page.dart';
import 'feed_player_page.dart';
import 'landscape_player_page.dart';
import 'mini_player.dart';
import 'playback_handle.dart';
import 'player_page.dart';
import 'portrait_player_page.dart';
import 'television_player_page.dart';
import 'window_fullscreen.dart';

class PlaybackPage extends StatefulWidget {
  const PlaybackPage({
    super.key,
    required this.store,
    required this.handle,
    this.feed = false,
    this.onOpenDetail,
  });
  final LocalStore store;
  final PlaybackHandle handle;

  /// 推荐流里的一屏：整屏只留沉浸浮层，不分竖屏 / 横屏 / 桌面面板。
  final bool feed;
  final VoidCallback? onOpenDetail;

  @override
  State<PlaybackPage> createState() => _PlaybackPageState();
}

class _PlaybackPageState extends State<PlaybackPage> {
  final _padFullscreen = ValueNotifier(false);
  bool _windowFullscreen = false;
  final _pageScope = FocusScopeNode(debugLabel: 'playbackPage');
  final _pip = PictureInPicture.instance;
  late bool _wideVideo = _measure();
  late bool _audio = _session.audio;
  MediaQueryData? _media;
  bool _shown = false;
  bool _locked = false;

  /// 首帧加载期间只构建一层极简加载页，不搭整棵播放页 widget 树。
  ///
  /// 详情页 → 播放页的转场动画靠 Ticker 逐帧推进，UI 线程越轻越不容易掉帧。
  /// 加载这几秒里把 SurfaceView、控制浮层、弹幕画布全撤掉，转场就能走完；
  /// 会话和播放器照常在后台加载，[PlaybackSession.loading] 一变就切回来。
  bool _bareLoading = false;
  Player? _bound;
  StreamSubscription<bool>? _playing;
  bool _forceDispose = false;
  BackgroundPlaybackController? _backgroundPlayback;
  bool _televisionCached = false;

  PlaybackSession get _session => widget.handle.session;

  bool _measure() =>
      _session.aspectKnown && _session.aspectRatio >= 1 && !_session.audio;

  bool get _television => _televisionCached;

  @override
  void initState() {
    super.initState();
    _session.addListener(_changed);
    _bareLoading = _session.loading;
    _padFullscreen.addListener(_padFullscreenChanged);
    _pip.addListener(_pipChanged);
    _pip.onAction = _action;
    _bind();
    WidgetsBinding.instance.addPostFrameCallback((_) => _sync());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // dispose() 里不能再碰 context，依赖变化时把要用的东西先缓存下来。
    _backgroundPlayback = AppScope.of(context).backgroundPlayback;
    _televisionCached = AppScope.formFactorOf(context) == FormFactor.television;
    _session.setDocked(false);
  }

  @override
  void dispose() {
    _session.removeListener(_changed);
    _pip.removeListener(_pipChanged);
    if (_pip.onAction == _action) _pip.onAction = null;
    _pip.clear();
    if (_pip.window) unawaited(_restore());
    unawaited(_playing?.cancel());
    _pageScope.dispose();
    if (_padFullscreen.value) _applyPadFullscreen(false);
    _padFullscreen.dispose();
    unawaited(AppDevice.resetBrightness());
    if (!_dockOnExit()) widget.handle.dispose();
    super.dispose();
  }

  /// 退出播放页时是否把会话交给底部迷你控制条继续播。
  /// 只有「退出播放页后继续播放」开着、且不是主动关播放器时才接管。
  bool _dockOnExit() {
    final background = _backgroundPlayback;
    if (background == null || _forceDispose) return false;
    if (_television) return false;
    if (!widget.store.playbackPreferences.keepPlayingOnExit) return false;
    if (!_session.usable || widget.store.locked) return false;
    if (_session.paused || _session.error != null) return false;
    background.dock(widget.handle, deferNotify: true);
    return true;
  }

  void _changed() {
    _bind();
    _sync();
    final wide = _measure();
    final audio = _session.audio;
    final loading = _session.loading;
    if (wide != _wideVideo || audio != _audio || loading != _bareLoading) {
      setState(() {
        _wideVideo = wide;
        _audio = audio;
        _bareLoading = loading;
      });
    }
    if (_session.locked != _locked) {
      _locked = _session.locked;
      _holdOrientation(_locked);
    }
  }

  void _holdOrientation(bool locked) {
    if (desktopPlatform) return;
    if (!locked) {
      unawaited(AppDevice.releaseHeldOrientation());
      return;
    }
    final landscape =
        (_media ?? MediaQuery.of(context)).orientation == Orientation.landscape;
    unawaited(AppDevice.holdOrientation(landscape: landscape));
  }

  void _bind() {
    final player = _session.player;
    if (identical(player, _bound)) return;
    _bound = player;
    unawaited(_playing?.cancel());
    _playing = player.stream.playing.listen((_) => _sync());
  }

  void _sync() {
    if (!mounted) return;
    final session = _session;
    final playing = session.player.state.playing;
    _pip.update(
      aspectRatio: session.aspectRatio,
      playing: playing,
      hasPrevious: session.hasPrevious,
      hasNext: session.hasNext,
      autoEnter:
          playing &&
          !widget.feed &&
          !_television &&
          !_audio &&
          widget.store.playbackPreferences.autoPictureInPicture,
    );
    _pip.resize(session.aspectRatio);
  }

  void _pipChanged() {
    if (!mounted) return;
    final shown = _pip.shown;
    if (shown && !_shown) _closeRoutesAbove();
    if (!shown && _shown) _pageScope.requestFocus();
    _shown = shown;
    if (!_television) {
      _session.setForeground(
        playerVisible(WidgetsBinding.instance.lifecycleState),
      );
    }
    _sync();
    setState(() {});
  }

  void _closeRoutesAbove() {
    final route = ModalRoute.of(context);
    if (route == null || route.isCurrent) return;
    Navigator.of(context).popUntil((other) => other == route);
  }

  void _action(String action) {
    switch (action) {
      case 'toggle':
        _session.togglePlayback();
      case 'previous':
        unawaited(_session.previous());
      case 'next':
        unawaited(_session.next());
    }
  }

  Future<void> _enterMini() async {
    _closeRoutesAbove();
    _session.setLocked(false);
    await _pip.enter(_session.aspectRatio, frame: widget.store.miniWindow);
  }

  Future<void> _restore() async {
    final frame = await _pip.exit();
    if (frame != null) {
      unawaited(widget.store.setMiniWindow(frame).catchError((Object _) {}));
    }
  }

  Future<void> _close() async {
    _forceDispose = true;
    await _restore();
    if (mounted) Navigator.pop(context);
  }

  KeyEventResult _key(FocusNode _, KeyEvent event) {
    if (widget.feed) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final size = MediaQuery.sizeOf(context);
    final form = AppScope.formFactorOf(context);
    if (!desktopPlatform ||
        form != FormFactor.window && form != FormFactor.pad ||
        _padFullscreen.value ||
        _windowFullscreen ||
        size.width > size.height ||
        key != LogicalKeyboardKey.f11 &&
            key != LogicalKeyboardKey.enter &&
            key != LogicalKeyboardKey.numpadEnter) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent) _padFullscreen.value = true;
    return KeyEventResult.handled;
  }

  void _padFullscreenChanged() {
    _applyPadFullscreen(_padFullscreen.value);
    setState(() {});
  }

  void _applyPadFullscreen(bool full) {
    if (desktopPlatform) {
      unawaited(setWindowFullScreen(full));
      return;
    }
    unawaited(
      AppDevice.setPlayerOrientation(
        full ? PlayerOrientation.lockedLandscape : PlayerOrientation.auto,
      ),
    );
    unawaited(
      SystemChrome.setEnabledSystemUIMode(
        full ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      ).catchError((Object _) {}),
    );
  }

  @override
  Widget build(BuildContext context) {
    final live = MediaQuery.of(context);
    final shown = _pip.shown || _pip.leaving && live.size != _media?.size;
    if (!shown || _media == null) _media = live;
    // 推荐流（feed）在电视上是整页里的一屏，它自己的按键交给外层推荐页处理：
    // 这里的焦点作用域如果自动抢焦点，一个占满整屏的节点会把右上角的三个
    // 按钮和浮层右侧那一列都罩住，遥控器不但走不到，还再也退不出去。
    // 同时把方向遍历的边界改成「交给父作用域」，浮层右侧走到头时能回到
    // 顶部导航与别的标签页。
    final loose = widget.feed && _television;
    _pageScope.directionalTraversalEdgeBehavior = loose
        ? TraversalEdgeBehavior.parentScope
        // 其余形态保持默认（到边就停），不要在播放页里绕圈跳到别的控件上。
        : TraversalEdgeBehavior.stop;
    // 首帧加载：屏上只留一层极简加载动画，其他显示全部撤掉。
    // 详情页 → 播放页的转场动画在这几秒里跑，UI 线程越轻越不容易冻在中途。
    // 会话仍在后台加载，loading 一结束 _changed() 就会切回完整播放页。
    // PiP / 迷你窗形态不走这条（那时页面本来就不可见）。
    if (_bareLoading && !shown) {
      return _bareLoadingPage();
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        FocusScope(
          node: _pageScope,
          autofocus: !loose,
          onKeyEvent: _key,
          child: Offstage(
            offstage: shown,
            child: MediaQuery(
              data: _media!,
              child: Builder(builder: _page),
            ),
          ),
        ),
        if (shown)
          _pip.window
              ? MiniWindowView(
                  handle: widget.handle,
                  onRestore: () => unawaited(_restore()),
                  onClose: () => unawaited(_close()),
                )
              : PictureInPictureView(handle: widget.handle),
      ],
    );
  }

  /// 加载期间的唯一一层 UI：不建 PlayerVideo / 弹幕 / 控制浮层。
  Widget _bareLoadingPage() {
    final message = _session.loadingMessage.isEmpty
        ? '正在缓冲视频…'
        : _session.loadingMessage;
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Material(
        color: Colors.black,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 16),
              Text(
                message,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white, fontSize: 14),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _page(BuildContext context) {
    if (widget.feed) {
      return FeedPlayerPage(
        store: widget.store,
        handle: widget.handle,
        onOpenDetail: widget.onOpenDetail,
      );
    }
    final form = AppScope.formFactorOf(context);
    final mini = _pip.available ? () => unawaited(_enterMini()) : null;
    if (_audio && form != FormFactor.television) {
      return AudioPlayerPage(
        store: widget.store,
        handle: widget.handle,
        onMiniWindow: mini,
      );
    }
    if (desktopPlatform) {
      final size = MediaQuery.sizeOf(context);
      return switch (form) {
        FormFactor.phone when _wideVideo => LandscapePlayerPage(
          store: widget.store,
          handle: widget.handle,
          onMiniWindow: mini,
        ),
        FormFactor.phone => PortraitPlayerPage(
          store: widget.store,
          handle: widget.handle,
          onMiniWindow: mini,
        ),
        FormFactor.pad => _padPage(context, mini),
        FormFactor.window
            when !_windowFullscreen &&
                (_padFullscreen.value || size.width <= size.height) =>
          _padPage(context, mini),
        FormFactor.window => PlayerPage(
          store: widget.store,
          handle: widget.handle,
          onWindowFullscreen: (value) => _windowFullscreen = value,
          onMiniWindow: mini,
        ),
        FormFactor.television => TelevisionPlayerPage(handle: widget.handle),
      };
    }
    final portraitStyle = widget.store.playbackPreferences.portraitStyleForWide;
    return switch (form) {
      FormFactor.pad || FormFactor.window => _padPage(context, mini),
      FormFactor.phone
          when _wideVideo &&
              !(portraitStyle &&
                  MediaQuery.orientationOf(context) == Orientation.portrait) =>
        LandscapePlayerPage(
          store: widget.store,
          handle: widget.handle,
          followSensor: !portraitStyle,
          onMiniWindow: mini,
        ),
      FormFactor.phone => PortraitPlayerPage(
        store: widget.store,
        handle: widget.handle,
        onFullscreen: _wideVideo
            ? () => unawaited(
                AppDevice.setPlayerOrientation(PlayerOrientation.landscape),
              )
            : null,
        onMiniWindow: mini,
      ),
      FormFactor.television => TelevisionPlayerPage(handle: widget.handle),
    };
  }

  Widget _padPage(BuildContext context, VoidCallback? mini) {
    final size = MediaQuery.sizeOf(context);
    if (_padFullscreen.value || size.width > size.height) {
      return PlayerPage(
        store: widget.store,
        handle: widget.handle,
        padFullscreen: _padFullscreen,
        onMiniWindow: mini,
      );
    }
    final portraitStyle = widget.store.playbackPreferences.portraitStyleForWide;
    return _wideVideo && !portraitStyle
        ? LandscapePlayerPage(
            store: widget.store,
            handle: widget.handle,
            onFullscreen: () => _padFullscreen.value = true,
            onMiniWindow: mini,
          )
        : PortraitPlayerPage(
            store: widget.store,
            handle: widget.handle,
            onFullscreen: _wideVideo ? () => _padFullscreen.value = true : null,
            onMiniWindow: mini,
          );
  }
}
