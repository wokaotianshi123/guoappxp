import 'dart:async';

import 'package:flutter/material.dart';

import '../../core_bridge.dart';
import '../../music/music_catalog.dart';
import '../../music/music_models.dart';
import '../../music/music_player.dart';
import '../../music/music_store.dart';
import '../widgets/status_view.dart';
import 'music_actions.dart';
import 'music_download_ui.dart';
import 'music_player_page.dart';
import 'music_widgets.dart';

/// 听歌 › 歌单：浏览各平台推荐的内置在线歌单。
class MusicDiscoverTab extends StatefulWidget {
  const MusicDiscoverTab({
    super.key,
    required this.repository,
    required this.store,
  });

  final AppRepository repository;
  final MusicStore store;

  @override
  State<MusicDiscoverTab> createState() => _MusicDiscoverTabState();
}

class _MusicDiscoverTabState extends State<MusicDiscoverTab>
    with AutomaticKeepAliveClientMixin {
  final _service = MusicCatalogService();
  MusicPlatform _platform = MusicPlatform.kw;
  late String _sort;
  List<MusicCollectionInfo> _items = const [];
  final _itemKeys = <String>{};
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = true;
  String? _error;
  int _page = 1;
  int _generation = 0;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _sort = _service.defaultSort(_platform);
    unawaited(_reload());
  }

  @override
  void dispose() {
    _service.dispose();
    super.dispose();
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _reload() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
      _items = const [];
      _itemKeys.clear();
      _page = 1;
      _hasMore = true;
      _loadingMore = false;
    });
    try {
      final items = await _service.playlists(_platform, sort: _sort, page: 1);
      if (!mounted || generation != _generation) return;
      setState(() {
        _items = items;
        _itemKeys.addAll(items.map((item) => item.key));
        _hasMore = items.isNotEmpty;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _error = '$error';
        _loading = false;
      });
    }
  }

  Future<void> _loadMore() async {
    if (_loading || _loadingMore || !_hasMore) return;
    final generation = _generation;
    setState(() => _loadingMore = true);
    try {
      final next = await _service.playlists(
        _platform,
        sort: _sort,
        page: _page + 1,
      );
      if (!mounted || generation != _generation) return;
      final fresh = [
        for (final item in next)
          if (_itemKeys.add(item.key)) item,
      ];
      setState(() {
        _page += 1;
        _items = [..._items, ...fresh];
        // 有些平台的“推荐”接口会忽略页码，返回同样的第一页。没有新条目时
        // 直接收口，避免用户点「加载更多」后无限循环。
        _hasMore = fresh.isNotEmpty;
        _loadingMore = false;
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() => _loadingMore = false);
      _toast('加载更多失败：$error');
    }
  }

  void _selectPlatform(MusicPlatform platform) {
    if (platform == _platform) return;
    setState(() {
      _platform = platform;
      _sort = _service.defaultSort(platform);
    });
    unawaited(_reload());
  }

  void _selectSort(String sort) {
    if (sort == _sort) return;
    setState(() => _sort = sort);
    unawaited(_reload());
  }

  void _open(MusicCollectionInfo collection) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MusicCollectionPage(
          collection: collection,
          repository: widget.repository,
          store: widget.store,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final sorts = _service.sortsFor(_platform);
    return Column(
      children: [
        _PlatformSelector(
          selected: _platform,
          enabled: true,
          onSelected: _selectPlatform,
        ),
        if (sorts.length > 1)
          _ChipRow(
            children: [
              for (final sort in sorts)
                ChoiceChip(
                  label: Text(sort.label),
                  selected: sort.id == _sort,
                  onSelected: (_) => _selectSort(sort.id),
                ),
            ],
          ),
        const SizedBox(height: 2),
        Expanded(child: _buildContent()),
      ],
    );
  }

  Widget _buildContent() {
    if (_loading && _items.isEmpty) {
      return const StatusView.loading(title: '正在载入歌单');
    }
    if (_error != null && _items.isEmpty) {
      return StatusView(
        title: '歌单加载失败',
        message: _error,
        icon: Icons.cloud_off_rounded,
        action: '重试',
        onAction: () => unawaited(_reload()),
      );
    }
    if (_items.isEmpty) {
      return const StatusView(
        title: '没有歌单',
        message: '换一个平台或排序再试试。',
        icon: Icons.queue_music_rounded,
      );
    }
    return RefreshIndicator(
      onRefresh: _reload,
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 28),
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: _items.length + 1,
        itemBuilder: (context, index) {
          if (index < _items.length) {
            final item = _items[index];
            return MusicCollectionTile(
              collection: item,
              onTap: () => _open(item),
            );
          }
          return _LoadMoreFooter(
            loading: _loadingMore,
            hasMore: _hasMore,
            onMore: () => unawaited(_loadMore()),
          );
        },
      ),
    );
  }
}

