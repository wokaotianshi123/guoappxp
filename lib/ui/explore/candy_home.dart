import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../drama_feed.dart';
import '../../explore_feed.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../history/history_page.dart';
import '../shell/app_shell.dart';
import '../v3/v3_controls.dart';
import '../v3/v3_tokens.dart';
import '../widgets/cover_backdrop.dart';
import '../widgets/cover_image.dart';
import '../widgets/drama_grid.dart';
import '../widgets/focus_ring.dart';
import 'source_actions.dart';

/// 糖果布局首页：全幅 Hero 轮播海报 → 分类胶囊横项 → 继续观看 →
/// 各分类竖式分项横滑带（每类取前 10 项）。
class CandyHome extends StatefulWidget {
  const CandyHome({
    super.key,
    required this.explore,
    required this.store,
    this.onExitUp,
  });
  final ExploreFeed explore;
  final LocalStore store;
  final VoidCallback? onExitUp;

  @override
  State<CandyHome> createState() => CandyHomeState();
}

class CandyHomeState extends State<CandyHome> {
  final _pager = PageController();
  final _scroll = ScrollController();
  final _heroFocus = FocusNode();
  final Map<String, FocusNode> _categoryFocus = {};
  final Map<String, DramaFeed> _feeds = {};
  var _lastCategory = 0;
  var _heroFocused = false;
  int _heroIndex = 0;
  Timer? _heroTimer;
  String _heroKey = '';

  @override
  void initState() {
    super.initState();
    _scheduleHero();
  }

  @override
  void dispose() {
    _heroTimer?.cancel();
    _heroFocus.dispose();
    for (final node in _categoryFocus.values) {
      node.dispose();
    }
    _pager.dispose();
    _scroll.dispose();
    super.dispose();
  }

  bool focusBanner() {
    if (_heroFocus.context == null) return false;
    if (_scroll.hasClients && _scroll.offset > 0) {
      unawaited(_scroll.animateTo(0, duration: V3.medium, curve: V3.ease));
    }
    _heroFocus.requestFocus();
    _scheduleHero();
    return true;
  }

  void _focusCategory() {
    final tabs = _explore.tabs;
    if (tabs.isEmpty) return;
    final index = _lastCategory.clamp(0, tabs.length - 1);
    final node = _categoryFocus[tabs[index].id];
    node?.requestFocus();
  }

  void _stepHero(int delta) {
    final count = _heroItems.length;
    if (count <= 1 || !_pager.hasClients) return;
    final next = (_heroIndex + delta) % count;
    unawaited(_pager.animateToPage(next, duration: V3.long, curve: V3.ease));
    _scheduleHero(const Duration(seconds: 8));
  }

