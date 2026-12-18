import 'dart:async';

import 'package:flutter/material.dart';

import '../local_store.dart';

import '../ui/widgets/focus_ring.dart';
import '../ui/widgets/horizontal_scroll_bar.dart';
import '../ui/widgets/status_view.dart';
import 'live_models.dart';
import 'live_player_page.dart';
import 'live_repository.dart';
import 'live_sources.dart';
import 'live_store.dart';

/// 收藏分类的伪 ID：它不是真实分类，只在分类栏里代表「我的收藏」。
const _favouritesId = '__favourites';

/// 直播频道列表页。
///
/// 顶部是直播源与分类，下面是该分类的频道网格；点频道进入全屏播放。
/// 收藏与最近观看来自 [LiveStore]，按用户隔离保存。
class LivePage extends StatefulWidget {
  const LivePage({
    super.key,
    required this.repository,
    required this.store,
    this.owner,
    this.greenMode = false,
  });
  final LiveRepository repository;
  final LiveStore store;
  final LocalStore? owner;
  final bool greenMode;

  @override
  State<LivePage> createState() => _LivePageState();
}

class _LivePageState extends State<LivePage> {
  LiveSource? _source;
  List<LivePlatform> _platforms = const [];
  String _platform = '';
  List<LiveChannel> _channels = const [];
  List<LiveChannel> _lastGood = const [];
  String _lastGoodPlatform = '';
  bool _loading = true;
  bool _failed = false;
  String? _error;
  int _generation = 0;
  // 房间型源（斗鱼 / 哔哩哔哩 / 虎牙）按页返回，一页 30 个房间。
  int _page = 1;
  bool _hasMore = false;
  bool _loadingMore = false;
  String _searchQuery = '';
  List<LiveChannel> _searchResults = const [];
  bool _searching = false;
  String? _searchError;
  int _searchGeneration = 0;

  List<LiveSource> get _sources => LiveSource.visible(widget.greenMode);

  // 两条横向栏各自持有 controller：桌面端要靠它显示可拖动的滚动条。
  final _sourceScroll = ScrollController();
  final _platformScroll = ScrollController();

  @override
  void initState() {
    super.initState();
    widget.store.addListener(_storeChanged);
    final sources = _sources;
    if (sources.isNotEmpty) {
      _source = sources.first;
      unawaited(_loadPlatforms());
    } else {
      _loading = false;
    }
  }

  @override
  void dispose() {
    widget.store.removeListener(_storeChanged);
    _sourceScroll.dispose();
    _platformScroll.dispose();
    super.dispose();
  }

  void _storeChanged() {
    if (!mounted) return;
    // 只刷新收藏列表内容，不动当前分类，否则点收藏会跳回其它分类。
    if (_platform == _favouritesId) {
      setState(() => _channels = widget.store.favourites);
    } else {
      setState(() {});
    }
  }

  Future<void> _loadPlatforms({bool force = false}) async {
    final source = _source;
    if (source == null) return;
    final token = ++_generation;
    setState(() {
      _loading = true;
      _failed = false;
      _error = null;
      _channels = const [];
    });
    try {
      final platforms = await widget.repository.platforms(source, force: force);
      if (!mounted || token != _generation) return;
      setState(() {
        _platforms = platforms;
        _platform = platforms.isEmpty ? '' : platforms.first.id;
      });
      if (platforms.isEmpty) {
        setState(() => _loading = false);
        return;
      }
      await _loadChannels(platforms.first);
    } catch (error) {
      if (!mounted || token != _generation) return;
      setState(() {
        _loading = false;
        _failed = true;
        _error = '$error';
      });
    }
  }

