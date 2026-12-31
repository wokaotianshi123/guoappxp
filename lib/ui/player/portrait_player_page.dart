import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import '../../local_store.dart';
import '../../models.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';
import '../app_scope.dart';
import '../downloads/download_actions.dart';
import '../theme/app_theme.dart';
import '../theme/motion.dart';
import '../v3/v3_controls.dart';
import '../v3/v3_tokens.dart';
import '../widgets/contained_slider.dart';
import '../widgets/follow_button.dart';
import 'danmaku_overlay.dart';
import 'playback_speed_slider.dart';
import 'episode_grid.dart';
import 'fade_presence.dart';
import 'level_drag.dart';
import 'mini_player.dart';
import 'playback_sheets.dart';
import 'player_intro.dart';
import 'playback_handle.dart';
import 'player_lock.dart';
import 'player_overlays.dart';
import 'player_surface.dart';
import 'player_video.dart';
import 'swipe_controls.dart';

const _maskHeight = 68.0;

String _status(Drama drama) =>
    drama.releaseLabel == '状态未知' ? '' : '${drama.releaseLabel} · ';

class PortraitPlayerPage extends StatefulWidget {
  const PortraitPlayerPage({
    super.key,
    required this.store,
    required this.handle,
    this.onFullscreen,
    this.onMiniWindow,
  });
  final LocalStore store;
  final PlaybackHandle handle;
  final VoidCallback? onFullscreen;
  final VoidCallback? onMiniWindow;

  @override
  State<PortraitPlayerPage> createState() => _PortraitPlayerPageState();
}

