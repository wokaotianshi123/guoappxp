import 'dart:async';

import 'core_bridge.dart';
import 'models.dart';
import 'ranking_models.dart';

String categoryName(String name) {
  final compact = name.trim().replaceAll(RegExp(r'\s+'), '');
  return switch (compact) {
    'AI成人短剧' || 'AI短剧' => 'AI 短剧',
    'AI成人漫剧' || 'AI漫剧' => 'AI 漫剧',
    'AI换脸' => 'AI 换脸',
    'AI魔改' => 'AI 魔改',
    'AI剧' => 'AI 剧',
    '' => '未分类',
    _ => name.trim(),
  };
}

class SourceCatalog {
  SourceCatalog(this.repository, this.source, {this.onBoardsChanged});
  final AppRepository repository;
  final SourceSite source;

  /// 榜单异步到达时通知界面刷新页签（脚本源的榜单可能要等运行时装载）。
  final void Function()? onBoardsChanged;
  List<CatalogCategory> _remote = const [];
  List<RankingBoard> _boards = const [];
  Future<void>? _boardsLoading;
  int _boardsGeneration = 0;

  static const recommendGenre = 'find_drama';

  bool get recommends => source.recommends;

  List<RankingBoard> get boards => _boards;

  /// 分类条严格等于站源声明的分类（外加预置的「全部」）。
  ///
  /// 以前这里会从已缓存剧集里反推出 `local:xxx` 分类追加进去，导致模块 / JS /
  /// XBPQ 三种源都会冒出与站源设置不符的多余分类（如「成长」「都市」「未分类」），
  /// 而且用户浏览得越多、tab 越多。分类只认 `Categories` / `home.class` /
  /// `type_name` 给出的结果；缓存剧集只用于显示，不再参与分类生成。
  ///
  /// 站源自己也声明了「全部」（官方源的 `app:discover:all`）时去重掉：预置的
  /// 空 id 分类对任何站源都是「全部」，留着站源那条只会让分类条出现两个同名 tab。
  List<CatalogCategory> get categories {
    final names = <String>{CatalogCategory.all.name};
    final remote = <CatalogCategory>[];
    for (final category in _remote) {
      if (category.id.isEmpty) continue;
      final name = categoryName(category.name);
      if (!names.add(name)) continue;
      remote.add(CatalogCategory(category.id, name));
    }
    return [CatalogCategory.all, ...remote];
  }

  Future<void> loadCategories({bool force = false}) async {
    // 榜单与分类互不依赖：脚本源首次装载慢时，榜单拿不到不该把分类条一起
    // 拖住（以前先 await 榜单，Android 上超时会让页签迟迟只剩「全部」）。
    _boardsLoading ??= _loadBoards();
    _remote = await repository.categories(source.id, force: force);
  }

  Future<void> _loadBoards() async {
    final generation = ++_boardsGeneration;
    try {
      final rows = [
        for (final board in await repository.rankingBoards())
          if (board.source == source.id) board,
      ];
      _boards = rows;
      onBoardsChanged?.call();
    } catch (_) {
    } finally {
      if (generation == _boardsGeneration) _boardsLoading = null;
    }
  }

  Future<RankingPage> ranking(
    RankingBoard board, {
    int page = 1,
    bool force = false,
  }) => repository.rankings(board, page: page, force: force);

  Future<CatalogPage> cached(CatalogCategory category) =>
      repository.cached(source.id, category: category.id);

  Future<CatalogPage> fetch(
    CatalogCategory category, {
    int page = 1,
    String lane = '',
    bool force = false,
  }) => repository.catalog(
    source.id,
    category: category.id,
    page: page,
    lane: lane,
    force: force,
  );

  Future<CatalogPage> recommendations({
    int page = 1,
    bool more = false,
    bool force = false,
  }) => repository.recommendations(
    source.id,
    recommendGenre,
    page: page,
    more: more,
    force: force,
  );

  Future<CatalogPage> search(
    String query, {
    int page = 1,
    String category = '',
  }) async {
    final result = await repository.catalog(
      source.id,
      query: query,
      category: category,
      page: page,
    );
    return CatalogPage(
      result.items,
      hasMore: source.pagedSearch && result.hasMore,
      warning: result.warning,
      page: result.page,
      fresh: result.fresh,
    );
  }
}
