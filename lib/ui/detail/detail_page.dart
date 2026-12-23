import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../drama_details.dart';
import '../../local_store.dart';
import '../../models.dart';
import 'actor_page.dart';
import 'detail_routes.dart';
import '../app_scope.dart';
import '../downloads/download_picker_page.dart';
import '../player/playback_handle.dart';
import '../player/playback_page.dart';
import '../shell/app_shell.dart';
import '../widgets/cover_backdrop.dart';
import '../widgets/cover_image.dart';
import '../widgets/focus_ring.dart';
import '../widgets/follow_button.dart';
import '../theme/motion.dart';
import '../widgets/choice_panel.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/status_view.dart';
import '../widgets/self_heal.dart';
import '../widgets/swipe_switch.dart';
import '../v3/v3_controls.dart';
import '../v3/v3_tokens.dart';
import 'television_detail.dart';

class _Metrics {
  const _Metrics({
    required this.cover,
    required this.coverRadius,
    required this.title,
    required this.meta,
    required this.tag,
    required this.note,
    required this.body,
    required this.bodyHeight,
    required this.button,
    required this.buttonText,
    required this.buttonIcon,
    required this.section,
    required this.summary,
    required this.chip,
    required this.chipRadius,
    required this.chipText,
    required this.chipPadding,
    required this.cell,
    required this.cellRadius,
    required this.cellText,
    required this.cellGap,
    this.columns = 0,
    this.cellWidth = 0,
    this.follow = 40,
  });
  final Size cover;
  final double coverRadius;
  final double title;
  final double meta;
  final double tag;
  final double note;
  final double body;
  final double bodyHeight;
  final double button;
  final double buttonText;
  final double buttonIcon;
  final double section;
  final double summary;
  final double chip;
  final double chipRadius;
  final double chipText;
  final double chipPadding;
  final double cell;
  final double cellRadius;
  final double cellText;
  final double cellGap;
  final int columns;
  final double cellWidth;
  final double follow;

  int columnsFor(double width) => columns > 0
      ? columns
      : math.max(4, ((width + cellGap) / (cellWidth + cellGap)).floor());
}

const _phone = _Metrics(
  cover: Size(120, 180),
  coverRadius: 12,
  title: 22,
  meta: 13,
  tag: 12,
  note: 12,
  body: 14,
  bodyHeight: 1.6,
  button: 52,
  buttonText: 16,
  buttonIcon: 24,
  section: 17,
  summary: 13,
  chip: 32,
  chipRadius: 8,
  chipText: 13,
  chipPadding: 14,
  cell: 54,
  cellRadius: 12,
  cellText: 16,
  cellGap: 10,
  columns: 5,
);

const _desktop = _Metrics(
  cover: Size(160, 240),
  coverRadius: 14,
  title: 28,
  meta: 14,
  tag: 12,
  note: 13,
  body: 14,
  bodyHeight: 1.7,
  button: 48,
  buttonText: 15,
  buttonIcon: 22,
  section: 18,
  summary: 13,
  chip: 32,
  chipRadius: 8,
  chipText: 13,
  chipPadding: 14,
  cell: 52,
  cellRadius: 12,
  cellText: 16,
  cellGap: 10,
  cellWidth: 72,
);

const _pad = _Metrics(
  cover: Size(150, 225),
  coverRadius: 14,
  title: 24,
  meta: 14,
  tag: 13,
  note: 13,
  body: 15,
  bodyHeight: 1.6,
  button: 56,
  buttonText: 16,
  buttonIcon: 24,
  section: 18,
  summary: 13,
  chip: 40,
  chipRadius: 10,
  chipText: 14,
  chipPadding: 16,
  cell: 56,
  cellRadius: 12,
  cellText: 17,
  cellGap: 12,
  cellWidth: 76,
  follow: 44,
);

class DetailPage extends StatefulWidget {
  const DetailPage({
    super.key,
    required this.store,
    required this.drama,
    this.autoplay = false,
    this.preloadPlayback = true,
  });
  final LocalStore store;
  final Drama drama;
  final bool autoplay;

  /// 详情数据就绪时是否先在后台建一个播放会话。
  ///
  /// 从推荐页进来时传 false：那边返回后会重建自己的播放器，详情页只是
  /// 浏览、没点播放时不该额外占一路取流，更不该在退场动画结束后才释放、
  /// 把推荐页的新请求一起取消（#18）。
  final bool preloadPlayback;

  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage> {
  DramaDetails? _details;
  PlaybackHandle? _handle;
  bool _watching = false;
  var _currentEpisode = GlobalKey();
  String _keyedDrama = '';
  bool _expanded = false;
  bool _castOpen = false;
  final _played = <Object>{};
  final _groupKeys = <GlobalKey>[];
  PageController? _groupPager;
  String? _groupPagerDrama;
  int? _groupTarget;
  bool _groupDragging = false;

  /// 详情页选中的线路名与线路内分组。多线路源（TVBox / 网盘展开）才有意义。
  String _routeName = '';
  int _routeGroup = 0;
  String _routeDramaId = '';
  final _televisionDetail = GlobalKey<TelevisionDetailState>();
  bool _entered = false;
  PlaybackHandle? _watched;

  /// 开启「点开剧集直接播放」时，详情路由只当过渡页，播放成功就把它 pop 掉，
  /// 返回时直接落到列表；加载失败则揭开黑幕留在详情页。
  late final bool _direct =
      !AppScope.of(context).television &&
      widget.store.playbackPreferences.directPlay;
  late bool _autoplayPending = widget.autoplay || _direct;
  late bool _curtain = widget.autoplay || _direct;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _details ??= DramaDetails(
      AppScope.of(context).repository,
      widget.store,
      widget.drama,
    )..addListener(_detailsChanged);
  }

  @override
  void dispose() {
    _handle?.dispose();
    _details?.dispose();
    _groupPager?.dispose();
    super.dispose();
  }

  bool get _canDownload =>
      AppScope.of(context).repository.supportsDownloads &&
      widget.store.canDownload;

  bool get _ready => !_details!.loading && _details!.episodes.isNotEmpty;