class _PortraitPlayerPageState extends State<PortraitPlayerPage>
    with WidgetsBindingObserver {
  late final _pages = PageController(initialPage: _session.index);
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  Player? _bound;
  Timer? _hintTimer;
  String _hint = '';
  bool _scrolling = false;
  bool _edgeHinted = false;
  bool _holding = false;
  int _sheets = 0;
  bool _lockArmed = false;
  int _heldIndex = -1;
  bool _dragging = false;
  double? _seekValue;
  double? _seekTarget;
  Timer? _seekTimer;
  Timer? _idleTimer;
  bool _idle = false;
  bool _quietSwitch = false;
  late bool _lastPaused = _session.paused;
  late int _lastIndex = _session.index;
  bool _immersive = false;
  EdgeInsets _bars = EdgeInsets.zero;
  final _pointers = <int, Offset>{};
  double? _pinchFrom;
  double _pinchBase = 1;
  double _zoom = 1;
  bool _snapping = false;

  PlaybackSession get _session => widget.handle.session;

  /// 设置 › 播放里的「滑动调节亮度/音量」，默认开启。
  bool get _levelsEnabled => _session.store.playbackPreferences.swipeLevels;

  bool get _candy => widget.store.candyLayout;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _session.addListener(_changed);
    _bind();
    _wake();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _session.removeListener(_changed);
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _hintTimer?.cancel();
    _seekTimer?.cancel();
    _idleTimer?.cancel();
    if (_immersive) {
      unawaited(
        SystemChrome.setEnabledSystemUIMode(
          SystemUiMode.edgeToEdge,
        ).catchError((Object _) {}),
      );
    }
    _pages.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      _session.setForeground(playerVisible(state));

  void _bind() {
    final player = _session.player;
    if (identical(player, _bound)) return;
    _bound = player;
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
    final stream = player.stream;
    _subscriptions.add(
      stream.position.listen((position) {
        final target = _seekTarget;
        if (target != null && (position.inMilliseconds - target).abs() < 1000) {
          _endSeek();
        }
      }),
    );
    for (final changes in [stream.duration, stream.buffering, stream.playing]) {
      _subscriptions.add(changes.listen((_) => _refresh()));
    }
  }

  void _changed() {
    _bind();
    if (_holding && _session.index != _heldIndex) _pressEnd();
    if (!_scrolling &&
        _pages.hasClients &&
        _pages.page?.round() != _session.index) {
      _pages.jumpToPage(_session.index);
    }
    _refresh();
  }

  void _wake() {
    _idleTimer?.cancel();
    _idle = false;
    _quietSwitch = false;
    _idleTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _idle = true);
    });
  }

  /// 切集时把控件直接收起：不弹选集条 / 详情条，先无感加载，
  /// 用户点屏幕（暂停）或主动操作时才让控件回来。
  void _quietSwitchOver() {
    _idleTimer?.cancel();
    _idle = true;
    _quietSwitch = true;
  }

  bool get _chromeShown =>
      !_session.locked &&
      (!_session.store.playbackPreferences.autoHideControls ||
          !_idle ||
          _dragging ||
          _session.paused ||
          _session.error != null ||
          _session.starting && !_quietSwitch);

  void _lock() {
    if (_holding) _pressEnd();
    unawaited(HapticFeedback.selectionClick());
    _session.setLocked(true);
    _say('已锁定，点屏幕显示锁图标');
  }

  void _unlock() {
    unawaited(HapticFeedback.selectionClick());
    _session.setLocked(false);
    _wake();
    _say('已解锁');
  }

  void _syncSystemBars() {
    final immersive =
        !desktopPlatform &&
        _session.store.playbackPreferences.hideSystemBars &&
        !_chromeShown;
    if (immersive == _immersive) return;
    _immersive = immersive;
    unawaited(
      SystemChrome.setEnabledSystemUIMode(
        immersive ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      ).catchError((Object _) {}),
    );
  }

  Widget _chrome(Widget child) {
    final shown = _chromeShown;
    return IgnorePointer(
      ignoring: !shown,
      child: AnimatedOpacity(
        opacity: shown ? 1 : 0,
        duration: Motion.of(context, Motion.medium),
        curve: Motion.standard,
        child: child,
      ),
    );
  }

  void _refresh() {
    final switched = _session.index != _lastIndex;
    if (_session.paused != _lastPaused || switched) {
      // 切集默认不留控件：不管切之前控件是不是还亮着，切完都直接收起，
      // 等用户点屏幕再显示。
      final quiet = switched && !_session.paused;
      _lastPaused = _session.paused;
      _lastIndex = _session.index;
      if (quiet) {
        _quietSwitchOver();
      } else {
        _wake();
      }
    }
    if (mounted) setState(() {});
  }

  void _endSeek() {
    _seekTimer?.cancel();
    _seekTarget = null;
    _seekValue = null;
  }

  void _say(String text) {
    _hintTimer?.cancel();
    setState(() => _hint = text);
    _hintTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => _hint = '');
    });
  }

  bool _scrolled(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    final metrics = notification.metrics;
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _edgeHinted = false;
      setState(() => _scrolling = true);
    } else if (notification is ScrollUpdateNotification && _scrolling) {
      if (!_edgeHinted && metrics.pixels < metrics.minScrollExtent - 40) {
        _edgeHinted = true;
        _say('已经是第一集');
      } else if (!_edgeHinted &&
          metrics.pixels > metrics.maxScrollExtent + 40) {
        _edgeHinted = true;
        _say('已经是最后一集');
      }
    } else if (notification is ScrollEndNotification) {
      final page = (metrics.pixels / metrics.viewportDimension).round();
      if (_scrolling) setState(() => _scrolling = false);
      if (page != _session.index &&
          page >= 0 &&
          page < _session.detail.episodes.length) {
        unawaited(_session.play(page));
        setState(_quietSwitchOver);
      }
    }
    return false;
  }

  void _wheel(PointerSignalEvent event) {
    if (_session.locked) return;
    if (event is! PointerScrollEvent || event.scrollDelta.dy == 0) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      if (_scrolling) return;
      final target = _session.index + (event.scrollDelta.dy > 0 ? 1 : -1);
      if (target < 0) return _say('已经是第一集');
      if (target >= _session.detail.episodes.length) {
        return _say('已经是最后一集');
      }
      setState(() => _scrolling = true);
      unawaited(
        _pages.animateToPage(
          target,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOutCubic,
        ),
      );
    });
  }

  double _fitWidth(VideoFit fit, Size video) => fit
      .size(
        MediaQuery.sizeOf(context),
        video,
        MediaQuery.devicePixelRatioOf(context),
      )
      .width;

  (double, double) get _zoomRange {
    final video = _session.videoSize;
    if (video == null || MediaQuery.sizeOf(context).isEmpty) return (1, 1);
    final width = _fitWidth(_session.videoFit, video);
    return (
      _fitWidth(VideoFit.auto, video) / width,
      _fitWidth(VideoFit.crop, video) / width,
    );
  }

  bool get _pinching => _pinchFrom != null;

  double get _span {
    final [first, second, ...] = _pointers.values.toList();
    return (first - second).distance;
  }

  void _pointerDown(PointerDownEvent event) {
    if (_session.locked) return;
    _pointers[event.pointer] = event.position;
    if (_pointers.length != 2) return;
    if (_holding) _pressEnd();
    setState(() {
      _pinchFrom = math.max(_span, 1);
      _pinchBase = _zoom;
    });
  }

  void _pointerMove(PointerMoveEvent event) {
    if (_session.locked) return;
    if (!_pointers.containsKey(event.pointer)) return;
    _pointers[event.pointer] = event.position;
    final from = _pinchFrom;
    if (from == null || _pointers.length != 2) return;
    final (low, high) = _zoomRange;
    setState(() => _zoom = (_pinchBase * _span / from).clamp(low, high));
  }

  void _pointerUp(PointerEvent event) {
    final from = _pinchFrom;
    if (from != null && _pointers.length == 2) _settleZoom();
    _pointers.remove(event.pointer);
    if (_pointers.isEmpty && from != null) setState(() => _pinchFrom = null);
  }

  void _settleZoom() {
    final fit = _session.videoFit;
    final video = _session.videoSize;
    final (low, high) = _zoomRange;
    final threshold = fit == VideoFit.crop
        ? high - (high - low) * .3
        : low + (high - low) * .3;
    final target =
        video == null || high - low <= .01 || (_zoom - _pinchBase).abs() < .05
        ? fit
        : _zoom > threshold
        ? VideoFit.crop
        : VideoFit.auto;
    if (target == fit) return setState(() => _zoom = 1);
    setState(() {
      _snapping = true;
      _zoom *= _fitWidth(fit, video!) / _fitWidth(target, video);
    });
    unawaited(
      _session.setVideoFit(target).catchError((Object _) => _saveFailed()),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() {
        _snapping = false;
        _zoom = 1;
      });
    });
    unawaited(HapticFeedback.selectionClick());
    _say(target == VideoFit.crop ? '画面比例：裁切，双指捏合恢复' : '画面比例：自动');
  }

  void _pressStart(LongPressStartDetails details, double width) {
    final x = details.localPosition.dx;
    if (x < width / 5 || x > width * 4 / 5) {
      if (!_session.boostLocked) _session.holdBoost();
      unawaited(HapticFeedback.selectionClick());
      setState(() {
        _holding = true;
        _heldIndex = _session.index;
        _lockArmed = false;
      });
    } else {
      unawaited(HapticFeedback.selectionClick());
      unawaited(_openSettings());
    }
  }

  void _pressMove(LongPressMoveUpdateDetails details) {
    if (!_holding) return;
    final height = MediaQuery.sizeOf(context).height;
    final armed =
        details.localOffsetFromOrigin.dy >= height / 3 ||
        details.globalPosition.dy >= height - _bars.bottom - _maskHeight;
    if (armed != _lockArmed) {
      unawaited(HapticFeedback.selectionClick());
      setState(() => _lockArmed = armed);
    }
  }

  void _pressEnd() {
    if (!_holding) return;
    if (_lockArmed) {
      _session.setBoostLocked(!_session.boostLocked);
    } else if (!_session.boostLocked) {
      _session.endBoost();
    }
    setState(() {
      _holding = false;
      _lockArmed = false;
    });
  }

  Future<void> _sheet(WidgetBuilder builder, {bool fitContent = false}) async {
    setState(() => _sheets++);
    try {
      await showPlayerSheet(
        context,
        builder,
        fitContent: fitContent,
        barrierColor: Colors.transparent,
      );
    } finally {
      if (mounted) setState(() => _sheets--);
    }
  }

  Future<void> _openSettings() => _sheet(
    (_) => PlaybackSettings(
      session: _session,
      onFailure: _saveFailed,
      onMiniWindow: widget.onMiniWindow,
    ),
  );

  Future<void> _openEpisodes() => _sheet(
    (_) => EpisodeSheet(
      session: _session,
      store: widget.store,
      onSeasons: () => unawaited(_openSeasons()),
      canDownload:
          AppScope.of(context).repository.supportsDownloads &&
          widget.store.canDownload,
      onDownload: (indexes) => unawaited(
        downloadEpisodes(context, widget.store, _session.detail, [
          for (final index in indexes) _session.detail.episodes[index],
        ]),
      ),
    ),
  );

  Future<void> _openSeasons() async {
    DramaSeason? picked;
    await _sheet(
      fitContent: true,
      (_) =>
          SeasonSheet(session: _session, onSeason: (season) => picked = season),
    );
    if (!mounted) return;
    if (picked case final season?) {
      await _playSeason(season);
    } else {
      await _openEpisodes();
    }
  }

  Future<void> _playSeason(DramaSeason season) async {
    if (_session.switchingSeason) return;
    if (!await _session.playSeason(season) && mounted) {
      _say('${season.label}切换失败，请稍后重试');
    }
  }

  void _saveFailed() {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('播放偏好未能保存，请重试')));
  }

  @override
  Widget build(BuildContext context) {
    final dark = playerTheme(context);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: AppTheme.systemBars(Brightness.dark),
      child: Theme(
        data: dark,
        child: PopScope(
          canPop: !_session.locked,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) _say('已锁定，点屏幕显示锁图标');
          },
          child: Scaffold(
            backgroundColor: Colors.black,
            body: Stack(
              fit: StackFit.expand,
              children: [
                Listener(
                  onPointerDown: _pointerDown,
                  onPointerMove: _pointerMove,
                  onPointerUp: _pointerUp,
                  onPointerCancel: _pointerUp,
                  child: NotificationListener<ScrollNotification>(
                    onNotification: _scrolled,
                    child: PageView.builder(
                      controller: _pages,
                      scrollDirection: Axis.vertical,
                      physics: _pinching || _session.locked
                          ? const NeverScrollableScrollPhysics()
                          : const _PagePhysics(),
                      itemCount: _session.detail.episodes.length,
                      itemBuilder: _page,
                    ),
                  ),
                ),
                IgnorePointer(ignoring: _scrolling, child: _controls(context)),
                PlayerLockOverlay(
                  locked: _session.locked,
                  alignments: [Alignment.topRight, Alignment.topLeft],
                  padding: EdgeInsets.only(
                    top: MediaQuery.paddingOf(context).top + 6,
                    left: 12,
                    right: 12,
                  ),
                  onUnlock: _unlock,
                  onBlocked: () => _say('已锁定，点击锁图标解锁'),
                ),
                // 菜单自身的系统蒙层设为透明，压暗交给这一层常驻控件：
                // 选集 → 选季 → 回到选集时计数始终大于 0，不会闪一下。
                IgnorePointer(
                  child: AnimatedOpacity(
                    opacity: _sheets > 0 ? 1 : 0,
                    duration: Motion.of(context, Motion.medium),
                    child: const ColoredBox(color: Colors.black54),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _page(BuildContext context, int index) {
    final session = _session;
    final current = index == session.index;
    final player = current ? session.player : session.playerFor(index);
    // 只在该页还没有播放器时留空：首帧/加载遮罩盖在上面即可，不要因为
    // starting 把 PlayerVideo 拆掉重建。Android 上视频纹理需要 Video 组件
    // 先挂载、再由原生回调挂上 Surface，中途拆装会让画面一直黑屏只剩声音
    // （横屏页一直是常驻挂载的，所以横屏视频不出现这个问题）。
    final waiting = player == null;
    return Listener(
      onPointerSignal: _wheel,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (!waiting)
            ClipRect(
              child: AnimatedScale(
                scale: _zoom,
                duration: _pinching || _snapping
                    ? Duration.zero
                    : Motion.of(context, Motion.medium),
                curve: Motion.standard,
                child: PlayerVideo(
                  key: ValueKey(player),
                  handle: widget.handle,
                  player: player,
                  fit: session.videoFit,
                ),
              ),
            ),
          FadePresence(
            duration: Motion.medium,
            child: current
                ? session.starting
                      ? PlaybackLoading(session: session)
                      : session.ready && session.stalled
                      ? const IgnorePointer(
                          child: Center(child: PlaybackBufferingIndicator()),
                        )
                      : null
                : player == null
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 16,
                      children: [
                        Text(
                          '第 ${session.detail.episodes[index].number} 集',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 22,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const PlaybackBufferingIndicator(),
                      ],
                    ),
                  )
                : null,
          ),
          if (current) ...[
            DanmakuOverlay(
              key: const ValueKey('danmaku'),
              controller: session.danmaku,
              video: session.videoSize,
              fit: session.videoFit,
              style: session.danmakuStyle,
            ),
            SwipeControls(
              key: const ValueKey('gestures'),
              session: session,
              enabled: !_pinching && !_session.locked,
              child: LayoutBuilder(
                builder: (context, constraints) => GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _pinching || _session.locked
                      ? null
                      : session.togglePlayback,
                  onLongPressStart: _pinching || _session.locked
                      ? null
                      : (details) => _pressStart(details, constraints.maxWidth),
                  onLongPressMoveUpdate: _session.locked ? null : _pressMove,
                  onLongPressEnd: _session.locked ? null : (_) => _pressEnd(),
                  onLongPressCancel: _session.locked ? null : _pressEnd,
                ),
              ),
            ),
            // 左边竖滑调亮度、右边竖滑调音量：只挂在两侧窄边上，
            // 中间照旧是 PageView 的「上下滑切集」，两边互不抢手势。
            if (!_pinching && !_session.locked && _levelsEnabled) ...[
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                child: LevelDrag(
                  kind: LevelKind.brightness,
                  alignment: Alignment.centerLeft,
                ),
              ),
              Positioned(
                right: 0,
                top: 0,
                bottom: 0,
                child: LevelDrag(
                  kind: LevelKind.volume,
                  alignment: Alignment.centerRight,
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _controls(BuildContext context) {
    final session = _session;
    final live = MediaQuery.paddingOf(context);
    final padding = _bars = EdgeInsets.only(
      top: math.max(_bars.top, live.top),
      bottom: math.max(_bars.bottom, live.bottom),
    );
    final bottom = padding.bottom;
    final locked = session.boostLocked;
    _syncSystemBars();
    return Stack(
      fit: StackFit.expand,
      children: [
        _chrome(
          const IgnorePointer(
            child: Align(
              alignment: Alignment.topCenter,
              child: _Shade(height: 130, top: true),
            ),
          ),
        ),
        _chrome(
          const IgnorePointer(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: _Shade(height: 220, top: false),
            ),
          ),
        ),
        Center(
          child: IgnorePointer(
            child: AnimatedOpacity(
              opacity: session.ready && session.paused ? 1 : 0,
              duration: Motion.of(context, Motion.short),
              curve: Motion.standard,
              child: AnimatedScale(
                scale: session.ready && session.paused ? 1 : .8,
                duration: Motion.of(context, Motion.short),
                curve: Motion.enter,
                child: Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: .35),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.play_arrow_rounded,
                    size: 44,
                    color: Colors.white.withValues(alpha: .9),
                  ),
                ),
              ),
            ),
          ),
        ),
        FadePresence(
          duration: Motion.medium,
          child: switch (session.error) {
            final error? => PlaybackFailure(session: session, error: error),
            null => null,
          },
        ),
        if (bottom > 0)
          Positioned(
            key: const ValueKey('system-gesture-guard'),
            left: 0,
            right: 0,
            bottom: 0,
            height: bottom,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: session.locked ? null : session.togglePlayback,
              onVerticalDragStart: session.locked ? null : (_) {},
            ),
          ),
        Positioned(
          key: const ValueKey('header'),
          left: 4,
          right: 12,
          top: padding.top,
          height: 56,
          child: _chrome(_header()),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: bottom + 140,
          child: FadePresence(
            scaleFrom: .9,
            child: _dragging
                ? IgnorePointer(
                    child: Center(child: _seekBubble(_seekValue ?? 0)),
                  )
                : null,
          ),
        ),
        // 线路切换提示：放在进度条上方，不挡选集条与底部控件。
        if (session.routeNotice case final notice?)
          PlayerRouteNoticeBadge(text: notice, bottom: bottom + 104),
        if (_candy)
          Positioned(
            key: const ValueKey('progress'),
            left: 14,
            right: 14,
            bottom: bottom + 10,
            child: _chrome(_candyBottomCard(context)),
          )
        else ...[
          Positioned(
            key: const ValueKey('progress'),
            left: 16,
            right: 16,
            bottom: bottom + 60,
            height: 32,
            child: _chrome(_progress(context)),
          ),
          Positioned(
            key: const ValueKey('episodes'),
            left: 16,
            right: widget.onFullscreen == null ? 16 : 68,
            bottom: bottom + 16,
            height: 44,
            child: _chrome(_episodeStrip()),
          ),
          if (widget.onFullscreen case final onFullscreen?)
            Positioned(
              key: const ValueKey('fullscreen'),
              right: 16,
              bottom: bottom + 16,
              width: 44,
              height: 44,
              child: _chrome(
                IconButton(
                  onPressed: () {
                    setState(_wake);
                    onFullscreen();
                  },
                  icon: const Icon(Icons.fullscreen_rounded),
                  color: Colors.white,
                  tooltip: '全屏',
                  style: IconButton.styleFrom(
                    backgroundColor: Colors.white.withValues(alpha: .14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
            ),
        ],
        Positioned(
          left: 0,
          right: 0,
          top: padding.top + 76,
          child: FadePresence(
            child: _holding
                ? IgnorePointer(child: Center(child: _boostBadge()))
                : null,
          ),
        ),
        if (_holding) ...[
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: bottom + _maskHeight,
            child: IgnorePointer(
              child: ColoredBox(
                color: Colors.black,
                child: Padding(
                  padding: EdgeInsets.only(bottom: bottom),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    spacing: 8,
                    children: [
                      Icon(
                        !_lockArmed
                            ? Icons.fast_forward_rounded
                            : locked
                            ? Icons.lock_open_rounded
                            : Icons.lock_rounded,
                        size: 20,
                        color: Colors.white,
                      ),
                      Text(
                        '${_lockArmed ? '' : '下滑'}松手${locked ? '取消' : '锁定'} ${session.store.playbackPreferences.boostLabel}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
        FadePresence(
          child: _hint.isEmpty
              ? null
              : IgnorePointer(
                  child: Align(
                    alignment: const Alignment(0, -.5),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: .72),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        _hint,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                        ),
                      ),
                    ),
                  ),
                ),
        ),
        if (session.saveWarning case final warning?)
          Positioned(
            top: padding.top + 64,
            left: 12,
            right: 12,
            child: Material(
              color: const Color(0xE6322424),
              borderRadius: BorderRadius.circular(10),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        warning,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: session.saveProgress,
                      child: const Text('重试保存'),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _header() {
    final session = _session;
    const shadow = [Shadow(color: Color(0x66000000), blurRadius: 2)];
    return Row(
      spacing: 2,
      children: [
        IconButton(
          onPressed: () => unawaited(Navigator.maybePop(context)),
          icon: const Icon(Icons.arrow_back_rounded),
          color: Colors.white,
          tooltip: '返回',
          style: IconButton.styleFrom(
            fixedSize: Size.square(_candy ? 44 : 48),
            backgroundColor: _candy ? V3.circleButton : null,
            shape: _candy
                ? const CircleBorder(
                    side: BorderSide(color: V3.glassCardBorder),
                  )
                : null,
          ),
        ),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                session.detail.drama.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  shadows: shadow,
                ),
              ),
              Text(
                session.episode.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: Colors.white.withValues(alpha: .78),
                  fontSize: 12,
                  shadows: shadow,
                ),
              ),
            ],
          ),
        ),
        if (!desktopPlatform)
          PlayerLockButton(
            locked: false,
            onPressed: _lock,
            size: _candy ? 40 : 44,
          ),
        FollowIcon(
          store: widget.store,
          drama: session.detail.drama,
          color: Colors.white,
          activeColor: _candy
              ? V3.switchOn
              : Theme.of(context).colorScheme.primaryFixedDim,
          size: _candy ? 22 : 24,
          extent: _candy ? 40 : 48,
        ),
      ],
    );
  }

  Widget _candyBottomCard(BuildContext context) {
    final session = _session;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        Row(
          spacing: 10,
          children: [
            Expanded(child: SizedBox(height: 28, child: _progress(context))),
            PlaybackProgressBuilder(
              player: session.player,
              active: _chromeShown,
              builder: (context) {
                final state = session.player.state;
                final position = _seekValue != null
                    ? Duration(milliseconds: _seekValue!.round())
                    : state.position;
                return Text(
                  '${formatClock(position)} / ${formatClock(state.duration)}',
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.white.withValues(alpha: .86),
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                );
              },
            ),
          ],
        ),
        Row(
          children: [
            PlayerGlassCapsule(
              children: [
                PlayerControlIcon(
                  icon: session.paused
                      ? Icons.play_arrow_rounded
                      : Icons.pause_rounded,
                  label: session.paused ? '播放' : '暂停',
                  onPressed: session.ready
                      ? () {
                          setState(_wake);
                          session.togglePlayback();
                        }
                      : null,
                  iconSize: 26,
                  animated: true,
                ),
                PlayerControlIcon(
                  icon: Icons.skip_previous_rounded,
                  label: '上一集',
                  onPressed: session.hasPrevious
                      ? () {
                          setState(_wake);
                          unawaited(session.previous());
                        }
                      : null,
                ),
                PlayerControlIcon(
                  icon: Icons.skip_next_rounded,
                  label: '下一集',
                  onPressed: session.hasNext
                      ? () {
                          setState(_wake);
                          unawaited(session.next());
                        }
                      : null,
                ),
              ],
            ),
            const Spacer(),
            PlayerGlassCapsule(
              children: [
                PlayerControlText(
                  text: '选集',
                  label: '选集',
                  bold: true,
                  onPressed: () {
                    setState(_wake);
                    unawaited(_openEpisodes());
                  },
                ),
                PlayerControlText(
                  text: '${session.speed}x',
                  label: '倍速',
                  onPressed: () {
                    setState(_wake);
                    unawaited(
                      _sheet(
                        (_) => _CandySpeedSheet(
                          session: session,
                          onFailure: _saveFailed,
                        ),
                        fitContent: true,
                      ),
                    );
                  },
                ),
                if (widget.onFullscreen case final onFullscreen?)
                  PlayerControlIcon(
                    icon: Icons.fullscreen_rounded,
                    label: '全屏',
                    onPressed: () {
                      setState(_wake);
                      onFullscreen();
                    },
                  ),
              ],
            ),
          ],
        ),
      ],
    );
  }

  Widget _seekBubble(double value) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
    decoration: BoxDecoration(
      color: Colors.black.withValues(alpha: .5),
      borderRadius: BorderRadius.circular(12),
    ),
    child: Text.rich(
      TextSpan(
        text: formatClock(Duration(milliseconds: value.round())),
        children: [
          TextSpan(
            text: ' / ${formatClock(_session.player.state.duration)}',
            style: TextStyle(color: Colors.white.withValues(alpha: .6)),
          ),
        ],
      ),
      style: const TextStyle(
        color: Colors.white,
        fontSize: 22,
        fontWeight: FontWeight.w700,
        fontFeatures: [FontFeature.tabularFigures()],
      ),
    ),
  );

  Widget _progress(BuildContext context) => PlaybackProgressBuilder(
    player: _session.player,
    active: _chromeShown,
    builder: _progressBar,
  );

  Widget _progressBar(BuildContext context) {
    final session = _session;
    final state = session.player.state;
    final duration = state.duration;
    final seekable = session.ready && duration > Duration.zero;
    final max = duration.inMilliseconds > 0
        ? duration.inMilliseconds.toDouble()
        : 1.0;
    final position = (_seekValue ?? state.position.inMilliseconds.toDouble())
        .clamp(0.0, max);
    final dragging = _dragging;
    final colors = Theme.of(context).colorScheme;
    return SliderTheme(
      data: SliderTheme.of(context).copyWith(
        trackHeight: dragging ? 6 : 3,
        padding: EdgeInsets.zero,
        activeTrackColor: colors.primary,
        thumbColor: colors.primary,
        inactiveTrackColor: Colors.white.withValues(alpha: .25),
        secondaryActiveTrackColor: Colors.white.withValues(alpha: .4),
        thumbShape: RoundSliderThumbShape(
          enabledThumbRadius: dragging ? 10 : 6,
        ),
        overlayShape: SliderComponentShape.noOverlay,
        trackShape: const RoundedRectSliderTrackShape(),
      ),
      child: ContainedSlider(
        slider: Slider(
          value: position,
          max: max,
          secondaryTrackValue: state.buffer.inMilliseconds.toDouble().clamp(
            0.0,
            max,
          ),
          semanticFormatterCallback: (value) =>
              formatClock(Duration(milliseconds: value.round())),
          onChangeStart: seekable
              ? (value) {
                  _seekTimer?.cancel();
                  _seekTarget = null;
                  setState(() {
                    _dragging = true;
                    _seekValue = value;
                  });
                }
              : null,
          onChanged: seekable
              ? (value) => setState(() => _seekValue = value)
              : null,
          onChangeEnd: (value) {
            _dragging = false;
            _wake();
            if (seekable) {
              _seekTarget = value;
              _seekTimer?.cancel();
              _seekTimer = Timer(const Duration(seconds: 2), () {
                if (mounted) setState(_endSeek);
              });
              unawaited(session.seekTo(Duration(milliseconds: value.round())));
              setState(() {});
            } else {
              setState(_endSeek);
            }
          },
        ),
      ),
    );
  }

  Widget _episodeStrip() {
    final drama = _session.detail.drama;
    final count = _session.detail.episodes.length;
    final status = _status(drama);
    return Material(
      color: Colors.white.withValues(alpha: .14),
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: _openEpisodes,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 12, 0),
          child: Row(
            spacing: 8,
            children: [
              const Icon(
                Icons.view_list_rounded,
                size: 18,
                color: Colors.white,
              ),
              const Text(
                '选集 · 简介',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Expanded(
                child: Text(
                  '· $status共 $count 集',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: .72),
                    fontSize: 14,
                  ),
                ),
              ),
              const Icon(
                Icons.keyboard_arrow_up_rounded,
                size: 20,
                color: Colors.white,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _boostBadge() => Container(
    height: 32,
    padding: const EdgeInsets.symmetric(horizontal: 14),
    decoration: BoxDecoration(
      color: Colors.black.withValues(alpha: .5),
      borderRadius: BorderRadius.circular(16),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 6,
      children: [
        const Icon(Icons.fast_forward_rounded, size: 16, color: Colors.white),
        Text(
          '${_session.store.playbackPreferences.boostLabel}播放中',
          style: const TextStyle(
            color: Colors.white,
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    ),
  );
}

class _PagePhysics extends BouncingScrollPhysics {
  const _PagePhysics({super.parent});

  @override
  _PagePhysics applyTo(ScrollPhysics? ancestor) =>
      _PagePhysics(parent: buildParent(ancestor));

  @override
  SpringDescription get spring =>
      SpringDescription.withDampingRatio(mass: .5, stiffness: 400, ratio: 1);
}

class _Shade extends StatelessWidget {
  const _Shade({required this.height, required this.top});
  final double height;
  final bool top;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: double.infinity,
    height: height,
    child: DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: top ? Alignment.topCenter : Alignment.bottomCenter,
          end: top ? Alignment.bottomCenter : Alignment.topCenter,
          colors: [
            Color(top ? 0x8C000000 : 0xA6000000),
            const Color(0x00000000),
          ],
        ),
      ),
    ),
  );
}

class EpisodeSheet extends StatefulWidget {
  const EpisodeSheet({
    super.key,
    required this.session,
    required this.store,
    required this.onSeasons,
    required this.canDownload,
    required this.onDownload,
    this.initialTab = 0,
  });
  final PlaybackSession session;
  final LocalStore store;
  final VoidCallback onSeasons;
  final bool canDownload;
  final ValueChanged<List<int>> onDownload;

  /// 0 = 选集，1 = 简介。推荐流的「简介」直接落到第二页。
  final int initialTab;

  @override
  State<EpisodeSheet> createState() => _EpisodeSheetState();
}

class _EpisodeSheetState extends State<EpisodeSheet> {
  final _selected = <int>{};
  bool _selecting = false;
  late int _tab = widget.initialTab.clamp(0, 1);

  void _switchTab(int tab) => setState(() {
    _tab = tab;
    // 多选态只属于选集页：切到简介时若还留着，PopScope 会误判成不能返回。
    _selecting = false;
    _selected.clear();
  });

  PlaybackSession get _session => widget.session;

  void _select(bool selecting) => setState(() {
    _selecting = selecting;
    _selected.clear();
  });

  @override
  Widget build(BuildContext context) {
    final episodes = _session.detail.episodes;
    final drama = _session.detail.drama;
    final colors = Theme.of(context).colorScheme;
    final all = _selected.length == episodes.length;
    return PopScope(
      canPop: !_selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _select(false);
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SheetHeader(
            children: _selecting
                ? [
                    Expanded(
                      child: Text(
                        '已选 ${_selected.length} 集',
                        style: sheetTitle,
                      ),
                    ),
                    TextButton(
                      onPressed: () => _select(false),
                      child: const Text('取消'),
                    ),
                    TextButton(
                      onPressed: () => setState(() {
                        all
                            ? _selected.clear()
                            : _selected.addAll(
                                List.generate(episodes.length, (i) => i),
                              );
                      }),
                      child: Text(all ? '取消全选' : '全选'),
                    ),
                    FilledButton(
                      onPressed: _selected.isEmpty
                          ? null
                          : () {
                              final indexes = _selected.toList()..sort();
                              Navigator.pop(context);
                              widget.onDownload(indexes);
                            },
                      child: const Text('下载'),
                    ),
                  ]
                : [
                    _SheetTab(
                      label: '选集',
                      selected: _tab == 0,
                      onTap: () => _switchTab(0),
                    ),
                    _SheetTab(
                      label: '简介',
                      selected: _tab == 1,
                      onTap: () => _switchTab(1),
                    ),
                    Expanded(
                      child: Text(
                        _tab == 0
                            ? '${_status(drama)}共 ${episodes.length} 集'
                            : '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (widget.canDownload && _tab == 0)
                      IconButton(
                        onPressed: () => _select(true),
                        icon: const Icon(Icons.download_rounded),
                        tooltip: '下载选集',
                      ),
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close_rounded),
                      tooltip: '关闭',
                    ),
                  ],
          ),
          Expanded(
            child: _tab == 1
                ? PlayerIntro(session: _session, store: widget.store)
                : ListenableBuilder(
                    listenable: _session,
                    builder: (context, _) => EpisodeGrid(
                      header: !_selecting && _session.detail.seasons.isNotEmpty
                          ? _seasonBar(context)
                          : null,
                      episodes: episodes,
                      current: _session.index,
                      selecting: _selecting,
                      selected: _selected,
                      touch: true,
                      onSelectionChanged: () => setState(() {}),
                      onPick: (index) {
                        Navigator.pop(context);
                        if (index != _session.index) {
                          unawaited(_session.play(index));
                        }
                      },
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _seasonBar(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final seasons = _session.detail.seasons;
    final current = seasons
        .where((season) => season.drama.id == _session.detail.drama.id)
        .firstOrNull;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
      child: Material(
        color: colors.surfaceContainerHighest.withValues(alpha: .55),
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            Navigator.pop(context);
            widget.onSeasons();
          },
          child: SizedBox(
            height: 44,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 8, 0),
              child: Row(
                spacing: 8,
                children: [
                  Icon(Icons.layers_rounded, size: 18, color: colors.primary),
                  Text(
                    current?.label ?? '系列多季',
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Expanded(
                    child: Text(
                      '共 ${seasons.length} 季',
                      style: TextStyle(
                        fontSize: 13,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                  Icon(
                    Icons.chevron_right_rounded,
                    color: colors.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class SeasonSheet extends StatelessWidget {
  const SeasonSheet({super.key, required this.session, required this.onSeason});
  final PlaybackSession session;
  final ValueChanged<DramaSeason> onSeason;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final seasons = session.detail.seasons;
    final playing = session.detail.drama.id;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetHeader(
          children: [
            const Expanded(child: Text('选择季', style: sheetTitle)),
            IconButton(
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.close_rounded),
              tooltip: '关闭',
            ),
          ],
        ),
        Flexible(
          child: SafeArea(
            top: false,
            child: GridView.builder(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              itemCount: seasons.length,
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 120,
                mainAxisExtent: 48,
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
              ),
              itemBuilder: (context, index) {
                final season = seasons[index];
                final current = season.drama.id == playing;
                return Material(
                  color: current
                      ? colors.primaryContainer
                      : colors.surfaceContainerHighest.withValues(alpha: .55),
                  borderRadius: BorderRadius.circular(14),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: current
                        ? null
                        : () {
                            onSeason(season);
                            Navigator.pop(context);
                          },
                    child: Center(
                      child: Text(
                        season.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: current
                              ? colors.onPrimaryContainer
                              : colors.onSurface,
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

/// 放在既有 SheetHeader 行内的小型页签：不额外增加面板高度。
class _SheetTab extends StatelessWidget {
  const _SheetTab({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      selected: selected,
      button: true,
      child: SizedBox(
        width: 56,
        height: 48,
        child: InkWell(
          onTap: onTap,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? colors.primary : colors.onSurfaceVariant,
                ),
              ),
              if (selected)
                Positioned(
                  bottom: 4,
                  child: Container(
                    width: 22,
                    height: 3,
                    decoration: BoxDecoration(
                      color: colors.primary,
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(3),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 糖果布局的倍速面板：只含倍速滑块与离散档位，随胶囊里的倍速钮打开。
class _CandySpeedSheet extends StatelessWidget {
  const _CandySpeedSheet({required this.session, required this.onFailure});

  final PlaybackSession session;
  final VoidCallback onFailure;

  Future<void> _set(Future<void> Function() change) async {
    try {
      await change();
    } catch (_) {
      onFailure();
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) => SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(4, 4, 4, 10),
            child: Text(
              '倍速',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
            ),
          ),
          PlaybackSpeedSlider(
            title: '倍速',
            speed: session.speed,
            onCommit: (speed) => _set(() => session.setSpeed(speed)),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final speed in playbackSpeeds)
                ChoiceChip(
                  label: Text('${speed}x'),
                  selected: speed == session.speed,
                  showCheckmark: false,
                  shape: const StadiumBorder(),
                  onSelected: (_) =>
                      unawaited(_set(() => session.setSpeed(speed))),
                ),
            ],
          ),
        ],
      ),
    ),
  );
}
