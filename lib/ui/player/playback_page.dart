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
  Player? _bound;
  StreamSubscription<bool>? _playing;
  bool _forceDispose = false;
  BackgroundPlaybackController? _backgroundPlayback;
  bool _televisionCached = false;

  PlaybackSession get _session => widget.handle.session;

  /// 当前应按横屏页还是竖屏页构建。
  ///
  /// 切集时新片源还没加载，`aspectKnown` 会短暂变 false。这里必须粘住上一次
  /// 的结果，否则 `_wideVideo` 翻回 false → 页面从 LandscapePlayerPage 切成
  /// PortraitPlayerPage，横屏页 dispose 里释放方向锁，就"跳出横屏变竖屏"了。
  /// 只有明确知道是新宽片（aspectRatio >= 1）或音频片时才翻转。
  bool _measure() {
    if (_session.audio) return false;
    if (!_session.aspectKnown) {
      // 首次初始化时 _wideVideo 还没值，用屏幕方向兜底；之后一律粘住。
      return _wideVideoInitialized
          ? _wideVideo
          : _media != null && _media!.orientation == Orientation.landscape;
    }
    _wideVideoInitialized = true;
    return _session.aspectRatio >= 1;
  }

  bool _wideVideoInitialized = false;

  /// 画面比例迟迟拿不到时的兜底计时：最多等这么久就先按竖屏显示。
  ///
  /// 一旦确认过比例（或兜底超时）就把 [_aspectSettled] 锁死为 true，
  /// 之后即使会话状态回退也绝不再切回占位页——否则会出现整页黑屏只有
  /// 转圈、声音却已经在播的卡死状态。
  bool _aspectSettled = false;
  Timer? _aspectTimer;

  bool get _aspectResolved =>
      _session.audio || _session.aspectKnown || _session.error != null;

  void _settleAspect() {
    if (_aspectSettled) return;
    _aspectTimer?.cancel();
    _aspectTimer = null;
    _aspectSettled = true;
  }

  bool get _television => _televisionCached;

  @override
  void initState() {
    super.initState();
    _session.addListener(_changed);
    _padFullscreen.addListener(_padFullscreenChanged);
    _pip.addListener(_pipChanged);
    _pip.onAction = _action;
    _bind();
    if (_aspectResolved) {
      _aspectSettled = true;
    } else {
      _aspectTimer = Timer(const Duration(milliseconds: 900), () {
        _aspectTimer = null;
        if (!mounted || _aspectSettled || _aspectResolved) return;
        setState(() => _aspectSettled = true);
      });
    }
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
    _aspectTimer?.cancel();
    _aspectTimer = null;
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
    // 比例到手后立刻落页；已经落页过就不再回头，避免占位页把播放页顶掉。
    final settle = _aspectResolved && !_aspectSettled;
    if (settle) _settleAspect();
    if (wide != _wideVideo || audio != _audio || settle) {
      setState(() {
        _wideVideo = wide;
        _audio = audio;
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

  /// 当前布局是否取决于画面比例（竖屏 / 横屏页二选一）。
  bool _layoutDependsOnAspect(BuildContext context) {
    final form = AppScope.formFactorOf(context);
    if (form == FormFactor.phone) return true;
    if (form == FormFactor.television) return false;
    final size = MediaQuery.sizeOf(context);
    if (form == FormFactor.window && _windowFullscreen) return false;
    return !(_padFullscreen.value || size.width > size.height);
  }

  /// 选页用的稳定 key：只有真正换了页面类型才做过渡动画。
  String _layoutKey(BuildContext context) {
    if (widget.feed) return 'feed';
    final form = AppScope.formFactorOf(context);
    final size = MediaQuery.sizeOf(context);
    if (_audio) return 'audio';
    if (form == FormFactor.phone) return _wideVideo ? 'landscape' : 'portrait';
    if (form == FormFactor.television) return 'television';
    if (form == FormFactor.pad || form == FormFactor.window) {
      if (_padFullscreen.value || size.width > size.height) return 'pad-wide';
      return _wideVideo ? 'pad-landscape' : 'pad-portrait';
    }
    return 'page';
  }

  Widget _page(BuildContext context) {
    // 刚进播放页、画面比例还没确定时先不选竖屏/横屏页：放一块纯黑过渡，
    // 等 videoParams 到手后直接落到正确的页面并淡入，避免先竖屏再横跳。
    // _aspectSettled 是单向锁：最多只占位到超时/比例确认，绝不会卡死。
    final pending =
        !widget.feed && !_aspectSettled && _layoutDependsOnAspect(context);
    final Widget child;
    if (pending) {
      child = const _AspectPlaceholder(key: ValueKey('aspect-pending'));
    } else {
      child = KeyedSubtree(
        key: ValueKey(_layoutKey(context)),
        child: _pageBody(context),
      );
    }
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 260),
      reverseDuration: const Duration(milliseconds: 200),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: (child, animation) => FadeTransition(
        opacity: animation,
        child: ScaleTransition(
          scale: Tween<double>(begin: .985, end: 1).animate(animation),
          child: child,
        ),
      ),
      child: child,
    );
  }

  Widget _pageBody(BuildContext context) {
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

/// 画面比例未定前的纯黑占位：只显示一个小加载圈，不提前搭竖屏/横屏页。
class _AspectPlaceholder extends StatelessWidget {
  const _AspectPlaceholder({super.key});

  @override
  Widget build(BuildContext context) => const ColoredBox(
    color: Colors.black,
    child: Center(
      child: SizedBox.square(
        dimension: 16,
        child: CircularProgressIndicator(
          strokeWidth: 1.4,
          color: Colors.white70,
        ),
      ),
    ),
  );
}