  Future<void> _loadChannels(
    LivePlatform platform, {
    bool append = false,
  }) async {
    final source = _source;
    if (source == null) return;
    if (append && (!_hasMore || _loadingMore)) return;
    final token = _generation;
    final page = append ? _page + 1 : 1;
    setState(() {
      if (append) {
        _loadingMore = true;
      } else {
        _loading = true;
        _failed = false;
        _error = null;
        _platform = platform.id;
      }
    });
    try {
      final channels = await widget.repository.channels(
        source,
        platform,
        page: page,
      );
      if (!mounted || token != _generation) return;
      setState(() {
        _page = page;
        if (append) {
          final seen = {for (final item in _channels) item.key};
          _channels = [
            ..._channels,
            for (final item in channels)
              if (seen.add(item.key)) item,
          ];
          _loadingMore = false;
        } else {
          _channels = channels;
          _lastGood = channels;
          _lastGoodPlatform = platform.id;
          _loading = false;
        }
        // 不足一页说明后面没有了；房间型源没有总数接口，只能用页长判断。
        _hasMore = source.paginated && channels.length >= 24;
      });
    } catch (error) {
      if (!mounted || token != _generation) return;
      setState(() {
        if (append) {
          _loadingMore = false;
          _hasMore = false;
        } else {
          _loading = false;
          // 同一分类重新加载失败时保留上一次的内容，避免闪回空态。
          _channels = _lastGoodPlatform == platform.id ? _lastGood : const [];
          _failed = _channels.isEmpty;
          _error = '$error';
        }
      });
    }
  }

  void _selectSource(LiveSource source) {
    if (source.id == _source?.id) return;
    widget.repository.clear();
    setState(() {
      _source = source;
      _platforms = const [];
      _platform = '';
      _channels = const [];
      _lastGood = const [];
      _lastGoodPlatform = '';
      _page = 1;
      _hasMore = false;
      _loadingMore = false;
      _clearSearchState();
    });
    unawaited(_loadPlatforms());
  }

  void _selectPlatform(String id) {
    if (id == _platform) return;
    if (_searchQuery.isNotEmpty) _clearSearch();
    if (id == _favouritesId) {
      ++_generation;
      setState(() {
        _platform = _favouritesId;
        _channels = widget.store.favourites;
        _loading = false;
        _failed = false;
        _error = null;
        _hasMore = false;
        _loadingMore = false;
      });
      return;
    }
    final platform = _platforms.where((item) => item.id == id).firstOrNull;
    if (platform == null) return;
    unawaited(_loadChannels(platform));
  }

  Future<void> _open(int index) async {
    await _openChannel(_channels[index], _channels);
  }