/// 听歌 › 排行：浏览并载入各平台内置排行榜。
class MusicRankTab extends StatefulWidget {
  const MusicRankTab({
    super.key,
    required this.repository,
    required this.store,
  });

  final AppRepository repository;
  final MusicStore store;

  @override
  State<MusicRankTab> createState() => _MusicRankTabState();
}

class _MusicRankTabState extends State<MusicRankTab>
    with AutomaticKeepAliveClientMixin {
  final _service = MusicCatalogService();
  MusicPlatform _platform = MusicPlatform.kw;
  List<MusicCollectionInfo> _items = const [];
  bool _loading = true;
  String? _error;
  int _generation = 0;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
  }

  @override
  void dispose() {
    _service.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final items = await _service.boards(_platform);
      if (!mounted || generation != _generation) return;
      setState(() {
        _items = items;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _error = '$error';
        _loading = false;
      });
    }
  }

  void _selectPlatform(MusicPlatform platform) {
    if (platform == _platform) return;
    setState(() {
      _platform = platform;
      _items = const [];
    });
    unawaited(_reload());
  }

  void _open(MusicCollectionInfo collection) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MusicCollectionPage(
          collection: collection,
          repository: widget.repository,
          store: widget.store,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Column(
      children: [
        _PlatformSelector(
          selected: _platform,
          enabled: true,
          onSelected: _selectPlatform,
        ),
        const SizedBox(height: 4),
        Expanded(child: _buildContent()),
      ],
    );
  }

  Widget _buildContent() {
    if (_loading) {
      return const StatusView.loading(title: '正在载入排行榜');
    }
    if (_error != null) {
      return StatusView(
        title: '排行榜加载失败',
        message: _error,
        icon: Icons.cloud_off_rounded,
        action: '重试',
        onAction: () => unawaited(_reload()),
      );
    }
    if (_items.isEmpty) {
      return const StatusView(
        title: '没有排行榜',
        message: '换一个平台再试试。',
        icon: Icons.leaderboard_rounded,
      );
    }
    return RefreshIndicator(
      onRefresh: _reload,
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: _items.length,
        itemBuilder: (context, index) {
          final item = _items[index];
          return MusicCollectionTile(
            collection: item,
            onTap: () => _open(item),
          );
        },
      ),
    );
  }
}

class _PlatformSelector extends StatelessWidget {
  const _PlatformSelector({
    required this.selected,
    required this.enabled,
    required this.onSelected,
  });

  final MusicPlatform selected;
  final bool enabled;
  final ValueChanged<MusicPlatform> onSelected;

  @override
  Widget build(BuildContext context) => _ChipRow(
    children: [
      for (final platform in MusicPlatform.onlineValues)
        ChoiceChip(
          label: Text(platform.label),
          selected: platform == selected,
          onSelected: enabled ? (_) => onSelected(platform) : null,
        ),
    ],
  );
}

class _ChipRow extends StatelessWidget {
  const _ChipRow({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 2),
    child: Row(
      children: [
        for (final child in children)
          Padding(padding: const EdgeInsets.only(right: 8), child: child),
      ],
    ),
  );
}

class _LoadMoreFooter extends StatelessWidget {
  const _LoadMoreFooter({
    required this.loading,
    required this.hasMore,
    required this.onMore,
  });

  final bool loading;
  final bool hasMore;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 20),
        child: Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (!hasMore) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 20),
        child: Center(
          child: Text(
            '没有更多了',
            style: TextStyle(
              fontSize: 12,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Center(
        child: OutlinedButton.icon(
          onPressed: onMore,
          icon: const Icon(Icons.expand_more_rounded),
          label: const Text('加载更多'),
        ),
      ),
    );
  }
}