  KeyEventResult _onHeroKey(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final television = AppScope.formFactorOf(context) == FormFactor.television;
    if (key == LogicalKeyboardKey.arrowLeft) {
      _stepHero(-1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      _stepHero(1);
      return KeyEventResult.handled;
    }
    if (television && key == LogicalKeyboardKey.arrowUp) {
      final onExitUp = widget.onExitUp;
      if (onExitUp != null) {
        onExitUp();
        return KeyEventResult.handled;
      }
    }
    if (television && key == LogicalKeyboardKey.arrowDown) {
      _focusCategory();
      return KeyEventResult.handled;
    }
    if (event is KeyDownEvent &&
        (key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter ||
            key == LogicalKeyboardKey.select ||
            key == LogicalKeyboardKey.gameButtonA ||
            key == LogicalKeyboardKey.space)) {
      final items = _heroItems;
      if (items.isNotEmpty) {
        _open(items[_heroIndex.clamp(0, items.length - 1)]);
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  KeyEventResult _onCategoryRowKey(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent ||
        event.logicalKey != LogicalKeyboardKey.arrowUp ||
        AppScope.formFactorOf(context) != FormFactor.television) {
      return KeyEventResult.ignored;
    }
    return focusBanner() ? KeyEventResult.handled : KeyEventResult.ignored;
  }

  ExploreFeed get _explore => widget.explore;
  LocalStore get _store => widget.store;

  List<CatalogCategory> get _genres => [
    for (final tab in _explore.tabs)
      if (tab.id != recommendTab.id &&
          tab.id.isNotEmpty &&
          !tab.id.startsWith('app:rank:'))
        tab,
  ];

  List<Drama> get _heroItems {
    final items = _explore.feed?.items ?? const <Drama>[];
    final seen = <String>{};
    final result = <Drama>[];
    for (final drama in items) {
      if (!seen.add(drama.id)) continue;
      result.add(drama);
      if (result.length >= 5) break;
    }
    return result;
  }

  Future<void> _refresh() async {
    await _explore.refresh();
    await _explore.reloadFeeds(_feeds.values);
    if (mounted) setState(() {});
  }

  bool get _focusInside {
    final context = FocusManager.instance.primaryFocus?.context;
    return context != null &&
        context.findAncestorStateOfType<CandyHomeState>() == this;
  }

  void _scheduleHero([Duration delay = const Duration(seconds: 5)]) {
    _heroTimer?.cancel();
    _heroTimer = Timer(delay, () {
      if (!mounted) return;
      if (_focusInside) {
        _scheduleHero(const Duration(seconds: 3));
        return;
      }
      final count = _heroItems.length;
      final pager = _pager;
      if (count > 1 && pager.hasClients) {
        final next = (_heroIndex + 1) % count;
        unawaited(
          pager
              .animateToPage(next, duration: V3.long, curve: V3.ease)
              .whenComplete(() {}),
        );
      }
      _scheduleHero();
    });
  }

  void _open(Drama drama, {bool autoplay = false}) => openPage<void>(
    context,
    (_) => DetailPage(store: _store, drama: drama, autoplay: autoplay),
  );

  void _openCategory(CatalogCategory tab) {
    if (tab.id == _explore.tab.id) {
      if (_scroll.hasClients) {
        unawaited(_scroll.animateTo(0, duration: V3.long, curve: V3.ease));
      }
      return;
    }
    openPage<void>(
      context,
      (_) => CandyCategoryPage(explore: _explore, store: _store, tab: tab),
    );
  }

  @override
  Widget build(BuildContext context) {
    final explore = _explore;
    final source = explore.source;
    if (source == null) return const SizedBox.shrink();
    final heroPreview = _heroItems;
    final heroKey = heroPreview.map((drama) => drama.id).join('|');
    if (heroKey != _heroKey) {
      _heroKey = heroKey;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_heroIndex >= heroPreview.length) {
          setState(() => _heroIndex = 0);
          if (_pager.hasClients) _pager.jumpToPage(0);
        }
        _scheduleHero();
      });
    }
    final form = AppScope.formFactorOf(context);
    final inset = V3.pageInset(form);
    final screenWidth = MediaQuery.sizeOf(context).width;
    final cardWidth = switch (form) {
      FormFactor.phone => ((screenWidth - inset * 2 - 11 * 2) / 3.25).clamp(
        98.0,
        110.0,
      ),
      FormFactor.pad => (screenWidth / 7.2).clamp(132.0, 152.0),
      // 电视模式也可能运行在手机 / 高 DPI 设备上：按可用宽度排 5 张左右，
      // 同时保留大屏电视上的 300 上限，避免继续观看和分类横滑带只剩一两张。
      FormFactor.television =>
        ((screenWidth - inset * 2 - V3.cardGap * 4) / 5.2).clamp(120.0, 300.0),
      FormFactor.window => (screenWidth / 9.6).clamp(138.0, 164.0),
    };
    final heroItems = _heroItems;
    final feed = explore.feed;
    final history = [
      for (final entry in _store.history)
        if (entry.drama.source == source.id) entry,
    ].take(12).toList();
    final genres = _genres.take(12).toList();
    final palette = V3Colors.of(context);
    return Scaffold(
      backgroundColor: palette.bgPrimary,
      body: Stack(
        fit: StackFit.expand,
        children: [
          RefreshIndicator(
            color: palette.textPrimary,
            backgroundColor: palette.bgCard,
            onRefresh: _refresh,
            child: CustomScrollView(
              controller: _scroll,
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                SliverToBoxAdapter(
                  child: Focus(
                    focusNode: _heroFocus,
                    onFocusChange: (focused) =>
                        setState(() => _heroFocused = focused),
                    onKeyEvent: _onHeroKey,
                    child: DecoratedBox(
                      position: DecorationPosition.foreground,
                      decoration: BoxDecoration(
                        border: focusVisible(_heroFocused)
                            ? Border.all(
                                color: palette.focusRing.withValues(
                                  alpha: 0.85,
                                ),
                                width: 3,
                              )
                            : null,
                      ),
                      child: _CandyHero(
                        form: form,
                        items: heroItems,
                        loading: feed?.loading ?? false,
                        error: feed?.error ?? '',
                        onRetry: feed == null
                            ? null
                            : () => unawaited(feed.reload(force: true)),
                        pager: _pager,
                        index: _heroIndex,
                        inset: inset,
                        onPageChanged: (i) {
                          setState(() => _heroIndex = i);
                          _scheduleHero();
                        },
                        onUserDrag: () =>
                            _scheduleHero(const Duration(seconds: 8)),
                        onOpen: (drama) => _open(drama),
                      ),
                    ),
                  ),
                ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(inset, 14, 0, 0),
                    child: Focus(
                      canRequestFocus: false,
                      skipTraversal: true,
                      onKeyEvent: _onCategoryRowKey,
                      child: _CandyCategoryRow(
                        tabs: explore.tabs,
                        inset: inset,
                        onTap: _openCategory,
                        focusNodeFor: (i) => _categoryFocus.putIfAbsent(
                          explore.tabs[i].id,
                          FocusNode.new,
                        ),
                        onChipFocus: (i) => _lastCategory = i,
                      ),
                    ),
                  ),
                ),
                if (history.isNotEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(inset, 18, 0, 0),
                      child: _CandyRail(
                        title: '继续观看',
                        inset: inset,
                        width: cardWidth,
                        items: [
                          for (final entry in history)
                            _RailEntry(
                              drama: entry.drama,
                              subtitle: _continueSubtitle(entry),
                              progress: _continueProgress(entry),
                              onTap: () => _open(entry.drama, autoplay: true),
                            ),
                        ],
                        onTitleTap: () => openPage<void>(
                          context,
                          (_) => HistoryPage(store: _store),
                        ),
                      ),
                    ),
                  ),
                for (final tab in genres)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(inset, 22, 0, 0),
                      child: _sectionRail(tab, cardWidth, inset),
                    ),
                  ),
                SliverToBoxAdapter(
                  child: SizedBox(height: form == FormFactor.phone ? 110 : 64),
                ),
              ],
            ),
          ),
          if (form != FormFactor.television)
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(inset, 10, inset, 0),
                  child: Row(
                    children: [
                      Builder(
                        builder: (anchor) => V3Pressable(
                          focusRadius: 999,
                          onTap: () => pickSource(anchor, _store),
                          child: V3Glass(
                            radius: 999,
                            blur: 0,
                            color: V3.circleButton,
                            borderColor: V3.glassCardBorder,
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 120),
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(11, 8, 6, 8),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(
                                      Icons.public_rounded,
                                      size: 16,
                                      color: Colors.white,
                                    ),
                                    const SizedBox(width: 6),
                                    Flexible(
                                      child: Text(
                                        source.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w600,
                                          color: Colors.white,
                                        ),
                                      ),
                                    ),
                                    Icon(
                                      Icons.expand_more_rounded,
                                      size: 18,
                                      color: Colors.white.withValues(
                                        alpha: 0.6,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const Spacer(),
                      V3CircleButton(
                        icon: Icons.refresh_rounded,
                        tooltip: '刷新',
                        onTap: () => unawaited(_refresh()),
                      ),
                      const SizedBox(width: 6),
                      V3CircleButton(
                        icon: Icons.search_rounded,
                        tooltip: '搜索',
                        onTap: () => openSearch(context, _store, source),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  String _continueSubtitle(WatchEntry entry) {
    final total = entry.drama.episodes;
    if (total > 0 && entry.episode >= total && entry.finished) return '已看完';
    return total > 0
        ? '看到第 ${entry.episode} 集 · 共 $total 集'
        : '看到第 ${entry.episode} 集';
  }

  double _continueProgress(WatchEntry entry) {
    final total = entry.drama.episodes;
    final value = total > 0
        ? entry.episode / total
        : entry.duration > 0
        ? entry.position / entry.duration
        : 0.0;
    return value.clamp(0.0, 1.0);
  }

  Widget _sectionRail(CatalogCategory tab, double cardWidth, double inset) {
    final feed = _feeds[tab.id] ??= _explore.feedOf(tab);
    final items = feed.items.take(10).toList();
    if (items.isEmpty && feed.error.isNotEmpty) {
      return _CandyRailError(
        title: tab.name,
        inset: inset,
        message: feed.error,
        onRetry: () => unawaited(feed.reload(force: true)),
        onTitleTap: () => _openCategory(tab),
      );
    }
    if (items.isEmpty) {
      return _CandyRailLoading(
        title: tab.name,
        inset: inset,
        onTitleTap: () => _openCategory(tab),
      );
    }
    return _CandyRail(
      title: tab.name,
      inset: inset,
      width: cardWidth,
      items: [
        for (final drama in items)
          _RailEntry(drama: drama, onTap: () => _open(drama)),
      ],
      onTitleTap: () => _openCategory(tab),
    );
  }
}

class _RailEntry {
  const _RailEntry({
    required this.drama,
    required this.onTap,
    this.subtitle,
    this.progress,
  });
  final Drama drama;
  final VoidCallback onTap;
  final String? subtitle;
  final double? progress;
}

class _CandyHero extends StatelessWidget {
  const _CandyHero({
    required this.form,
    required this.items,
    required this.loading,
    required this.error,
    required this.onRetry,
    required this.pager,
    required this.index,
    required this.inset,
    required this.onPageChanged,
    required this.onUserDrag,
    required this.onOpen,
  });
  final FormFactor form;
  final List<Drama> items;
  final bool loading;
  final String error;
  final VoidCallback? onRetry;
  final PageController pager;
  final int index;
  final double inset;
  final ValueChanged<int> onPageChanged;
  final VoidCallback onUserDrag;
  final ValueChanged<Drama> onOpen;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final screenHeight = size.height;
    final wide = form != FormFactor.phone && size.width >= 840;
    final height = switch (form) {
      // 电视端推荐横幅全屏铺满，顶部导航浮在横幅上。
      FormFactor.television => screenHeight,
      _ when wide => (screenHeight * 0.5).clamp(340.0, 600.0),
      FormFactor.phone => (screenHeight * 0.62).clamp(460.0, 600.0),
      FormFactor.pad => screenHeight / 3,
      FormFactor.window => (screenHeight * 0.58).clamp(440.0, 640.0),
    };
    final palette = V3Colors.of(context);
    final card = items.isEmpty
        ? DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [palette.ambientWarm, palette.bgSecondary],
              ),
            ),
            child: loading
                ? Center(
                    child: CircularProgressIndicator(
                      color: palette.textSecondary,
                    ),
                  )
                : Center(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(28, 72, 28, 28),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            error.isEmpty
                                ? Icons.movie_filter_outlined
                                : Icons.cloud_off_rounded,
                            size: 44,
                            color: palette.textTertiary,
                          ),
                          const SizedBox(height: 16),
                          Text(
                            error.isEmpty ? '这里还没有剧' : '暂时无法加载',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w600,
                              color: palette.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            error.isEmpty ? '换一个分类看看' : error,
                            textAlign: TextAlign.center,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              height: 1.45,
                              color: palette.textSecondary.withValues(
                                alpha: 0.78,
                              ),
                            ),
                          ),
                          if (onRetry != null) ...[
                            const SizedBox(height: 20),
                            FilledButton(
                              onPressed: onRetry,
                              child: const Text('重试'),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
          )
        : ExcludeFocus(
            excluding: true,
            child: Stack(
              fit: StackFit.expand,
              children: [
                NotificationListener<ScrollStartNotification>(
                  onNotification: (notification) {
                    if (notification.dragDetails != null) onUserDrag();
                    return false;
                  },
                  child: PageView.builder(
                    controller: pager,
                    itemCount: items.length,
                    onPageChanged: onPageChanged,
                    itemBuilder: (context, i) => wide
                        ? _CandyHeroWide(
                            drama: items[i],
                            inset: inset,
                            height: height,
                            onTap: () => onOpen(items[i]),
                          )
                        : _CandyHeroPage(
                            drama: items[i],
                            inset: inset,
                            onTap: () => onOpen(items[i]),
                          ),
                  ),
                ),
                if (items.length > 1)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 13,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        for (var i = 0; i < items.length; i++)
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => pager.animateToPage(
                              i,
                              duration: V3.long,
                              curve: V3.ease,
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4.5,
                                vertical: 6,
                              ),
                              child: AnimatedContainer(
                                duration: V3.medium,
                                curve: V3.ease,
                                width: i == index ? 16 : 6,
                                height: 6,
                                decoration: BoxDecoration(
                                  color: i == index
                                      ? Colors.white
                                      : Colors.white.withValues(alpha: 0.38),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          );
    return SizedBox(height: height, child: card);
  }
}

class _CandyHeroPage extends StatelessWidget {
  const _CandyHeroPage({
    required this.drama,
    required this.inset,
    required this.onTap,
  });
  final Drama drama;
  final double inset;
  final VoidCallback onTap;

  String get _meta => [
    if (drama.category.isNotEmpty)
      drama.category
    else if (drama.tags.isNotEmpty)
      drama.tags.first,
    if (drama.score.isNotEmpty) '★ ${drama.score}',
    if (drama.episodes > 0) '共 ${drama.episodes} 集',
  ].join('  ·  ');

  @override
  Widget build(BuildContext context) {
    final palette = V3Colors.of(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        DramaCover(drama: drama, radius: 0, details: false, exploreBlur: true),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                const Color(0x5917120F),
                const Color(0x0017120F),
                const Color(0xA617120F),
                if (!palette.isDark) const Color(0xFF17120F),
                palette.bgPrimary,
              ],
              stops: palette.isDark
                  ? const [0, 0.34, 0.7, 1]
                  : const [0, 0.34, 0.72, 0.94, 1],
            ),
          ),
        ),
        Positioned.fill(
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: onTap,
              splashColor: Colors.transparent,
              highlightColor: Colors.white.withValues(alpha: 0.03),
            ),
          ),
        ),
        Positioned(
          left: 28,
          right: 28,
          bottom: 42,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                drama.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: drama.title.length > 22
                      ? 19
                      : drama.title.length > 16
                      ? 21
                      : drama.title.length > 11
                      ? 24
                      : 29,
                  height: 1.18,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.3,
                  color: Colors.white,
                  shadows: const [
                    Shadow(color: Color(0x99000000), blurRadius: 18),
                  ],
                ),
              ),
              if (_meta.isNotEmpty) ...[
                const SizedBox(height: 7),
                Text(
                  _meta,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.3,
                    color: Colors.white,
                    shadows: [Shadow(color: Color(0x80000000), blurRadius: 12)],
                  ),
                ),
              ],
              if (drama.description.isNotEmpty) ...[
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Text(
                    drama.description,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.45,
                      color: Colors.white.withValues(alpha: 0.92),
                      shadows: const [
                        Shadow(color: Color(0x80000000), blurRadius: 12),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// 宽屏（电视 / 桌面 / 横屏平板）Hero：模糊氛围底 + 左侧完整竖版海报 +
/// 右侧标题简介，海报不再被横向裁掉。
class _CandyHeroWide extends StatelessWidget {
  const _CandyHeroWide({
    required this.drama,
    required this.inset,
    required this.height,
    required this.onTap,
  });
  final Drama drama;
  final double inset;
  final double height;
  final VoidCallback onTap;

  String get _meta => [
    if (drama.category.isNotEmpty)
      drama.category
    else if (drama.tags.isNotEmpty)
      drama.tags.first,
    if (drama.score.isNotEmpty) '★ ${drama.score}',
    if (drama.episodes > 0) '共 ${drama.episodes} 集',
    if (drama.releaseStatus.isNotEmpty && drama.releaseStatus != 'unknown')
      drama.releaseLabel,
  ].join('  ·  ');

  @override
  Widget build(BuildContext context) {
    final palette = V3Colors.of(context);
    final width = MediaQuery.sizeOf(context).width;
    final posterHeight = math.max(180.0, height - 50);
    final base = width >= 1280 ? 40.0 : 32.0;
    final titleSize = drama.title.length > 22
        ? base - 10
        : drama.title.length > 16
        ? base - 6
        : base;
    return Stack(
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
        Positioned.fill(
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: onTap,
              splashColor: Colors.transparent,
              highlightColor: Colors.white.withValues(alpha: 0.03),
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(inset, 16, inset, 34),
          child: Row(
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(V3.radiusPoster),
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
                      radius: V3.radiusPoster,
                      details: false,
                      exploreBlur: true,
                    ),
                  ),
                ),
              ),
              SizedBox(width: width >= 1280 ? 40 : 28),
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
                    if (_meta.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Text(
                        _meta,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 0.3,
                          color: Color(0xE6FFFFFF),
                          shadows: [
                            Shadow(color: Color(0x80000000), blurRadius: 12),
                          ],
                        ),
                      ),
                    ],
                    if (drama.description.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 760),
                        child: Text(
                          drama.description,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14.5,
                            height: 1.5,
                            color: Colors.white.withValues(alpha: 0.88),
                            shadows: const [
                              Shadow(color: Color(0x80000000), blurRadius: 12),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _CandyCategoryRow extends StatelessWidget {
  const _CandyCategoryRow({
    required this.tabs,
    required this.inset,
    required this.onTap,
    required this.focusNodeFor,
    required this.onChipFocus,
  });
  final List<CatalogCategory> tabs;
  final double inset;
  final ValueChanged<CatalogCategory> onTap;
  final FocusNode Function(int index) focusNodeFor;
  final ValueChanged<int> onChipFocus;

  @override
  Widget build(BuildContext context) {
    final palette = V3Colors.of(context);
    return SizedBox(
      height: V3.chipRowHeight,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.only(right: inset),
        itemCount: tabs.length,
        separatorBuilder: (_, _) => const SizedBox(width: V3.chipGap),
        itemBuilder: (context, i) => V3Pressable(
          focusRadius: 999,
          focusNode: focusNodeFor(i),
          onFocusChanged: (focused) {
            if (focused) onChipFocus(i);
          },
          onTap: () => onTap(tabs[i]),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: palette.chipBackground,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: palette.chipBorder),
            ),
            child: Container(
              height: V3.chipHeight,
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: V3.chipPaddingH),
              child: Text(
                tabs[i].name,
                maxLines: 1,
                style: TextStyle(
                  fontSize: V3.fontChip,
                  fontWeight: FontWeight.w600,
                  color: palette.chipForeground,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CandyRail extends StatelessWidget {
  const _CandyRail({
    required this.title,
    required this.inset,
    required this.width,
    required this.items,
    required this.onTitleTap,
  });
  final String title;
  final double inset;
  final double width;
  final List<_RailEntry> items;
  final VoidCallback? onTitleTap;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _CandyRailHeader(title: title, inset: inset, onTitleTap: onTitleTap),
      const SizedBox(height: V3.railGap),
      SizedBox(
        height: width * 1.5 + 66,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.only(right: inset),
          itemCount: items.length,
          separatorBuilder: (_, _) => const SizedBox(width: V3.cardGap),
          itemBuilder: (context, i) => _CandyPosterCard(
            drama: items[i].drama,
            width: width,
            subtitle: items[i].subtitle,
            progress: items[i].progress,
            onTap: items[i].onTap,
          ),
        ),
      ),
    ],
  );
}

class _CandyRailHeader extends StatelessWidget {
  const _CandyRailHeader({
    required this.title,
    required this.inset,
    this.onTitleTap,
  });
  final String title;
  final double inset;
  final VoidCallback? onTitleTap;

  @override
  Widget build(BuildContext context) {
    final palette = V3Colors.of(context);
    final text = Text(
      title,
      style: TextStyle(
        fontSize: V3.fontRailTitle,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.3,
        color: palette.textPrimary,
      ),
    );
    return Padding(
      padding: EdgeInsets.only(right: inset),
      child: Row(
        children: [
          if (onTitleTap != null)
            V3Pressable(
              onTap: onTitleTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    text,
                    const SizedBox(width: 2),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 20,
                      color: palette.textTertiary,
                    ),
                  ],
                ),
              ),
            )
          else
            text,
        ],
      ),
    );
  }
}

class _CandyPosterCard extends StatelessWidget {
  const _CandyPosterCard({
    required this.drama,
    required this.width,
    required this.onTap,
    this.subtitle,
    this.progress,
  });
  final Drama drama;
  final double width;
  final VoidCallback onTap;
  final String? subtitle;
  final double? progress;

  String get _sub {
    if (subtitle case final subtitle?) return subtitle;
    final meta = [
      if (drama.category.isNotEmpty) drama.category,
      if (drama.episodes > 0) '共 ${drama.episodes} 集',
    ].join(' · ');
    return meta;
  }

  @override
  Widget build(BuildContext context) {
    final palette = V3Colors.of(context);
    return SizedBox(
      width: width,
      child: V3Pressable(
        onTap: onTap,
        focusRadius: V3.radiusPoster,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: width,
              height: width * 1.5,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  DramaCover(
                    drama: drama,
                    radius: V3.radiusPoster,
                    details: false,
                    exploreBlur: true,
                  ),
                  if (progress != null)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: ClipRRect(
                        borderRadius: const BorderRadius.vertical(
                          bottom: Radius.circular(V3.radiusPoster),
                        ),
                        child: LinearProgressIndicator(
                          value: progress,
                          minHeight: 3.5,
                          color: Colors.white,
                          backgroundColor: Colors.white.withValues(alpha: 0.24),
                        ),
                      ),
                    ),
                  if (drama.score.isNotEmpty)
                    Positioned(
                      right: 8,
                      bottom: 8,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: V3.circleButton,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: V3.glassCardBorder),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 3,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.star_rounded,
                                size: 12,
                                color: palette.rating,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                drama.score,
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: V3.coverCaptionGap),
            Text(
              drama.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: V3.fontCardTitle,
                fontWeight: FontWeight.w600,
                height: V3.cardTitleLineHeight,
                color: palette.textPrimary,
              ),
            ),
            if (_sub.isNotEmpty) ...[
              const SizedBox(height: V3.cardTitleSubGap),
              Text(
                _sub,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: V3.fontCardSub,
                  height: V3.cardSubLineHeight,
                  color: palette.textTertiary,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _CandyRailLoading extends StatelessWidget {
  const _CandyRailLoading({
    required this.title,
    required this.inset,
    required this.onTitleTap,
  });
  final String title;
  final double inset;
  final VoidCallback onTitleTap;

  @override
  Widget build(BuildContext context) {
    final palette = V3Colors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _CandyRailHeader(title: title, inset: inset, onTitleTap: onTitleTap),
        const SizedBox(height: 12),
        SizedBox(
          height: 20,
          child: Row(
            children: [
              SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: palette.textTertiary,
                ),
              ),
              const SizedBox(width: 10),
              Text(
                '正在加载$title…',
                style: TextStyle(fontSize: 13, color: palette.textTertiary),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _CandyRailError extends StatelessWidget {
  const _CandyRailError({
    required this.title,
    required this.inset,
    required this.message,
    required this.onRetry,
    required this.onTitleTap,
  });
  final String title;
  final double inset;
  final String message;
  final VoidCallback onRetry;
  final VoidCallback onTitleTap;

  @override
  Widget build(BuildContext context) {
    final palette = V3Colors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _CandyRailHeader(title: title, inset: inset, onTitleTap: onTitleTap),
        Padding(
          padding: EdgeInsets.only(right: inset, top: 10),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '$title加载失败：$message',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, color: palette.textTertiary),
                ),
              ),
              V3Pressable(
                focusRadius: 999,
                onTap: onRetry,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: palette.chipBackground,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: palette.chipBorder),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 7,
                    ),
                    child: Text(
                      '重试',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: palette.chipForeground,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 分类完整卡片列表：点击首页分类胶囊或横滑带标题进入。
class CandyCategoryPage extends StatefulWidget {
  const CandyCategoryPage({
    super.key,
    required this.explore,
    required this.store,
    required this.tab,
  });
  final ExploreFeed explore;
  final LocalStore store;
  final CatalogCategory tab;

  @override
  State<CandyCategoryPage> createState() => _CandyCategoryPageState();
}

class _CandyCategoryPageState extends State<CandyCategoryPage> {
  DramaFeed get _feed => widget.explore.feedOf(widget.tab);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final feed = _feed;
      if (feed.items.isEmpty && !feed.loading) {
        unawaited(feed.reload(force: true));
      }
    });
  }

  void _open(Drama drama) => openPage<void>(
    context,
    (_) => DetailPage(store: widget.store, drama: drama),
  );

  @override
  Widget build(BuildContext context) {
    final feed = _feed;
    final form = AppScope.formFactorOf(context);
    final inset = form == FormFactor.phone ? 16.0 : V3.pageInset(form);
    final palette = V3Colors.of(context);
    return Scaffold(
      backgroundColor: palette.bgPrimary,
      appBar: AppBar(
        backgroundColor: palette.bgPrimary,
        foregroundColor: palette.textPrimary,
        surfaceTintColor: Colors.transparent,
        title: Text(
          widget.tab.name,
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w700,
            color: palette.textPrimary,
          ),
        ),
      ),
      body: ListenableBuilder(
        listenable: feed,
        builder: (context, _) {
          final items = feed.items;
          if (items.isEmpty) {
            return Center(
              child: feed.loading
                  ? CircularProgressIndicator(color: palette.textTertiary)
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 12,
                      children: [
                        Text(
                          feed.error.isNotEmpty ? '暂时无法加载' : '这里还没有剧',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: palette.textPrimary,
                          ),
                        ),
                        if (feed.error.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 32),
                            child: Text(
                              feed.error,
                              textAlign: TextAlign.center,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13,
                                color: palette.textTertiary,
                              ),
                            ),
                          ),
                        OutlinedButton(
                          onPressed: () => unawaited(feed.reload(force: true)),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: palette.textPrimary,
                            side: BorderSide(color: palette.chipBorder),
                          ),
                          child: const Text('重试'),
                        ),
                      ],
                    ),
            );
          }
          return LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth - inset * 2;
              return AutoLoadMore(
                feed: feed,
                child: CustomScrollView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: [
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(inset, 12, inset, 0),
                      sliver: DramaSliverGrid(
                        width: width,
                        items: items,
                        heroScope: 'candy-drama',
                        onOpen: _open,
                      ),
                    ),
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(inset, 8, inset, 24),
                      sliver: SliverToBoxAdapter(child: FeedFooter(feed: feed)),
                    ),
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }
}