  Future<void> _openChannel(
    LiveChannel channel,
    List<LiveChannel> channels,
  ) async {
    final source = _source;
    if (source == null) return;
    await widget.store.remember(channel);
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => LivePlayerPage(
          repository: widget.repository,
          store: widget.store,
          owner: widget.owner,
          source: source,
          channels: channels,
          index: channels.indexOf(channel),
        ),
      ),
    );
  }

  void _clearSearchState() {
    _searchGeneration++;
    _searchQuery = '';
    _searchResults = const [];
    _searching = false;
    _searchError = null;
  }

  void _clearSearch() {
    if (_searchQuery.isEmpty && !_searching) return;
    setState(_clearSearchState);
  }

  Future<void> _openSearch() async {
    if (_source == null) return;
    final query = await showDialog<String>(
      context: context,
      builder: (_) => _LiveSearchDialog(initial: _searchQuery),
    );
    if (!mounted || query == null) return;
    final text = query.trim();
    if (text.isEmpty) {
      _clearSearch();
      return;
    }
    await _runSearch(text);
  }

  Future<void> _runSearch(String query) async {
    final source = _source;
    if (source == null) return;
    final token = ++_searchGeneration;
    setState(() {
      _searchQuery = query;
      _searchResults = const [];
      _searching = true;
      _searchError = null;
    });
    try {
      final results = await widget.repository.search(source, query);
      if (!mounted || token != _searchGeneration) return;
      setState(() {
        _searchResults = results;
        _searching = false;
      });
    } catch (error) {
      if (!mounted || token != _searchGeneration) return;
      setState(() {
        _searching = false;
        _searchError = '$error';
      });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('直播'),
      actions: [
        IconButton(
          tooltip: '搜索直播',
          onPressed: _source == null ? null : () => unawaited(_openSearch()),
          icon: const Icon(Icons.search_rounded),
        ),
        IconButton(
          tooltip: '刷新',
          onPressed: _loading
              ? null
              : () => unawaited(_loadPlatforms(force: true)),
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
    ),
    body: _body(context),
  );

  Widget _body(BuildContext context) {
    final sources = _sources;
    if (sources.isEmpty) {
      return const StatusView(
        title: '暂无可用的直播源',
        message: '当前分级模式屏蔽了全部直播源，关闭后即可观看。',
        icon: Icons.live_tv_outlined,
      );
    }
    if (_failed) {
      return StatusView(
        title: '直播源暂时不可用',
        message: _error,
        icon: Icons.cloud_off_rounded,
        action: '重试',
        onAction: () => unawaited(_loadPlatforms(force: true)),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (sources.length > 1) _sourceBar(sources),
        _platformBar(),
        if (_searchQuery.isNotEmpty) _searchBanner(),
        const Divider(height: 1),
        Expanded(child: _channelBody(context)),
      ],
    );
  }

  Widget _sourceBar(List<LiveSource> sources) => SizedBox(
    height: 56,
    child: HorizontalScrollBar(
      controller: _sourceScroll,
      child: ListView.separated(
        controller: _sourceScroll,
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        itemCount: sources.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final source = sources[index];
          return _Chip(
            label: source.name,
            selected: source.id == _source?.id,
            onTap: () => _selectSource(source),
          );
        },
      ),
    ),
  );

  Widget _platformBar() => SizedBox(
    height: 52,
    child: HorizontalScrollBar(
      controller: _platformScroll,
      child: ListView.separated(
        controller: _platformScroll,
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        itemCount: _platforms.length + 1,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          if (index == 0) {
            return _Chip(
              label: '收藏 ${widget.store.favourites.length}',
              selected: _platform == _favouritesId,
              onTap: () => _selectPlatform(_favouritesId),
            );
          }
          final platform = _platforms[index - 1];
          return _Chip(
            label: platform.name,
            badge: platform.count > 0 ? '${platform.count}' : null,
            selected: platform.id == _platform,
            onTap: () => _selectPlatform(platform.id),
          );
        },
      ),
    ),
  );

  Widget _searchBanner() {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 14, 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              _searching
                  ? '正在搜索「$_searchQuery」…'
                  : '搜索「$_searchQuery」：${_searchResults.length} 个结果',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
            ),
          ),
          TextButton.icon(
            onPressed: _clearSearch,
            icon: const Icon(Icons.close_rounded, size: 18),
            label: const Text('清除'),
          ),
        ],
      ),
    );
  }

  Widget _channelBody(BuildContext context) {
    if (_searchQuery.isNotEmpty) return _searchBody(context);
    if (_loading && _channels.isEmpty) {
      return const StatusView.loading(title: '正在加载频道');
    }
    if (_channels.isEmpty) {
      final favourite = _platform == _favouritesId;
      return StatusView(
        title: favourite ? '还没有收藏频道' : '该分类暂时没有频道',
        message: favourite ? '在播放页点收藏，之后可以在这里快速找到。' : '换个分类或稍后重试。',
        icon: favourite ? Icons.star_border_rounded : Icons.tv_off_rounded,
      );
    }
    return _channelGrid(_channels);
  }

  Widget _searchBody(BuildContext context) {
    if (_searching) {
      return const StatusView.loading(title: '正在搜索直播房间');
    }
    if (_searchError case final error?) {
      return StatusView(
        title: '搜索失败',
        message: error,
        icon: Icons.search_off_rounded,
        action: '重试',
        onAction: () => unawaited(_runSearch(_searchQuery)),
      );
    }
    if (_searchResults.isEmpty) {
      return StatusView(
        title: '没有找到相关直播',
        message: '换个房间标题、主播名或房间号试试。',
        icon: Icons.search_rounded,
      );
    }
    return _channelGrid(_searchResults);
  }

  Widget _channelGrid(List<LiveChannel> channels) {
    final isSearch = _searchQuery.isNotEmpty;
    final more = !isSearch && _hasMore;
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 220,
        mainAxisExtent: 64,
        crossAxisSpacing: 10,
        mainAxisSpacing: 10,
      ),
      itemCount: channels.length + (more ? 1 : 0),
      itemBuilder: (context, index) {
        if (index >= channels.length) {
          final platform = _platforms
              .where((item) => item.id == _platform)
              .firstOrNull;
          return _MoreTile(
            loading: _loadingMore,
            onTap: platform == null
                ? null
                : () => unawaited(_loadChannels(platform, append: true)),
          );
        }
        final channel = channels[index];
        return _ChannelTile(
          channel: channel,
          onTap: () => unawaited(
            isSearch ? _openChannel(channel, channels) : _open(index),
          ),
        );
      },
    );
  }
}