/// 内置歌单 / 排行榜的歌曲列表页。
class MusicCollectionPage extends StatefulWidget {
  const MusicCollectionPage({
    super.key,
    required this.collection,
    required this.repository,
    required this.store,
  });

  final MusicCollectionInfo collection;
  final AppRepository repository;
  final MusicStore store;

  @override
  State<MusicCollectionPage> createState() => _MusicCollectionPageState();
}

class _MusicCollectionPageState extends State<MusicCollectionPage> {
  final _service = MusicCatalogService();
  List<MusicSong> _songs = const [];
  bool _loading = true;
  String? _error;
  String? _startingId;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _service.dispose();
    super.dispose();
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final songs = await _service.collectionSongs(widget.collection);
      if (!mounted) return;
      setState(() {
        _songs = songs;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _loading = false;
      });
    }
  }

  Future<void> _play(MusicSong song, List<MusicSong> queue) async {
    if (_startingId != null || queue.isEmpty) return;
    setState(() => _startingId = song.id);
    try {
      final session = MusicPlayerSession.instance;
      await session.start(
        repository: widget.repository,
        store: widget.store,
        song: song,
        queue: queue,
      );
      if (!mounted) return;
      if (session.error != null) {
        _toast('播放失败：${session.error}');
        return;
      }
      await Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => const MusicPlayerPage()));
    } catch (error) {
      if (mounted) _toast('播放失败：$error');
    } finally {
      if (mounted) setState(() => _startingId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.collection.name),
        actions: [
          IconButton(
            tooltip: '批量下载',
            onPressed: _songs.isEmpty
                ? null
                : () => openMusicDownloadPicker(
                    context,
                    repository: widget.repository,
                    store: widget.store,
                    songs: _songs,
                  ),
            icon: const Icon(Icons.download_for_offline_outlined),
          ),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading && _songs.isEmpty) {
      return Column(
        children: [
          _header(),
          const Expanded(child: StatusView.loading(title: '正在载入歌曲')),
        ],
      );
    }
    if (_error != null && _songs.isEmpty) {
      return Column(
        children: [
          _header(),
          Expanded(
            child: StatusView(
              title: '歌曲加载失败',
              message: _error,
              icon: Icons.cloud_off_rounded,
              action: '重试',
              onAction: () => unawaited(_load()),
            ),
          ),
        ],
      );
    }
    if (_songs.isEmpty) {
      return Column(
        children: [
          _header(),
          const Expanded(
            child: StatusView(
              title: '歌单是空的',
              message: '这个歌单暂时没有可播放的歌曲。',
              icon: Icons.queue_music_rounded,
            ),
          ),
        ],
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 28),
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: _songs.length + 1,
        itemBuilder: (context, index) {
          if (index == 0) return _header();
          final song = _songs[index - 1];
          return MusicSongListTile(
            song: song,
            busy: _startingId == song.id,
            onTap: () => unawaited(_play(song, _songs)),
            onAdd: () =>
                unawaited(showAddToMusicPlaylist(context, widget.store, song)),
          );
        },
      ),
    );
  }

  Widget _header() {
    final collection = widget.collection;
    final colors = Theme.of(context).colorScheme;
    final meta = <String>[
      MusicPlatform.byId(collection.source.id)?.label ??
          collection.source.label,
      if ((collection.trackCount > 0 ? collection.trackCount : _songs.length) >
          0)
        '${collection.trackCount > 0 ? collection.trackCount : _songs.length} 首',
      if (collection.playCount.isNotEmpty) collection.playCount,
      if (collection.updateFrequency.isNotEmpty) collection.updateFrequency,
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 14, 0, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              MusicArtwork(url: collection.cover, size: 108, radius: 14),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      collection.name,
                      style: Theme.of(context).textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    if (collection.author.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        collection.author,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (meta.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        meta,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          if (collection.description.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              collection.description,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                height: 1.5,
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _songs.isNotEmpty && _startingId == null
                      ? () => unawaited(_play(_songs.first, _songs))
                      : null,
                  icon: const Icon(Icons.play_arrow_rounded),
                  label: const Text('播放全部'),
                ),
              ),
              const SizedBox(width: 10),
              OutlinedButton.icon(
                onPressed: _loading ? null : () => unawaited(_load()),
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('刷新'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