  Future<void> _refresh() async {
    final details = _details!;
    if (_castOpen) setState(() => _castOpen = false);
    await details.load();
    if (!mounted || details.error == null || details.episodes.isEmpty) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(details.error!)));
  }

  double _startAt(int index, {required bool resume}) {
    final watch = _details!.watch;
    return resume &&
            watch?.episode == _details!.episodes[index].number &&
            !watch!.finished
        ? watch.position
        : 0.0;
  }

  DramaDetail get _detail {
    final details = _details!;
    return DramaDetail(
      details.drama,
      details.episodes,
      warning: details.warning,
      seasons: details.seasons,
    );
  }

  PlaybackHandle _open(
    int index, {
    required double position,
    bool autoplay = true,
  }) => PlaybackHandle(
    repository: AppScope.of(context).repository,
    store: widget.store,
    detail: _detail,
    index: index,
    position: position,
    autoplay: autoplay,
    preopen: widget.store.playbackPreferences.preopens(
      television: AppScope.of(context).television,
    ),
  );

  void _detailsChanged() {
    final seasons = _details!.seasons;
    _handle?.session.syncSeasons(seasons);
    _watched?.session.syncSeasons(seasons);
    _preopen();
    unawaited(_autoplay());
  }

  Future<void> _autoplay() async {
    final details = _details!;
    if (!_autoplayPending || !mounted || details.loading) return;
    _autoplayPending = false;
    if (_ready && details.allowed) {
      // 直连播放先等画面比例确定（最多 3 秒），避免横竖屏来回跳；
      // 期间若拿到错误则不再进播放，下面的失败分支会显示详情页。
      if (_direct) await _awaitVideoSize();
      if (!mounted) return;
      final watched = await _play(details.resumeIndex, resume: true);
      if (!mounted) return;
      if (_direct && watched) {
        Navigator.pop(context);
        return;
      }
    }
    if (_curtain) {
      setState(() => _curtain = false);
    } else if (AppScope.of(context).television &&
        details.currentIndex == null) {
      _televisionDetail.currentState?.focusPlay();
    }
  }

  Future<void> _awaitVideoSize() async {
    final session = _handle?.session;
    if (session == null) return;
    final known = Completer<void>();
    void check() {
      if ((session.aspectKnown || session.audio || session.error != null) &&
          !known.isCompleted) {
        known.complete();
      }
    }

    session.addListener(check);
    check();
    try {
      await known.future.timeout(const Duration(seconds: 3), onTimeout: () {});
    } finally {
      session.removeListener(check);
    }
  }

  void _liftCurtainAfter(Animation<double> entering) {
    void lift(AnimationStatus status) {
      if (status != AnimationStatus.completed) return;
      entering.removeStatusListener(lift);
      if (!mounted || !_curtain) return;
      _entered = true;
      setState(() => _curtain = false);
    }

    entering.addStatusListener(lift);
    lift(entering.status);
  }

  void _preopen() {
    final details = _details!;
    if (!widget.preloadPlayback ||
        _handle != null ||
        _watching ||
        !mounted ||
        !_ready ||
        !details.allowed) {
      return;
    }
    final index = details.resumeIndex;
    _handle = _open(
      index,
      position: _startAt(index, resume: true),
      autoplay: false,
    );
  }

  Future<bool> _play(int index, {bool resume = false}) async {
    final details = _details!;
    final episode = details.episodes[index];
    if (episode.vip &&
        SourceSite.byId(details.drama.source).vipPrompt &&
        await showDialog<bool>(
              context: context,
              builder: (context) => AlertDialog(
                title: const Text('这是一集 VIP 内容'),
                content: const Text('站源可能只提供试看或限制播放。'),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('取消'),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: const Text('尝试播放'),
                  ),
                ],
              ),
            ) !=
            true) {
      return false;
    }
    if (!mounted || !details.allowed) return false;
    final position = _startAt(index, resume: resume);
    // 底部控制条正在播同一部剧时，直接把会话接回来，不重新加载。
    final background = AppScope.of(context).backgroundPlayback;
    final PlaybackHandle handle =
        _handle ??
        background?.takeMatching(
          details.drama.id,
          episodeCount: details.episodes.length,
        ) ??
        _open(index, position: position);
    _handle = null;
    handle.session.syncSeasons(details.seasons);
    handle.session.start(index, position: position);
    _watching = true;
    _watched = handle;
    final route = MaterialPageRoute<void>(
      builder: (_) => PlaybackPage(store: widget.store, handle: handle),
    );
    final closed = Navigator.of(context, rootNavigator: true).push(route);
    if (_curtain && !_direct) _liftCurtainAfter(route.animation!);
    await closed;
    _watching = false;
    _watched = null;
    if (!mounted || _curtain) return true;
    final played = handle.session.detail.drama.id;
    if (played != details.drama.id) {
      final season = details.seasons
          .where((season) => season.drama.id == played)
          .firstOrNull;
      if (season != null) await details.selectSeason(season);
      if (!mounted) return true;
    }
    if (AppScope.of(context).television) _focusWatched(details);
    return true;
  }

  void _focusWatched(DramaDetails details) {
    final index = details.currentIndex;
    if (index == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _televisionDetail.currentState?.focusEpisode(index);
    });
  }

  void _download() => openPage<void>(
    context,
    (_) => DownloadPickerPage(store: widget.store, detail: _detail),
  );

  void _locate(int index) {
    final group = index ~/ episodeGroupSize;
    _details!.selectGroup(group);
    final pager = _groupPager;
    if (pager != null && pager.hasClients) {
      _groupTarget = null;
      pager.jumpToPage(group);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _currentEpisode.currentContext;
      if (target == null || !target.mounted) return;
      final box = target.findRenderObject();
      final position = Scrollable.maybeOf(
        target,
        axis: Axis.vertical,
      )?.position;
      if (box == null || position == null) return;
      unawaited(
        position.ensureVisible(
          box,
          alignment: .3,
          duration: Motion.of(target, Motion.short),
          curve: Motion.standard,
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _details!,
    builder: (context, _) {
      final details = _details!;
      _renewKeys(details.drama.id);
      if (!details.allowed) {
        return Scaffold(
          appBar: AppBar(),
          body: const StatusView(
            title: '当前用户无权访问',
            message: '请返回剧库后重新选择。',
            icon: Icons.lock_outline_rounded,
          ),
        );
      }
      if (_curtain) {
        return const Scaffold(
          backgroundColor: Colors.black,
          body: Center(child: CircularProgressIndicator()),
        );
      }
      final form = AppScope.formFactorOf(context);
      if (form == FormFactor.television) return _televisionPage(details);
      if (widget.store.candyLayout) return _candyPage(details);
      if (form == FormFactor.phone || MediaQuery.sizeOf(context).width < 840) {
        return _phonePage(details);
      }
      return _widePage(details, desktop: form == FormFactor.window);
    },
  );

  PreferredSizeWidget _appBar(DramaDetails details, double height) {
    final colors = Theme.of(context).colorScheme;
    return AppBar(
      toolbarHeight: height,
      backgroundColor: WidgetStateColor.resolveWith(
        (states) => states.contains(WidgetState.scrolledUnder)
            ? colors.surfaceContainer
            : Colors.transparent,
      ),
      actions: [
        IconButton(
          tooltip: '更新剧集信息',
          onPressed: details.loading ? null : _refresh,
          icon: const Icon(Icons.refresh_rounded),
        ),
        const SizedBox(width: 4),
      ],
    );
  }

  Widget _withBackdrop(Drama drama, double height, Widget child) {
    final theme = Theme.of(context);
    final surface = theme.colorScheme.surface;
    return Stack(
      children: [
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: height,
          child: CoverBackdrop(
            drama: drama,
            sigma: 36,
            opacity: theme.brightness == Brightness.dark ? 0.55 : 0.45,
            overlay: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              stops: const [0, 0.92],
              colors: [surface.withValues(alpha: 0), surface],
            ),
          ),
        ),
        child,
      ],
    );
  }

  Widget _enter(int index, Widget child) => EnterOnce(
    id: 'section-$index',
    played: _played,
    index: index,
    child: child,
  );

  Widget _phonePage(DramaDetails details) {
    const m = _phone;
    final top = MediaQuery.paddingOf(context).top + kToolbarHeight;
    final drama = details.drama;
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: _appBar(details, kToolbarHeight),
      body: RefreshIndicator(
        edgeOffset: top,
        onRefresh: _refresh,
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverToBoxAdapter(
              child: _withBackdrop(
                drama,
                top + 250,
                Padding(
                  padding: EdgeInsets.fromLTRB(20, top + 4, 20, 0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 16,
                        children: [
                          _cover(drama, m),
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: _enter(
                                0,
                                _followingHeadline(details, m, 6),
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (_stats(drama, m) case final stats?)
                        Padding(
                          padding: const EdgeInsets.only(top: 14),
                          child: _enter(1, stats),
                        ),
                      if (_tags(drama, m) case final tags?)
                        Padding(
                          padding: const EdgeInsets.only(top: 10),
                          child: _enter(2, tags),
                        ),
                      if (drama.description.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: _enter(3, _description(drama, m)),
                        ),
                      if (details.warning.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: _warning(details.warning, m),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            if (details.seasons.isNotEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
                  child: _seasonRow(details, m),
                ),
              ),
            if (_showsCast(details))
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                  child: _castSection(details),
                ),
              ),
            if (details.episodes.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: _episodeStatus(details),
              )
            else ...[
              // 多线路源先给「线路」区块（16px 边距），再给「选集」。
              SliverToBoxAdapter(
                child: Builder(
                  builder: (context) {
                    final scope = _routeScope(details);
                    if (scope.routes.length < 2) return const SizedBox.shrink();
                    return _routeSection(details, m, scope);
                  },
                ),
              ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 8, 0),
                  child: _episodeHeader(details, m),
                ),
              ),
              if (details.groupCount > 1)
                SliverToBoxAdapter(
                  child: SizedBox(
                    height: m.chip + 2,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.fromLTRB(20, 2, 20, 0),
                      itemCount: details.groupCount,
                      separatorBuilder: (_, _) => const SizedBox(width: 8),
                      itemBuilder: (context, group) =>
                          _groupChip(details, m, group),
                    ),
                  ),
                ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                sliver: SliverToBoxAdapter(child: _swipeGroups(details, m)),
              ),
            ],
          ],
        ),
      ),
      bottomNavigationBar: Material(
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
            child: Row(
              spacing: 12,
              children: [
                if (_canDownload)
                  FocusRing(
                    radius: m.button / 2,
                    child: IconButton.filledTonal(
                      tooltip: '下载选集',
                      onPressed: _ready ? _download : null,
                      style: IconButton.styleFrom(
                        minimumSize: Size.square(m.button),
                      ),
                      icon: const Icon(Icons.download_rounded),
                    ),
                  ),
                Expanded(child: _playButton(details, m)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 糖果布局详情页：上半屏大图（宽屏左完整海报右信息，手机全幅海报），
  /// 下方依次是系列 / 演员 / 线路 / 选集；宽屏选集分组平铺、集数网格铺满宽度。
  Widget _candyPage(DramaDetails details) {
    final form = AppScope.formFactorOf(context);
    final touch = form == FormFactor.phone;
    final m = touch ? _phone : _desktop;
    final base = Theme.of(context);
    final palette = V3Colors.of(context);
    final dark = ThemeData(
      brightness: base.brightness,
      colorScheme: ColorScheme.fromSeed(
        seedColor: base.colorScheme.primary,
        brightness: base.brightness,
      ),
      scaffoldBackgroundColor: palette.bgPrimary,
      useMaterial3: true,
    );
    final padding = MediaQuery.paddingOf(context);
    final screen = MediaQuery.sizeOf(context);
    final wide = !touch && screen.width >= 840;
    final side = wide
        ? math.max(V3.pageInset(form), (screen.width - 1360) / 2)
        : 20.0;
    final top = padding.top + kToolbarHeight;
    final heroHeight = wide
        ? (screen.height * 0.56).clamp(420.0, 640.0)
        : (screen.height * 0.56).clamp(400.0, 580.0);
    return Theme(
      data: dark,
      child: Scaffold(
        backgroundColor: palette.bgPrimary,
        extendBodyBehindAppBar: true,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          foregroundColor: Colors.white,
          actions: [
            IconButton(
              tooltip: '更新剧集信息',
              onPressed: details.loading ? null : _refresh,
              icon: const Icon(Icons.refresh_rounded),
            ),
            const SizedBox(width: 4),
          ],
        ),
        body: RefreshIndicator(
          edgeOffset: top,
          onRefresh: _refresh,
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverToBoxAdapter(
                child: wide
                    ? _candyWideHero(details, heroHeight, side)
                    : _candyPhoneHero(details, heroHeight),
              ),
              if (!wide)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                    child: _candyInfo(details, m),
                  ),
                ),
              if (details.warning.isNotEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(side, wide ? 12 : 8, side, 0),
                    child: _warning(details.warning, m),
                  ),
                ),
              if (details.seasons.isNotEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(side, 18, side, 4),
                    child: _seasonRow(details, m),
                  ),
                ),
              if (_showsCast(details))
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(side, 12, side, 4),
                    child: _castSection(details),
                  ),
                ),
              if (details.episodes.isEmpty)
                SliverToBoxAdapter(
                  child: SizedBox(height: 300, child: _episodeStatus(details)),
                )
              else ...[
                SliverToBoxAdapter(
                  child: Builder(
                    builder: (context) {
                      final scope = _routeScope(details);
                      if (scope.routes.length < 2) {
                        return const SizedBox.shrink();
                      }
                      return Padding(
                        padding: EdgeInsets.fromLTRB(side, 18, side, 0),
                        child: _candyRoutes(details, m, scope),
                      );
                    },
                  ),
                ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(side, 18, side, 0),
                    child: _candyEpisodeHeader(details, m),
                  ),
                ),
                if (details.groupCount > 1)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(side, 10, side, 0),
                      child: touch
                          ? SizedBox(
                              height: m.chip + 8,
                              child: ListView.separated(
                                scrollDirection: Axis.horizontal,
                                itemCount: details.groupCount,
                                separatorBuilder: (_, _) =>
                                    const SizedBox(width: 8),
                                itemBuilder: (context, group) =>
                                    _groupChip(details, m, group, candy: true),
                              ),
                            )
                          : Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                for (
                                  var group = 0;
                                  group < details.groupCount;
                                  group++
                                )
                                  _groupChip(details, m, group, candy: true),
                              ],
                            ),
                    ),
                  ),
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(side, 14, side, 28),
                  sliver: SliverToBoxAdapter(
                    child: touch
                        ? _swipeGroups(details, m, candy: true)
                        : _grid(details, m, candy: true),
                  ),
                ),
              ],
            ],
          ),
        ),
        bottomNavigationBar: wide
            ? null
            : SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: Row(
                    spacing: 12,
                    children: [
                      if (_canDownload)
                        IconButton(
                          tooltip: '下载选集',
                          onPressed: _ready ? _download : null,
                          style: IconButton.styleFrom(
                            fixedSize: const Size.square(48),
                            backgroundColor: palette.chipBackground,
                            foregroundColor: palette.chipForeground,
                            side: BorderSide(color: palette.chipBorder),
                          ),
                          icon: const Icon(Icons.download_rounded),
                        ),
                      Expanded(child: _candyPlayButton(details)),
                    ],
                  ),
                ),
              ),
      ),
    );
  }

  String _candyMeta(Drama drama) => [
    if (drama.category.isNotEmpty) drama.category,
    if (drama.episodes > 0) '共 ${drama.episodes} 集',
    if (drama.releaseStatus.isNotEmpty && drama.releaseStatus != 'unknown')
      drama.releaseLabel,
    if (drama.score.isNotEmpty) '★ ${drama.score}',
    if (drama.views.isNotEmpty && drama.views != '0') '播放 ${drama.views}',
    if (drama.onlineDate.isNotEmpty) '${drama.onlineDate} 上线',
  ].join('  ·  ');

  Widget? _candyTags(Drama drama, {int limit = 12, bool onHero = false}) {
    if (drama.tags.isEmpty) return null;
    final palette = V3Colors.of(context);
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final tag in drama.tags.take(limit))
          DecoratedBox(
            decoration: BoxDecoration(
              color: onHero ? V3Colors.dark.glassCard : palette.glassCard,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: onHero ? V3.glassCardBorder : palette.borderDefault,
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              child: Text(
                tag,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: onHero
                      ? V3Colors.dark.textSecondary
                      : palette.textSecondary,
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _candyPlayButton(DramaDetails details, {double height = 48}) {
    final palette = V3Colors.of(context);
    final label = details.watch != null && details.episodes.isNotEmpty
        ? '继续播放 · 第 ${details.episodes[details.resumeIndex].number} 集'
        : '立即播放';
    return SizedBox(
      height: height,
      child: FilledButton.icon(
        key: const ValueKey('detail-play'),
        onPressed: _ready
            ? () => _play(details.resumeIndex, resume: true)
            : null,
        style: FilledButton.styleFrom(
          backgroundColor: palette.pillWhite,
          foregroundColor: palette.onPillWhite,
          disabledBackgroundColor: palette.pillWhite.withValues(alpha: 0.35),
          disabledForegroundColor: palette.onPillWhite.withValues(alpha: 0.6),
          shape: const StadiumBorder(),
          padding: const EdgeInsets.symmetric(horizontal: 22),
          minimumSize: Size(0, height),
          iconSize: 24,
          textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        ),
        icon: const Icon(Icons.play_arrow_rounded),
        label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
    );
  }

  Widget _candyPhoneHero(DramaDetails details, double height) {
    final drama = details.drama;
    final meta = _candyMeta(drama);
    final palette = V3Colors.of(context);
    return SizedBox(
      height: height,
      child: Stack(
        fit: StackFit.expand,
        children: [
          DramaCover(drama: drama, radius: 0, details: false),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  const Color(0x6617120F),
                  const Color(0x0017120F),
                  const Color(0xB317120F),
                  if (!palette.isDark) const Color(0xFF17120F),
                  palette.bgPrimary,
                ],
                stops: palette.isDark
                    ? const [0, 0.32, 0.72, 1]
                    : const [0, 0.32, 0.72, 0.94, 1],
              ),
            ),
          ),
          Positioned(
            left: 20,
            right: 20,
            bottom: 20,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  drama.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 28,
                    height: 1.2,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.5,
                    color: Colors.white,
                    shadows: [Shadow(color: Color(0x99000000), blurRadius: 18)],
                  ),
                ),
                if (meta.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    meta,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: Colors.white.withValues(alpha: 0.9),
                      shadows: const [
                        Shadow(color: Color(0x80000000), blurRadius: 12),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _candyWideHero(DramaDetails details, double height, double side) {
    final drama = details.drama;
    final palette = V3Colors.of(context);
    final padding = MediaQuery.paddingOf(context);
    final width = MediaQuery.sizeOf(context).width;
    final top = padding.top + kToolbarHeight;
    final compact = height < 500;
    final posterHeight = math.max(180.0, height - top - 20);
    final base = width >= 1280 ? 38.0 : 30.0;
    final titleSize = drama.title.length > 22
        ? base - 10
        : drama.title.length > 16
        ? base - 6
        : base;
    final meta = _candyMeta(drama);
    final description = drama.description;
    final descStyle = TextStyle(
      fontSize: 14,
      height: 1.6,
      color: Colors.white.withValues(alpha: 0.86),
    );
    final descLines = compact ? 2 : 3;
    final tags = _candyTags(drama, limit: compact ? 6 : 12, onHero: true);
    final buttonHeight = compact ? 44.0 : 48.0;
    return SizedBox(
      height: height,
      child: Stack(
        fit: StackFit.expand,
        children: [
          CoverBackdrop(
            drama: drama,
            sigma: 42,
            opacity: 0.55,
            overlay: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                const Color(0xCC17120F),
                const Color(0x9917120F),
                const Color(0xE617120F),
                if (!palette.isDark) const Color(0xFF17120F),
                palette.bgPrimary,
              ],
              stops: palette.isDark
                  ? const [0, 0.45, 0.82, 1]
                  : const [0, 0.45, 0.82, 0.95, 1],
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(side, top, side, 20),
            child: Row(
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(18),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x99000000),
                        blurRadius: 28,
                        offset: Offset(0, 12),
                      ),
                    ],
                  ),
                  child: SizedBox(
                    height: posterHeight,
                    child: AspectRatio(
                      aspectRatio: 2 / 3,
                      child: DramaCover(
                        drama: drama,
                        radius: 18,
                        details: false,
                        exploreBlur: true,
                      ),
                    ),
                  ),
                ),
                SizedBox(width: compact ? 24 : 36),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        drama.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: titleSize,
                          height: 1.15,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.5,
                          color: Colors.white,
                          shadows: const [
                            Shadow(color: Color(0x99000000), blurRadius: 18),
                          ],
                        ),
                      ),
                      if (meta.isNotEmpty) ...[
                        SizedBox(height: compact ? 8 : 10),
                        Text(
                          meta,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: compact ? 13 : 14,
                            fontWeight: FontWeight.w600,
                            height: 1.4,
                            color: Colors.white.withValues(alpha: 0.88),
                          ),
                        ),
                      ],
                      if (tags != null) ...[
                        SizedBox(height: compact ? 10 : 12),
                        tags,
                      ],
                      if (description.isNotEmpty) ...[
                        SizedBox(height: compact ? 10 : 12),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 760),
                          child: LayoutBuilder(
                            builder: (context, constraints) {
                              final overflows = _exceeds(
                                description,
                                descStyle,
                                descLines,
                                constraints.maxWidth,
                              );
                              return Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    description,
                                    maxLines: descLines,
                                    overflow: TextOverflow.ellipsis,
                                    style: descStyle,
                                  ),
                                  if (overflows)
                                    Align(
                                      alignment: Alignment.centerRight,
                                      child: TextButton(
                                        onPressed: () => showDialog<void>(
                                          context: context,
                                          builder: (_) =>
                                              _DescriptionDialog(drama: drama),
                                        ),
                                        style: TextButton.styleFrom(
                                          foregroundColor: Colors.white70,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                          ),
                                          minimumSize: const Size(0, 30),
                                          tapTargetSize:
                                              MaterialTapTargetSize.shrinkWrap,
                                        ),
                                        child: const Text('展开简介'),
                                      ),
                                    ),
                                ],
                              );
                            },
                          ),
                        ),
                      ],
                      SizedBox(height: compact ? 12 : 16),
                      Row(
                        children: [
                          _candyPlayButton(details, height: buttonHeight),
                          const SizedBox(width: 12),
                          FollowPill(
                            store: widget.store,
                            drama: drama,
                            height: buttonHeight,
                          ),
                          if (_canDownload) ...[
                            const SizedBox(width: 12),
                            IconButton(
                              tooltip: '下载选集',
                              onPressed: _ready ? _download : null,
                              style: IconButton.styleFrom(
                                fixedSize: Size.square(buttonHeight),
                                backgroundColor: V3.circleButton,
                                foregroundColor: Colors.white,
                                side: const BorderSide(
                                  color: V3.glassCardBorder,
                                ),
                              ),
                              icon: const Icon(Icons.download_rounded),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _candyInfo(DramaDetails details, _Metrics m) {
    final drama = details.drama;
    final palette = V3Colors.of(context);
    final stats = [
      if (drama.onlineDate.isNotEmpty) '${drama.onlineDate} 上线',
      if (drama.views.isNotEmpty && drama.views != '0') '播放 ${drama.views}',
    ].join(' · ');
    final tags = _candyTags(drama);
    final descStyle = TextStyle(
      fontSize: 14,
      height: 1.6,
      color: palette.textSecondary,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                stats,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: palette.textTertiary),
              ),
            ),
            const SizedBox(width: 12),
            FollowPill(store: widget.store, drama: drama, height: 38),
          ],
        ),
        if (tags != null)
          Padding(padding: const EdgeInsets.only(top: 10), child: tags),
        if (drama.description.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final overflows = _exceeds(
                  drama.description,
                  descStyle,
                  4,
                  constraints.maxWidth,
                );
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AnimatedSize(
                      duration: Motion.of(context, Motion.long),
                      curve: Motion.standard,
                      alignment: Alignment.topCenter,
                      child: Text(
                        drama.description,
                        maxLines: _expanded ? null : 4,
                        overflow: _expanded ? null : TextOverflow.ellipsis,
                        style: descStyle,
                      ),
                    ),
                    if (overflows)
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton(
                          onPressed: () =>
                              setState(() => _expanded = !_expanded),
                          style: TextButton.styleFrom(
                            foregroundColor: palette.textSecondary,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            minimumSize: const Size(0, 32),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          child: Text(_expanded ? '收起简介' : '展开简介'),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
      ],
    );
  }

  Widget _candyEpisodeHeader(DramaDetails details, _Metrics m) {
    final palette = V3Colors.of(context);
    final current = details.currentIndex;
    final summary = [
      '${details.episodes.length} 集',
      if (current != null) '当前第 ${details.episodes[current].number} 集',
    ].join(' · ');
    return Row(
      children: [
        Text(
          '选集',
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.3,
            color: palette.textPrimary,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            summary,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13, color: palette.textTertiary),
          ),
        ),
        if (current != null)
          TextButton(
            onPressed: () => _locate(current),
            style: TextButton.styleFrom(foregroundColor: palette.textPrimary),
            child: const Text('定位当前'),
          ),
      ],
    );
  }

  Widget _candyRoutes(DramaDetails details, _Metrics m, EpisodeScope scope) {
    final palette = V3Colors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '线路',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w800,
            color: palette.textPrimary,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final route in scope.routes)
              _RouteChip(
                label: '${route.name} (${route.entries.length})',
                selected: route.name == scope.routeName,
                metrics: m,
                candy: true,
                onPressed: () => _selectRoute(details, route.name),
              ),
          ],
        ),
      ],
    );
  }

  Widget _widePage(DramaDetails details, {required bool desktop}) {
    final m = desktop ? _desktop : _pad;
    final top = MediaQuery.paddingOf(context).top + 64;
    final inset = desktop ? 32.0 : 24.0;
    final gap = desktop ? 40.0 : 32.0;
    final side = desktop ? 420.0 : 380.0;
    final drama = details.drama;
    final info = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: desktop ? 20 : 18,
          children: [
            _cover(drama, m),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 4),
                child: _enter(0, _followingHeadline(details, m, 4)),
              ),
            ),
          ],
        ),
        if (_stats(drama, m) case final stats?)
          Padding(
            padding: EdgeInsets.only(top: desktop ? 18 : 16),
            child: _enter(1, stats),
          ),
        if (_tags(drama, m) case final tags?)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: _enter(2, tags),
          ),
        Padding(
          padding: EdgeInsets.only(top: desktop ? 22 : 20),
          child: Row(
            spacing: 12,
            children: [
              Expanded(child: _playButton(details, m)),
              if (_canDownload) _downloadButton(m),
            ],
          ),
        ),
        if (drama.description.isNotEmpty)
          Padding(
            padding: EdgeInsets.only(top: desktop ? 22 : 20),
            child: _enter(3, _description(drama, m)),
          ),
        if (_showsCast(details))
          Padding(
            padding: EdgeInsets.only(top: desktop ? 22 : 20),
            child: _enter(4, _castSection(details)),
          ),
        if (details.warning.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: _warning(details.warning, m),
          ),
      ],
    );
    final episodeList = details.episodes.isEmpty
        ? SizedBox(
            key: const ValueKey('status'),
            height: 320,
            child: _episodeStatus(details),
          )
        : Column(
            key: const ValueKey('episodes'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: desktop ? 44 : 48,
                child: _episodeHeader(details, m),
              ),
              if (details.groupCount > 1)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (var group = 0; group < details.groupCount; group++)
                        _groupChip(details, m, group),
                    ],
                  ),
                ),
              Padding(
                padding: const EdgeInsets.only(top: 14),
                child: desktop ? _grid(details, m) : _swipeGroups(details, m),
              ),
            ],
          );
    final episodes = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (details.seasons.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _seasonRow(details, m),
          ),
        FadeSwitcher(alignment: Alignment.topCenter, child: episodeList),
      ],
    );
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: _appBar(details, 64),
      body: SingleChildScrollView(
        child: _withBackdrop(
          drama,
          top + 336,
          Padding(
            padding: EdgeInsets.fromLTRB(inset, top + 4, inset, 40),
            child: LayoutBuilder(
              builder: (context, constraints) =>
                  constraints.maxWidth >= side + gap + 480
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: gap,
                      children: [
                        SizedBox(width: side, child: info),
                        Expanded(child: episodes),
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: gap,
                      children: [info, episodes],
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _televisionPage(DramaDetails details) {
    if (_ready && !_entered) {
      _entered = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _televisionDetail.currentState?.focusPlay();
      });
    }
    return Scaffold(
      body: TelevisionDetail(
        key: _televisionDetail,
        details: details,
        store: widget.store,
        status: _episodeStatus(details, autofocus: true),
        onResume: _ready
            ? () => _play(details.resumeIndex, resume: true)
            : null,
        onEpisode: _play,
        onSeason: (season) => unawaited(_selectSeason(season)),
        onDescription: () => showDialog<void>(
          context: context,
          builder: (_) => _DescriptionDialog(drama: details.drama),
        ),
      ),
    );
  }

  Widget _cover(Drama drama, _Metrics m) => DecoratedBox(
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(m.coverRadius),
      boxShadow: const [
        BoxShadow(
          color: Color(0x4D000000),
          blurRadius: 26,
          offset: Offset(0, 10),
        ),
      ],
    ),
    child: SizedBox.fromSize(
      size: m.cover,
      child: DramaCover(
        drama: drama,
        radius: m.coverRadius,
        // 详情页封面不参与 Hero 过渡：打开时飞入、返回时飞出会拖慢首屏，
        // 长按返回还会看到封面往回缩，直接去掉（任务 3）。
      ),
    ),
  );

  Widget _headline(
    DramaDetails details,
    _Metrics m, {
    double spacing = 8,
    List<Widget> trailing = const [],
  }) {
    final drama = details.drama;
    TextStyle sub(double size) => TextStyle(
      fontSize: size,
      height: 1.5,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    final meta = [
      SourceSite.byId(drama.source).name,
      if (drama.episodes > 0) '共 ${drama.episodes} 集',
      if (drama.releaseStatus.isNotEmpty && drama.releaseStatus != 'unknown')
        drama.releaseLabel,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: spacing,
      children: [
        Text(
          drama.title,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: m.title,
            fontWeight: FontWeight.w800,
            height: 1.3,
          ),
        ),
        Text(meta.join(' · '), style: sub(m.meta)),
        if (drama.score.isNotEmpty)
          Text('评分 ${drama.score}', style: sub(m.meta)),
        if (drama.category.isNotEmpty) Text(drama.category, style: sub(m.meta)),
        if (drama.source == 'huangdou')
          Text(
            drama.vipStatus == null
                ? 'VIP 状态待补齐'
                : drama.vip
                ? 'VIP 内容'
                : '免费内容',
            style: sub(m.tag),
          ),
        ...trailing,
      ],
    );
  }

  Widget _followingHeadline(DramaDetails details, _Metrics m, double top) =>
      ConstrainedBox(
        constraints: BoxConstraints(minHeight: m.cover.height - top),
        child: IntrinsicHeight(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _headline(details, m),
              const Spacer(),
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: FollowPill(
                  store: widget.store,
                  drama: details.drama,
                  height: m.follow,
                ),
              ),
            ],
          ),
        ),
      );

  Widget? _stats(Drama drama, _Metrics m) {
    final stats = [
      if (drama.onlineDate.isNotEmpty) '${drama.onlineDate} 上线',
      if (drama.views.isNotEmpty && drama.views != '0') '播放 ${drama.views}',
    ];
    if (stats.isEmpty) return null;
    return Text(
      stats.join(' · '),
      style: TextStyle(
        fontSize: m.note,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    );
  }

  Widget? _tags(Drama drama, _Metrics m) {
    if (drama.tags.isEmpty) return null;
    final colors = Theme.of(context).colorScheme;
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final tag in drama.tags.take(12))
          DecoratedBox(
            decoration: BoxDecoration(
              color: colors.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              child: Text(tag, style: TextStyle(fontSize: m.tag)),
            ),
          ),
      ],
    );
  }

  Widget _description(Drama drama, _Metrics m) {
    final colors = Theme.of(context).colorScheme;
    final style = TextStyle(
      fontSize: m.body,
      height: m.bodyHeight,
      color: colors.onSurfaceVariant,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final overflows = _exceeds(
          drama.description,
          style,
          3,
          constraints.maxWidth,
        );
        final label = Text(_expanded ? '收起简介' : '展开简介');
        void toggle() => setState(() => _expanded = !_expanded);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AnimatedSize(
              duration: Motion.of(context, Motion.long),
              curve: Motion.standard,
              alignment: Alignment.topCenter,
              child: Text(
                drama.description,
                maxLines: _expanded ? null : 3,
                overflow: _expanded ? null : TextOverflow.ellipsis,
                style: style,
              ),
            ),
            if (overflows)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: toggle,
                  child: FadeSwitcher(
                    duration: Motion.short,
                    child: KeyedSubtree(key: ValueKey(_expanded), child: label),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  bool _exceeds(String text, TextStyle style, int maxLines, double width) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      maxLines: maxLines,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout(maxWidth: width);
    final exceeds = painter.didExceedMaxLines;
    painter.dispose();
    return exceeds;
  }

  Widget _warning(String text, _Metrics m) {
    final color = Theme.of(context).colorScheme.error;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 6,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(
            Icons.error_outline_rounded,
            size: m.note + 3,
            color: color,
          ),
        ),
        Expanded(
          child: Text(
            text,
            style: TextStyle(fontSize: m.note, height: 1.5, color: color),
          ),
        ),
      ],
    );
  }

  Widget _playButton(DramaDetails details, _Metrics m) {
    final label = details.watch != null && details.episodes.isNotEmpty
        ? '继续播放 · 第 ${details.episodes[details.resumeIndex].number} 集'
        : '立即播放';
    return FocusRing(
      radius: m.button / 2,
      child: FilledButton.icon(
        key: const ValueKey('detail-play'),
        onPressed: _ready
            ? () => _play(details.resumeIndex, resume: true)
            : null,
        style: FilledButton.styleFrom(
          minimumSize: Size(0, m.button),
          iconSize: m.buttonIcon,
          textStyle: TextStyle(
            fontSize: m.buttonText,
            fontWeight: FontWeight.w700,
          ),
        ),
        icon: const Icon(Icons.play_arrow_rounded),
        label: FadeSwitcher(
          child: Text(
            label,
            key: ValueKey(label),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
    );
  }

  Widget _downloadButton(_Metrics m) => FocusRing(
    radius: m.button / 2,
    child: FilledButton.tonalIcon(
      onPressed: _ready ? _download : null,
      style: FilledButton.styleFrom(
        minimumSize: Size(0, m.button),
        iconSize: m.buttonIcon - 2,
        textStyle: TextStyle(
          fontSize: m.buttonText - 1,
          fontWeight: FontWeight.w600,
        ),
      ),
      icon: const Icon(Icons.download_rounded),
      label: const Text('下载选集'),
    ),
  );

  Widget _episodeStatus(DramaDetails details, {bool autofocus = false}) =>
      FadeSwitcher(
        child: details.loading
            ? const StatusView.loading(key: ValueKey('loading'))
            : _episodeError(details, autofocus),
      );

  Widget _episodeError(DramaDetails details, bool autofocus) {
    return ErrorStatusView(
      key: const ValueKey('error'),
      title: details.error != null ? '剧集信息暂时不可用' : '暂时没有可播放的集数',
      message: details.error ?? '可以更新剧集信息后重试。',
      icon: Icons.error_outline_rounded,
      source: widget.drama.source,
      store: widget.store,
      verify: webViewVerifier(context),
      retryLabel: '重试',
      onRetry: details.load,
      autofocus: autofocus,
    );
  }

  Widget _episodeTitle(DramaDetails details, _Metrics m) {
    final current = details.currentIndex;
    final summary = [
      '${details.episodes.length} 集',
      if (current != null) '当前第 ${details.episodes[current].number} 集',
    ].join(' · ');
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '选集',
          style: TextStyle(fontSize: m.section, fontWeight: FontWeight.w700),
        ),
        const SizedBox(width: 8),
        Text(
          summary,
          style: TextStyle(
            fontSize: m.summary,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  Widget _episodeHeader(DramaDetails details, _Metrics m) => Row(
    children: [
      Expanded(
        child: Align(
          alignment: Alignment.centerLeft,
          child: _episodeTitle(details, m),
        ),
      ),
      if (details.currentIndex case final current?)
        TextButton(
          onPressed: () => _locate(current),
          child: const Text('定位当前'),
        ),
    ],
  );

  /// 当前线路下的剧集分组视图。单线路源返回空 routes，调用方走原路径。
  EpisodeScope _routeScope(DramaDetails details) => resolveDetailEpisodeScope(
    details,
    routeDramaId: _routeDramaId,
    selectedRoute: _routeName,
    routeGroup: _routeGroup,
  );

  /// 「线路」区块：只在多线路时出现，统一 16px 边距，放在「选集」上方。
  Widget _routeSection(DramaDetails details, _Metrics m, EpisodeScope scope) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 10, 16, 0),
            child: Text(
              '线路',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
            ),
          ),
          const SizedBox(height: 6),
          SizedBox(
            height: m.chip + 10,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
              itemCount: scope.routes.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final route = scope.routes[index];
                final selected = route.name == scope.routeName;
                return _RouteChip(
                  label: '${route.name} (${route.entries.length})',
                  selected: selected,
                  metrics: m,
                  onPressed: () => _selectRoute(details, route.name),
                );
              },
            ),
          ),
        ],
      );

  /// 切换线路：记住选择，并把分组重置到该线路的第 0 组。
  void _selectRoute(DramaDetails details, String route) {
    if (route == _routeName && _routeDramaId == details.drama.id) return;
    setState(() {
      _routeName = route;
      _routeDramaId = details.drama.id;
      _routeGroup = 0;
    });
  }

  Widget _seasonRow(DramaDetails details, _Metrics m) => _SeasonStrip(
    seasons: details.seasons,
    current: details.drama.id,
    store: widget.store,
    metrics: m,
    collapsed: AppScope.formFactorOf(context) == FormFactor.window,
    onSelected: (season) => unawaited(_selectSeason(season)),
  );

  bool _showsCast(DramaDetails details) =>
      details.cast.isNotEmpty ||
      AppScope.of(context).repository.supportsCast(details.drama.source);

  /// 演员默认收起也不加载；点开标题时才向源要一次，避免拖住选集。
  Widget _castSection(DramaDetails details) {
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () {
            final open = !_castOpen;
            setState(() => _castOpen = open);
            if (open) unawaited(details.ensureCast());
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '本剧的演员',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: colors.onSurface,
                  ),
                ),
                const SizedBox(width: 4),
                AnimatedRotation(
                  turns: _castOpen ? 0.5 : 0,
                  duration: Motion.of(context, Motion.short),
                  child: Icon(
                    Icons.expand_more_rounded,
                    size: 20,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
        if (_castOpen) _castBody(details),
      ],
    );
  }

  Widget _castBody(DramaDetails details) {
    final colors = Theme.of(context).colorScheme;
    if (details.cast.isNotEmpty) {
      return Padding(
        padding: const EdgeInsets.only(top: 4),
        child: _castList(details.cast),
      );
    }
    if (details.castLoading) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Row(
          children: [
            const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 10),
            Text(
              '正在加载演员…',
              style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
            ),
          ],
        ),
      );
    }
    if (details.castFailed) {
      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: GestureDetector(
          onTap: () => unawaited(details.ensureCast()),
          child: Text(
            '演员加载失败，点此重试',
            style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Text(
        '暂无演员信息',
        style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
      ),
    );
  }

  Widget _castList(List<ActorInfo> cast) {
    final loadAvatar = !mobilePlatform;
    final avatarDecode = (54 * MediaQuery.of(context).devicePixelRatio).round();
    return SizedBox(
      height: 88,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: cast.length,
        separatorBuilder: (_, _) => const SizedBox(width: 14),
        itemBuilder: (context, index) {
          final actor = cast[index];
          return SizedBox(
            width: 58,
            child: GestureDetector(
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => ActorPage(store: widget.store, actor: actor),
                ),
              ),
              child: Column(
                children: [
                  ClipOval(
                    child: SizedBox(
                      width: 54,
                      height: 54,
                      child: loadAvatar && actor.avatar.startsWith('http')
                          ? Stack(
                              fit: StackFit.expand,
                              children: [
                                _actorInitial(actor),
                                Image.network(
                                  actor.avatar,
                                  fit: BoxFit.cover,
                                  cacheWidth: avatarDecode,
                                  cacheHeight: avatarDecode,
                                  filterQuality: FilterQuality.low,
                                  frameBuilder: fadeInFrameBuilder,
                                  errorBuilder: (_, _, _) =>
                                      _actorInitial(actor),
                                ),
                              ],
                            )
                          : _actorInitial(actor),
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    actor.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _actorInitial(ActorInfo actor) => Container(
    color: Colors.grey.shade300,
    alignment: Alignment.center,
    child: Text(
      actor.name.isEmpty ? '演' : actor.name.substring(0, 1),
      style: const TextStyle(
        fontSize: 20,
        fontWeight: FontWeight.w700,
        color: Colors.white,
      ),
    ),
  );

  Future<void> _selectSeason(DramaSeason season) async {
    final details = _details!;
    if (season.drama.id == details.drama.id) return;
    _handle?.dispose();
    _handle = null;
    if (_castOpen) setState(() => _castOpen = false);
    await details.selectSeason(season);
  }

  Widget _groupChip(
    DramaDetails details,
    _Metrics m,
    int group, {
    bool candy = false,
  }) => _GroupChip(
    key: _groupKey(group),
    label: details.groupLabel(group),
    selected: group == details.group,
    metrics: m,
    candy: candy,
    onPressed: () => details.selectGroup(group),
  );

  PageController _groupPagerFor(DramaDetails details) {
    final drama = details.drama.id;
    final pager = _groupPager;
    if (pager != null && drama == _groupPagerDrama) return pager;
    if (pager != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => pager.dispose());
    }
    _groupPagerDrama = drama;
    _groupTarget = null;
    _groupDragging = false;
    return _groupPager = PageController(initialPage: details.group);
  }

  Widget _swipeGroups(
    DramaDetails details,
    _Metrics m, {
    double gutter = 0,
    bool candy = false,
  }) {
    final pager = _groupPagerFor(details);
    final group = details.group;
    WidgetsBinding.instance.addPostFrameCallback((_) => _followGroup(group));
    final extent = _cellExtent(m);
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = _columnsFor(
          details,
          m,
          constraints.maxWidth - gutter * 2,
        );
        double heightOf(int group) {
          final rows = (details.episodesIn(group).length / columns).ceil();
          return rows * extent + math.max(0, rows - 1) * m.cellGap;
        }

        return NotificationListener<ScrollNotification>(
          onNotification: (notification) =>
              _groupScrolled(notification, details),
          child: AnimatedBuilder(
            animation: pager,
            builder: (context, child) {
              final page =
                  pager.hasClients &&
                      pager.positions.length == 1 &&
                      pager.position.hasContentDimensions
                  ? pager.page ?? group.toDouble()
                  : group.toDouble();
              final last = details.groupCount - 1;
              final low = page.floor().clamp(0, last);
              final high = (low + 1).clamp(0, last);
              return SizedBox(
                height: lerpDouble(heightOf(low), heightOf(high), page - low),
                child: child,
              );
            },
            child: PageView.builder(
              key: ValueKey(details.drama.id),
              controller: pager,
              itemCount: details.groupCount,
              itemBuilder: (context, group) => OverflowBox(
                alignment: Alignment.topCenter,
                maxHeight: double.infinity,
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: gutter),
                  child: _groupRows(
                    details,
                    m,
                    group,
                    columns,
                    extent,
                    candy: candy,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  bool _groupScrolled(ScrollNotification notification, DramaDetails details) {
    if (notification.depth != 0 ||
        notification.metrics.axis != Axis.horizontal) {
      return false;
    }
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _groupDragging = true;
      _groupTarget = null;
    } else if (notification is ScrollEndNotification && _groupDragging) {
      _groupDragging = false;
      final page = _groupPager?.page?.round();
      if (page != null && page != details.group) _swipeTo(details, page);
    }
    return false;
  }

  void _followGroup(int group) {
    final pager = _groupPager;
    if (!mounted || pager == null || !pager.hasClients || _groupDragging) {
      return;
    }
    final page = pager.page;
    if (page == null || _groupTarget == group) return;
    if ((page - group).abs() < .01) return;
    final from = page.round();
    if ((group - from).abs() > 1) {
      pager.jumpToPage(group > from ? group - 1 : group + 1);
    }
    _groupTarget = group;
    unawaited(
      pager
          .animateToPage(
            group,
            duration: Motion.of(context, Motion.long),
            curve: Motion.standard,
          )
          .whenComplete(() {
            if (_groupTarget == group) _groupTarget = null;
          }),
    );
  }

  void _renewKeys(String drama) {
    if (drama == _keyedDrama) return;
    _keyedDrama = drama;
    _currentEpisode = GlobalKey();
    _groupKeys.clear();
  }

  GlobalKey _groupKey(int group) {
    while (_groupKeys.length <= group) {
      _groupKeys.add(GlobalKey());
    }
    return _groupKeys[group];
  }

  void _swipeTo(DramaDetails details, int group) {
    details.selectGroup(group);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final chip = _groupKey(group).currentContext;
      if (chip == null || !chip.mounted) return;
      final position = Scrollable.maybeOf(
        chip,
        axis: Axis.horizontal,
      )?.position;
      final box = chip.findRenderObject();
      if (position == null || box == null) return;
      unawaited(
        position.ensureVisible(
          box,
          alignment: .5,
          duration: Motion.of(chip, Motion.medium),
          curve: Motion.standard,
        ),
      );
    });
  }

  int _columnsFor(DramaDetails details, _Metrics m, double width) =>
      episodesNamed(details.episodes) ? 1 : m.columnsFor(width);

  double _cellExtent(_Metrics m) =>
      math.max(m.cell, MediaQuery.textScalerOf(context).scale(m.cellText) + 28);

  Widget _grid(DramaDetails details, _Metrics m, {bool candy = false}) {
    final extent = _cellExtent(m);
    return LayoutBuilder(
      builder: (context, constraints) {
        final fade = Motion.of(context, Motion.medium);
        return TweenAnimationBuilder<double>(
          tween: Tween(begin: fade == Duration.zero ? 1 : 0, end: 1),
          duration: fade,
          curve: Motion.standard,
          builder: (context, value, child) =>
              Opacity(opacity: value, child: child),
          child: _groupRows(
            details,
            m,
            details.group,
            _columnsFor(details, m, constraints.maxWidth),
            extent,
            scope: _routeScope(details),
            candy: candy,
          ),
        );
      },
    );
  }

  Widget _groupRows(
    DramaDetails details,
    _Metrics m,
    int group,
    int columns,
    double extent, {
    EpisodeScope? scope,
    bool candy = false,
  }) {
    final current = details.currentIndex;
    final start = group * episodeGroupSize;
    // 多线路时用 scope 切出来的条目（含真实索引与压缩后的标签），
    // 单线路仍走原来的 details.episodesIn。
    final routeEntries =
        scope != null && scope.routes.length > 1 && group == scope.group
        ? scope.entries
        : null;
    final episodes = routeEntries == null
        ? details.episodesIn(group)
        : [for (final entry in routeEntries) entry.episode];
    final named = episodesNamed(details.episodes);
    Widget cell(int offset) {
      final index = routeEntries == null
          ? start + offset
          : routeEntries[offset].index;
      final episode = episodes[offset];
      return _EpisodeCell(
        key: index == current
            ? _currentEpisode
            : ValueKey('episode-${episode.number}'),
        episode: episode,
        named: named,
        metrics: m,
        current: index == current,
        watched: current != null && index < current,
        candy: candy,
        onPressed: () => _play(index),
      );
    }

    return Column(
      spacing: m.cellGap,
      children: [
        for (var row = 0; row < episodes.length; row += columns)
          SizedBox(
            height: extent,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: m.cellGap,
              children: [
                for (var offset = row; offset < row + columns; offset++)
                  Expanded(
                    child: offset < episodes.length
                        ? cell(offset)
                        : const SizedBox.shrink(),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

class _SeasonStrip extends StatefulWidget {
  const _SeasonStrip({
    required this.seasons,
    required this.current,
    required this.store,
    required this.metrics,
    required this.collapsed,
    required this.onSelected,
  });
  final bool collapsed;
  final List<DramaSeason> seasons;
  final String current;
  final LocalStore store;
  final _Metrics metrics;
  final ValueChanged<DramaSeason> onSelected;

  @override
  State<_SeasonStrip> createState() => _SeasonStripState();
}

class _SeasonStripState extends State<_SeasonStrip> {
  static const _cardWidth = 116.0;
  static const _gap = 8.0;
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _reveal(animate: false);
  }

  @override
  void didUpdateWidget(_SeasonStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.current != widget.current) _reveal(animate: true);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _reveal({required bool animate}) {
    final index = widget.seasons.indexWhere(
      (season) => season.drama.id == widget.current,
    );
    if (index <= 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final offset = (index * (_cardWidth + _gap) - _cardWidth / 2).clamp(
        0.0,
        _scroll.position.maxScrollExtent,
      );
      if (animate) {
        _scroll.animateTo(
          offset,
          duration: Motion.medium,
          curve: Curves.easeOut,
        );
      } else {
        _scroll.jumpTo(offset);
      }
    });
  }

  String _status(DramaSeason season, bool selected) {
    if (selected) return '正在浏览';
    final watched = widget.store.watched(season.drama.id);
    if (watched != null && !watched.finished) return '看至第${watched.episode}集';
    if (season.upcoming) return '待上线';
    return season.drama.episodes > 0 ? '共 ${season.drama.episodes} 集' : '';
  }

  void _openMenu() {
    unawaited(
      showAnchoredPanel<void>(
        context: context,
        width: context.size!.width,
        builder: (_) => GridView.builder(
          shrinkWrap: true,
          padding: const EdgeInsets.all(12),
          itemCount: widget.seasons.length,
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 150,
            mainAxisExtent: 82,
            mainAxisSpacing: _gap,
            crossAxisSpacing: _gap,
          ),
          itemBuilder: (menu, index) =>
              _card(menu, widget.seasons[index], (season) {
                Navigator.pop(menu);
                widget.onSelected(season);
              }),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final m = widget.metrics;
    final background = colors.surfaceContainerHighest.withValues(alpha: .55);
    final currentLabel = widget.seasons
        .where((season) => season.drama.id == widget.current)
        .firstOrNull
        ?.label;
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 10,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              Icon(Icons.layers_rounded, size: 16, color: colors.primary),
              const SizedBox(width: 6),
              Text(
                '系列多季',
                style: TextStyle(
                  fontSize: m.section,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: colors.primary.withValues(alpha: .16),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '共 ${widget.seasons.length} 季',
                  style: TextStyle(fontSize: m.tag, color: colors.primary),
                ),
              ),
              const Spacer(),
              if (widget.collapsed) ...[
                if (currentLabel != null)
                  Text(
                    currentLabel,
                    style: TextStyle(
                      fontSize: m.tag,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                Icon(
                  Icons.expand_more_rounded,
                  size: 20,
                  color: colors.onSurfaceVariant,
                ),
              ] else
                Text(
                  '左右滑动切换',
                  style: TextStyle(
                    fontSize: m.tag,
                    color: colors.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        ),
        if (!widget.collapsed)
          SizedBox(
            height: 90,
            child: ListView.separated(
              controller: _scroll,
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              itemCount: widget.seasons.length,
              separatorBuilder: (_, _) => const SizedBox(width: _gap),
              itemBuilder: (context, index) =>
                  _card(context, widget.seasons[index], widget.onSelected),
            ),
          ),
      ],
    );
    if (widget.collapsed) {
      return Material(
        color: background,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: _openMenu,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(4, 10, 4, 10),
            child: content,
          ),
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.fromLTRB(4, 10, 4, 12),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(16),
      ),
      child: content,
    );
  }

  Widget _card(
    BuildContext context,
    DramaSeason season,
    ValueChanged<DramaSeason> onSelected,
  ) {
    final colors = Theme.of(context).colorScheme;
    final m = widget.metrics;
    final selected = season.drama.id == widget.current;
    final foreground = selected ? colors.onPrimaryContainer : colors.onSurface;
    final muted = selected
        ? colors.onPrimaryContainer.withValues(alpha: .8)
        : colors.onSurfaceVariant;
    final status = _status(season, selected);
    final online = season.onlineLabel;
    return FocusRing(
      radius: 12,
      child: Material(
        color: selected ? colors.primaryContainer : colors.surfaceContainer,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: selected ? null : () => onSelected(season),
          child: Container(
            width: _cardWidth,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              spacing: 3,
              children: [
                Row(
                  spacing: 4,
                  children: [
                    Flexible(
                      child: Text(
                        season.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: m.meta,
                          fontWeight: FontWeight.w700,
                          color: foreground,
                        ),
                      ),
                    ),
                    if (selected)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: colors.onPrimaryContainer.withValues(
                            alpha: .14,
                          ),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '当前',
                          style: TextStyle(
                            fontSize: m.tag * .85,
                            color: colors.onPrimaryContainer,
                          ),
                        ),
                      ),
                  ],
                ),
                if (status.isNotEmpty)
                  Text(
                    status,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: m.tag, color: muted),
                  ),
                if (online != null)
                  Text(
                    online,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: m.tag * .85,
                      color: muted.withValues(alpha: .7),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _GroupChip extends StatelessWidget {
  const _GroupChip({
    super.key,
    required this.label,
    required this.selected,
    required this.metrics,
    required this.onPressed,
    this.candy = false,
  });
  final String label;
  final bool selected;
  final _Metrics metrics;
  final VoidCallback onPressed;
  final bool candy;

  @override
  Widget build(BuildContext context) {
    if (candy) {
      final palette = V3Colors.of(context);
      return V3Pressable(
        focusRadius: 999,
        onTap: onPressed,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: selected ? palette.pillWhite : palette.chipBackground,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: selected ? Colors.transparent : palette.chipBorder,
            ),
          ),
          child: Container(
            height: metrics.chip,
            alignment: Alignment.center,
            padding: EdgeInsets.symmetric(horizontal: metrics.chipPadding),
            child: Text(
              label,
              style: TextStyle(
                fontSize: metrics.chipText,
                fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                color: selected ? palette.onPillWhite : palette.chipForeground,
              ),
            ),
          ),
        ),
      );
    }
    final colors = Theme.of(context).colorScheme;
    final m = metrics;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(m.chipRadius),
    );
    final padding = EdgeInsets.symmetric(horizontal: m.chipPadding);
    final size = Size(0, m.chip);
    return FocusRing(
      radius: m.chipRadius,
      child: selected
          ? FilledButton.tonal(
              onPressed: onPressed,
              style: FilledButton.styleFrom(
                shape: shape,
                padding: padding,
                minimumSize: size,
                textStyle: TextStyle(
                  fontSize: m.chipText,
                  fontWeight: FontWeight.w600,
                ),
              ),
              child: Text(label),
            )
          : OutlinedButton(
              onPressed: onPressed,
              style: OutlinedButton.styleFrom(
                shape: shape,
                padding: padding,
                minimumSize: size,
                foregroundColor: colors.onSurfaceVariant,
                side: BorderSide(color: colors.outlineVariant),
                textStyle: TextStyle(fontSize: m.chipText),
              ),
              child: Text(label),
            ),
    );
  }
}

/// 线路胶囊：与分组胶囊同一套尺寸，多线路源才出现。
class _RouteChip extends StatelessWidget {
  const _RouteChip({
    required this.label,
    required this.selected,
    required this.metrics,
    required this.onPressed,
    this.candy = false,
  });
  final String label;
  final bool selected;
  final _Metrics metrics;
  final VoidCallback onPressed;
  final bool candy;

  @override
  Widget build(BuildContext context) {
    if (candy) {
      final palette = V3Colors.of(context);
      return V3Pressable(
        focusRadius: 999,
        onTap: onPressed,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: selected ? palette.pillWhite : palette.chipBackground,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: selected ? Colors.transparent : palette.chipBorder,
            ),
          ),
          child: Container(
            height: metrics.chip,
            alignment: Alignment.center,
            padding: EdgeInsets.symmetric(horizontal: metrics.chipPadding),
            child: Text(
              label,
              style: TextStyle(
                fontSize: metrics.chipText,
                fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                color: selected ? palette.onPillWhite : palette.chipForeground,
              ),
            ),
          ),
        ),
      );
    }
    final colors = Theme.of(context).colorScheme;
    final m = metrics;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(m.chipRadius),
    );
    final padding = EdgeInsets.symmetric(horizontal: m.chipPadding);
    final size = Size(0, m.chip);
    return FocusRing(
      radius: m.chipRadius,
      child: selected
          ? FilledButton.tonal(
              onPressed: onPressed,
              style: FilledButton.styleFrom(
                shape: shape,
                padding: padding,
                minimumSize: size,
                textStyle: TextStyle(
                  fontSize: m.chipText,
                  fontWeight: FontWeight.w600,
                ),
              ),
              child: Text(label),
            )
          : OutlinedButton(
              onPressed: onPressed,
              style: OutlinedButton.styleFrom(
                shape: shape,
                padding: padding,
                minimumSize: size,
                foregroundColor: colors.onSurfaceVariant,
                side: BorderSide(color: colors.outlineVariant),
                textStyle: TextStyle(fontSize: m.chipText),
              ),
              child: Text(label),
            ),
    );
  }
}

class _EpisodeCell extends StatelessWidget {
  const _EpisodeCell({
    super.key,
    required this.episode,
    required this.named,
    required this.metrics,
    required this.current,
    required this.watched,
    required this.onPressed,
    this.candy = false,
  });
  final Episode episode;
  final bool named;
  final _Metrics metrics;
  final bool current;
  final bool watched;
  final VoidCallback onPressed;
  final bool candy;

  @override
  Widget build(BuildContext context) {
    if (candy) {
      final palette = V3Colors.of(context);
      final radius = BorderRadius.circular(metrics.cellRadius);
      final style = TextStyle(
        fontSize: metrics.cellText,
        fontWeight: current
            ? FontWeight.w800
            : watched
            ? FontWeight.w400
            : FontWeight.w600,
        color: current
            ? palette.onPillWhite
            : watched
            ? palette.chipMuted
            : palette.chipForeground,
      );
      return V3Pressable(
        focusRadius: metrics.cellRadius,
        onTap: onPressed,
        child: Semantics(
          button: true,
          label:
              '${named ? episode.label : '第 ${episode.number} 集'}'
              '${episode.vip ? '，VIP' : ''}',
          excludeSemantics: true,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: current ? palette.pillWhite : palette.chipBackground,
              borderRadius: radius,
              border: Border.all(
                color: current ? Colors.transparent : palette.chipBorder,
              ),
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (named)
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      14,
                      0,
                      episode.vip ? 36 : 14,
                      0,
                    ),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        episode.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: style,
                      ),
                    ),
                  )
                else
                  Center(child: Text('${episode.number}', style: style)),
                if (episode.vip)
                  Positioned(
                    right: 5,
                    top: 4,
                    child: Text(
                      'VIP',
                      style: TextStyle(
                        fontSize: metrics.cellText - 7,
                        fontWeight: FontWeight.w800,
                        color: vipGold,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    }
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final radius = BorderRadius.circular(metrics.cellRadius);
    final style = TextStyle(
      fontSize: metrics.cellText,
      fontWeight: current
          ? FontWeight.w800
          : watched
          ? FontWeight.w400
          : FontWeight.w600,
      color: current
          ? colors.onPrimaryContainer
          : watched
          ? colors.onSurfaceVariant
          : colors.onSurface,
    );
    return FocusRing(
      radius: metrics.cellRadius,
      child: Semantics(
        button: true,
        label:
            '${named ? episode.label : '第 ${episode.number} 集'}'
            '${episode.vip ? '，VIP' : ''}',
        excludeSemantics: true,
        child: Material(
          color: current ? colors.primaryContainer : colors.surfaceContainer,
          borderRadius: radius,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (named)
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      14,
                      0,
                      episode.vip ? 36 : 14,
                      0,
                    ),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        episode.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: style,
                      ),
                    ),
                  )
                else
                  Center(child: Text('${episode.number}', style: style)),
                if (episode.vip)
                  Positioned(
                    right: 5,
                    top: 4,
                    child: Text(
                      'VIP',
                      style: TextStyle(
                        fontSize: metrics.cellText - 7,
                        fontWeight: FontWeight.w800,
                        color: dark ? vipGold : const Color(0xFFB08200),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DescriptionDialog extends StatefulWidget {
  const _DescriptionDialog({required this.drama});
  final Drama drama;

  @override
  State<_DescriptionDialog> createState() => _DescriptionDialogState();
}

class _DescriptionDialogState extends State<_DescriptionDialog> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(KeyEvent event) {
    final step = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowUp => -120.0,
      LogicalKeyboardKey.arrowDown => 120.0,
      _ => null,
    };
    if (event is KeyUpEvent || step == null) return KeyEventResult.ignored;
    if (_scroll.hasClients) {
      final position = _scroll.position;
      _scroll.animateTo(
        (position.pixels + step).clamp(0, position.maxScrollExtent),
        duration: const Duration(milliseconds: 150),
        curve: Curves.easeOut,
      );
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: (_, event) => _onKey(event),
    child: AlertDialog(
      title: Text(widget.drama.title),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          controller: _scroll,
          child: Text(
            widget.drama.description,
            style: const TextStyle(fontSize: 16, height: 1.7),
          ),
        ),
      ),
      actions: [
        FocusRing(
          radius: 20,
          child: TextButton(
            autofocus: true,
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('关闭'),
          ),
        ),
      ],
    ),
  );
}