class _MoreTile extends StatelessWidget {
  const _MoreTile({required this.loading, required this.onTap});

  final bool loading;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return FocusRing(
      radius: 16,
      child: Material(
        color: colors.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: loading ? null : onTap,
          child: Center(
            child: loading
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 6,
                    children: [
                      Icon(
                        Icons.expand_more_rounded,
                        size: 20,
                        color: colors.onSurfaceVariant,
                      ),
                      Text(
                        '加载更多',
                        style: TextStyle(
                          fontSize: 13,
                          color: colors.onSurfaceVariant,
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

class _Chip extends StatelessWidget {
  const _Chip({
    required this.label,
    required this.selected,
    required this.onTap,
    this.badge,
  });
  final String label;
  final String? badge;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return FocusRing(
      radius: 999,
      child: Material(
        color: selected ? colors.primary : colors.surfaceContainerHigh,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 6,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    color: selected ? colors.onPrimary : colors.onSurface,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
                if (badge case final badge?)
                  Text(
                    badge,
                    style: TextStyle(
                      fontSize: 12,
                      color: (selected ? colors.onPrimary : colors.onSurface)
                          .withValues(alpha: .7),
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

class _ChannelTile extends StatelessWidget {
  const _ChannelTile({required this.channel, required this.onTap});
  final LiveChannel channel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    // 房间型直播源把「主播 · 房间标题 · 热度」放在 subtitle 里。
    final secondary = channel.number.isNotEmpty
        ? channel.number
        : channel.subtitle;
    return FocusRing(
      radius: 16,
      child: Material(
        color: colors.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        channel.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      if (secondary.isNotEmpty)
                        Text(
                          secondary,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
                Icon(
                  Icons.play_circle_outline_rounded,
                  color: colors.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _LiveSearchDialog extends StatefulWidget {
  const _LiveSearchDialog({required this.initial});
  final String initial;

  @override
  State<_LiveSearchDialog> createState() => _LiveSearchDialogState();
}

class _LiveSearchDialogState extends State<_LiveSearchDialog> {
  late final _controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    Navigator.pop(context, _controller.text.trim());
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('搜索直播'),
    content: SizedBox(
      width: 440,
      child: TextField(
        controller: _controller,
        autofocus: true,
        textInputAction: TextInputAction.search,
        decoration: const InputDecoration(
          labelText: '房间标题、主播名或房间号',
          hintText: '例如：英雄联盟、某主播、123456',
          border: OutlineInputBorder(),
        ),
        onSubmitted: (_) => _submit(),
      ),
    ),
    actions: [
      if (widget.initial.isNotEmpty)
        FocusRing(
          radius: 20,
          child: TextButton(
            onPressed: () => Navigator.pop(context, ''),
            child: const Text('清除'),
          ),
        ),
      FocusRing(
        radius: 20,
        child: TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
      ),
      FocusRing(
        radius: 20,
        child: FilledButton(onPressed: _submit, child: const Text('搜索')),
      ),
    ],
  );
}

/// 全局共享的直播仓库：复用同一个 HttpClient 与频道缓存，避免每次进入直播页
/// 都新建连接池；进程退出时随应用一起释放。
LiveRepository? _shared;

LiveRepository sharedLiveRepository() => _shared ??= LiveRepository();

/// 按当前用户取直播收藏/最近观看存储；切换用户时重建，避免串号。
LiveStore? _liveStore;
String _liveStoreProfile = '';

LiveStore liveStoreFor(LocalStore owner) {
  if (_liveStore == null || _liveStoreProfile != owner.profile.id) {
    _liveStore?.dispose();
    _liveStore = LiveStore(owner.preferences, owner.profile.id)..load();
    _liveStoreProfile = owner.profile.id;
  }
  return _liveStore!;
}

/// 打开直播页（首页与我的页的入口都走这里）。
Future<void> openLive(
  BuildContext context, {
  required LocalStore store,
  bool greenMode = false,
}) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => LivePage(
      repository: sharedLiveRepository(),
      store: liveStoreFor(store),
      owner: store,
      greenMode: greenMode,
    ),
  ),
);
