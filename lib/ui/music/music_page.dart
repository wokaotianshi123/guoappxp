import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../music/music_local_files.dart';
import '../../music/music_models.dart';
import '../../music/music_player.dart';
import '../../music/music_search.dart';
import '../../music/music_store.dart';
import '../app_scope.dart';
import '../widgets/focus_ring.dart';
import '../widgets/status_view.dart';
import 'music_actions.dart';
import 'music_catalog_page.dart';
import 'music_download_ui.dart';
import 'music_files_page.dart';
import 'music_player_page.dart';
import 'music_sources_page.dart';
import 'music_widgets.dart';

/// 我的 › 听歌。搜索、平台歌单、排行榜、本地歌单与最近播放入口；播放本身由
/// 全局 [MusicPlayerSession] 托管，离开此页不会停歌。
class MusicPage extends StatelessWidget {
  const MusicPage({super.key, required this.store});
  final LocalStore store;

  @override
  Widget build(BuildContext context) {
    final repository = AppScope.of(context).repository;
    final musicStore = musicStoreFor(store);
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('听歌'),
          actions: [
            IconButton(
              tooltip: '音源',
              icon: const Icon(Icons.library_music_outlined),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => MusicSourcesPage(store: store),
                ),
              ),
            ),
          ],
          bottom: const TabBar(
            tabs: [
              Tab(text: '搜索'),
              Tab(text: '歌单'),
              Tab(text: '排行'),
              Tab(text: '我的'),
            ],
          ),
        ),
        body: TabBarView(
          children: [
            _MusicSearchTab(repository: repository, store: musicStore),
            MusicDiscoverTab(repository: repository, store: musicStore),
            MusicRankTab(repository: repository, store: musicStore),
            _MusicPlaylistsTab(
              repository: repository,
              store: musicStore,
              localStore: store,
            ),
          ],
        ),
        bottomNavigationBar: const _MusicMiniBar(),
      ),
    );
  }
}

enum _MusicSearchKind { song, playlist }

class _MusicSearchTab extends StatefulWidget {
  const _MusicSearchTab({required this.repository, required this.store});
  final AppRepository repository;
  final MusicStore store;

  @override
  State<_MusicSearchTab> createState() => _MusicSearchTabState();
}

class _MusicSearchTabState extends State<_MusicSearchTab>
    with AutomaticKeepAliveClientMixin {
  final _controller = TextEditingController();
  final _service = MusicSearchService();
  MusicPlatform? _platform;
  _MusicSearchKind _kind = _MusicSearchKind.song;
  List<MusicSong> _songs = const [];
  List<MusicCollectionInfo> _playlists = const [];
  List<String> _hotSearches = const [];
  bool _loading = false;
  bool _searched = false;
  String? _error;
  String? _playingId;
  int _serial = 0;
  int _hotSerial = 0;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    unawaited(_loadHotSearches());
  }

  @override
  void dispose() {
    _controller.dispose();
    _service.dispose();
    super.dispose();
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _loadHotSearches() async {
    final serial = ++_hotSerial;
    final platform = _platform ?? MusicPlatform.kw;
    final words = await _service.hotSearches(platform);
    if (!mounted ||
        serial != _hotSerial ||
        platform != (_platform ?? MusicPlatform.kw)) {
      return;
    }
    setState(() => _hotSearches = words);
  }

  void _useHotSearch(String word) {
    _controller.text = word;
    _controller.selection = TextSelection.collapsed(offset: word.length);
    unawaited(_search());
  }

  Future<void> _search() async {
    final query = _controller.text.trim();
    if (query.isEmpty) {
      _serial++;
      setState(() {
        _songs = const [];
        _playlists = const [];
        _searched = false;
        _error = null;
        _loading = false;
      });
      return;
    }
    final serial = ++_serial;
    final platform = _platform;
    final kind = _kind;
    setState(() {
      _searched = true;
      _loading = true;
      _error = null;
      _songs = const [];
      _playlists = const [];
    });
    try {
      if (kind == _MusicSearchKind.song) {
        final songs = platform == null
            ? await _service.searchAll(query)
            : await _service.search(platform, query);
        if (!mounted || serial != _serial) return;
        setState(() {
          _songs = songs;
          _loading = false;
        });
      } else {
        final playlists = platform == null
            ? await _service.searchPlaylistsAll(query)
            : await _service.searchPlaylists(platform, query);
        if (!mounted || serial != _serial) return;
        setState(() {
          _playlists = playlists;
          _loading = false;
        });
      }
    } catch (error) {
      if (!mounted || serial != _serial) return;
      setState(() {
        _error = '$error';
        _loading = false;
      });
    }
  }

  void _selectPlatform(MusicPlatform? platform) {
    if (platform == _platform) return;
    setState(() {
      _platform = platform;
      _hotSearches = const [];
    });
    unawaited(_loadHotSearches());
    if (_controller.text.trim().isNotEmpty) unawaited(_search());
  }

  void _selectKind(_MusicSearchKind kind) {
    if (kind == _kind) return;
    _serial++;
    setState(() {
      _kind = kind;
      _songs = const [];
      _playlists = const [];
      _searched = false;
      _error = null;
      _loading = false;
    });
    if (_controller.text.trim().isNotEmpty) unawaited(_search());
  }

  Future<void> _play(MusicSong song) async {
    if (_playingId != null) return;
    setState(() => _playingId = song.id);
    final session = MusicPlayerSession.instance;
    try {
      await session.start(
        repository: widget.repository,
        store: widget.store,
        song: song,
        queue: _songs,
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
      if (mounted) setState(() => _playingId = null);
    }
  }

  void _openPlaylist(MusicCollectionInfo playlist) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MusicCollectionPage(
          collection: playlist,
          repository: widget.repository,
          store: widget.store,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final colors = Theme.of(context).colorScheme;
    final allPlatforms = _platform == null;
    final songs = _kind == _MusicSearchKind.song;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _controller,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: songs ? '搜索歌曲、歌手' : '搜索歌单',
                    prefixIcon: const Icon(Icons.search_rounded),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                    isDense: true,
                  ),
                  onSubmitted: (_) => unawaited(_search()),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: _loading ? null : () => unawaited(_search()),
                child: const Text('搜索'),
              ),
            ],
          ),
        ),
        SizedBox(
          height: 42,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 2),
            children: [
              ChoiceChip(
                label: const Text('歌曲'),
                selected: _kind == _MusicSearchKind.song,
                onSelected: (_) => _selectKind(_MusicSearchKind.song),
              ),
              const SizedBox(width: 8),
              ChoiceChip(
                label: const Text('歌单'),
                selected: _kind == _MusicSearchKind.playlist,
                onSelected: (_) => _selectKind(_MusicSearchKind.playlist),
              ),
            ],
          ),
        ),
        SizedBox(
          height: 46,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 4),
            itemCount: MusicPlatform.onlineValues.length + 1,
            separatorBuilder: (_, _) => const SizedBox(width: 8),
            itemBuilder: (context, index) {
              final platform = index == 0
                  ? null
                  : MusicPlatform.onlineValues[index - 1];
              return ChoiceChip(
                label: Text(platform?.label ?? '全部'),
                selected: platform == _platform,
                onSelected: (_) => _selectPlatform(platform),
              );
            },
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null
              ? StatusView(
                  title: '搜索失败',
                  message: _error,
                  icon: Icons.search_off_rounded,
                  action: '重试',
                  onAction: () => unawaited(_search()),
                )
              : !_searched
              ? StatusView(
                  title: songs ? '搜索歌曲、歌手' : '搜索歌单',
                  message: songs
                      ? '输入关键词搜索歌曲，或点下面的热门搜索。'
                      : '输入关键词搜索歌单，或点下面的热门搜索。',
                  icon: songs
                      ? Icons.music_note_rounded
                      : Icons.queue_music_rounded,
                  extra: _hotSearches.isEmpty
                      ? null
                      : _HotSearchChips(
                          words: _hotSearches,
                          onSelected: _useHotSearch,
                        ),
                )
              : songs
              ? _songResults(allPlatforms)
              : _playlistResults(allPlatforms),
        ),
        if (!_searched && !_loading)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Text(
              '当前搜索平台：${_platform?.label ?? '全部'}',
              style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
            ),
          ),
      ],
    );
  }

  Widget _songResults(bool allPlatforms) {
    if (_songs.isEmpty) {
      return StatusView(
        title: '没有找到相关歌曲',
        message: '换个关键词，或切换其它平台试试。',
        icon: Icons.search_rounded,
        extra: _hotSearches.isEmpty
            ? null
            : _HotSearchChips(words: _hotSearches, onSelected: _useHotSearch),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      itemCount: _songs.length,
      itemBuilder: (context, index) {
        final song = _songs[index];
        return MusicSongListTile(
          song: song,
          busy: _playingId == song.id,
          showPlatform: allPlatforms,
          onTap: () => unawaited(_play(song)),
          onAdd: () =>
              unawaited(showAddToMusicPlaylist(context, widget.store, song)),
        );
      },
    );
  }

  Widget _playlistResults(bool allPlatforms) {
    if (_playlists.isEmpty) {
      return StatusView(
        title: '没有找到相关歌单',
        message: '换个关键词，或切换其它平台试试。',
        icon: Icons.queue_music_rounded,
        extra: _hotSearches.isEmpty
            ? null
            : _HotSearchChips(words: _hotSearches, onSelected: _useHotSearch),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      itemCount: _playlists.length,
      itemBuilder: (context, index) {
        final playlist = _playlists[index];
        return MusicCollectionTile(
          collection: playlist,
          showPlatform: allPlatforms,
          onTap: () => _openPlaylist(playlist),
        );
      },
    );
  }
}

class _MusicPlaylistsTab extends StatelessWidget {
  const _MusicPlaylistsTab({
    required this.repository,
    required this.store,
    required this.localStore,
  });
  final AppRepository repository;
  final MusicStore store;
  final LocalStore localStore;

  Future<void> _create(BuildContext context) async {
    final name = await _promptPlaylistName(context, title: '新建歌单');
    if (name == null || !context.mounted) return;
    await store.createPlaylist(name);
  }

  Future<void> _pickLocal(BuildContext context) async {
    try {
      final songs = await pickLocalMusicFiles();
      if (songs.isEmpty) return;
      final added = await store.addLocalSongs(songs);
      if (!context.mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(
            added > 0 ? '已导入 $added 首本地音乐' : '所选音乐已经在列表中',
          ),
        ),
      );
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text('导入失败：$error')),
      );
    }
  }

  Future<void> _rename(BuildContext context, MusicPlaylist playlist) async {
    final name = await _promptPlaylistName(
      context,
      title: '重命名歌单',
      initial: playlist.name,
    );
    if (name == null) return;
    await store.renamePlaylist(playlist.id, name);
  }

  Future<void> _delete(BuildContext context, MusicPlaylist playlist) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('删除歌单「${playlist.name}」？'),
        content: const Text('歌单里的歌曲记录会一起删除，最近播放不受影响。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (accepted == true) await store.removePlaylist(playlist.id);
  }

  Future<void> _play(
    BuildContext context,
    MusicSong song,
    List<MusicSong> queue,
  ) async {
    final session = MusicPlayerSession.instance;
    await session.start(
      repository: repository,
      store: store,
      song: song,
      queue: queue,
    );
    if (!context.mounted) return;
    if (session.error != null) {
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text('播放失败：${session.error}')));
      return;
    }
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const MusicPlayerPage()));
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final playlists = store.playlists;
        final recent = store.recent;
        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '我的歌单',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                FilledButton.icon(
                  onPressed: () => unawaited(_create(context)),
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('新建歌单'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: () => unawaited(_pickLocal(context)),
                  icon: const Icon(Icons.upload_file_outlined),
                  label: const Text('导入本地音乐'),
                ),
                OutlinedButton.icon(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => MusicFilesPage(
                        store: localStore,
                        repository: repository,
                      ),
                    ),
                  ),
                  icon: const Icon(Icons.folder_open_outlined),
                  label: const Text('已下载 / 本地文件'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (playlists.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 18),
                child: Text(
                  '还没有歌单。搜索歌曲后点右侧按钮，可保存到我的歌单。',
                  style: TextStyle(
                    fontSize: 13,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              )
            else
              for (final playlist in playlists)
                Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    leading: const Icon(Icons.queue_music_rounded),
                    title: Text(
                      playlist.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text('${playlist.songs.length} 首'),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => MusicPlaylistPage(
                          repository: repository,
                          store: store,
                          playlistId: playlist.id,
                        ),
                      ),
                    ),
                    trailing: PopupMenuButton<String>(
                      tooltip: '歌单操作',
                      onSelected: (value) {
                        if (value == 'rename') {
                          unawaited(_rename(context, playlist));
                        } else if (value == 'delete') {
                          unawaited(_delete(context, playlist));
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'rename', child: Text('重命名')),
                        PopupMenuItem(value: 'delete', child: Text('删除')),
                      ],
                    ),
                  ),
                ),
            if (recent.isNotEmpty) ...[
              const SizedBox(height: 18),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '最近播放',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  TextButton(
                    onPressed: () =>
                        unawaited(_play(context, recent.first, recent)),
                    child: const Text('播放全部'),
                  ),
                  TextButton(
                    onPressed: () => unawaited(store.clearRecent()),
                    child: const Text('清空'),
                  ),
                ],
              ),
              for (final song in recent.take(20))
                MusicSongListTile(
                  song: song,
                  onTap: () => unawaited(_play(context, song, recent)),
                  onAdd: () =>
                      unawaited(showAddToMusicPlaylist(context, store, song)),
                ),
            ],
          ],
        );
      },
    );
  }
}

class _HotSearchChips extends StatelessWidget {
  const _HotSearchChips({required this.words, required this.onSelected});

  final List<String> words;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(
        '热门搜索',
        style: TextStyle(
          fontSize: 12,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
      const SizedBox(height: 8),
      Wrap(
        alignment: WrapAlignment.center,
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final word in words)
            ActionChip(label: Text(word), onPressed: () => onSelected(word)),
        ],
      ),
    ],
  );
}

Future<String?> _promptPlaylistName(
  BuildContext context, {
  required String title,
  String initial = '',
}) async {
  final controller = TextEditingController(text: initial);
  final name = await showDialog<String>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 420,
        child: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 40,
          decoration: const InputDecoration(
            labelText: '歌单名称',
            hintText: '未命名歌单',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (_) => Navigator.pop(dialogContext, controller.text),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, controller.text),
          child: const Text('保存'),
        ),
      ],
    ),
  );
  controller.dispose();
  if (name == null) return null;
  final clean = name.trim();
  return clean.isEmpty ? null : clean;
}

class MusicPlaylistPage extends StatelessWidget {
  const MusicPlaylistPage({
    super.key,
    required this.repository,
    required this.store,
    required this.playlistId,
  });

  final AppRepository repository;
  final MusicStore store;
  final String playlistId;

  MusicPlaylist? _playlist() {
    for (final playlist in store.playlists) {
      if (playlist.id == playlistId) return playlist;
    }
    return null;
  }

  Future<void> _play(
    BuildContext context,
    MusicSong song,
    List<MusicSong> queue,
  ) async {
    final session = MusicPlayerSession.instance;
    await session.start(
      repository: repository,
      store: store,
      song: song,
      queue: queue,
    );
    if (!context.mounted) return;
    if (session.error != null) {
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text('播放失败：${session.error}')));
      return;
    }
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const MusicPlayerPage()));
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final playlist = _playlist();
        if (playlist == null) {
          return Scaffold(
            appBar: AppBar(title: const Text('歌单')),
            body: const StatusView(
              title: '歌单不存在',
              message: '可能已经被删除。',
              icon: Icons.queue_music_rounded,
            ),
          );
        }
        final songs = List<MusicSong>.of(playlist.songs);
        return Scaffold(
          appBar: AppBar(
            title: Text(playlist.name),
            actions: [
              IconButton(
                tooltip: '批量下载',
                onPressed: songs.isEmpty
                    ? null
                    : () => openMusicDownloadPicker(
                        context,
                        repository: repository,
                        store: store,
                        songs: songs,
                      ),
                icon: const Icon(Icons.download_for_offline_outlined),
              ),
            ],
          ),
          body: songs.isEmpty
              ? const StatusView(
                  title: '歌单是空的',
                  message: '在搜索结果或最近播放里点右侧按钮，保存到我的歌单。',
                  icon: Icons.queue_music_rounded,
                )
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  itemCount: songs.length + 1,
                  itemBuilder: (context, index) {
                    if (index == 0) {
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                '${songs.length} 首',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                            FilledButton.icon(
                              onPressed: () =>
                                  unawaited(_play(context, songs.first, songs)),
                              icon: const Icon(Icons.play_arrow_rounded),
                              label: const Text('播放全部'),
                            ),
                          ],
                        ),
                      );
                    }
                    final song = songs[index - 1];
                    return MusicSongListTile(
                      song: song,
                      onTap: () => unawaited(_play(context, song, songs)),
                      onAdd: () => unawaited(
                        showAddToMusicPlaylist(context, store, song),
                      ),
                    );
                  },
                ),
        );
      },
    );
  }
}

class _MusicMiniBar extends StatefulWidget {
  const _MusicMiniBar();

  @override
  State<_MusicMiniBar> createState() => _MusicMiniBarState();
}

class _MusicMiniBarState extends State<_MusicMiniBar> {
  final _barFocus = FocusNode(debugLabel: 'music-mini-bar');
  final _playFocus = FocusNode(debugLabel: 'music-mini-play');
  final _closeFocus = FocusNode(debugLabel: 'music-mini-close');

  @override
  void dispose() {
    _barFocus.dispose();
    _playFocus.dispose();
    _closeFocus.dispose();
    super.dispose();
  }

  void _open() => Navigator.of(
    context,
  ).push(MaterialPageRoute<void>(builder: (_) => const MusicPlayerPage()));

  bool _pressed(KeyEvent event, LogicalKeyboardKey key) =>
      event is! KeyUpEvent && event.logicalKey == key;

  bool _activated(KeyEvent event) =>
      event is KeyDownEvent &&
      (event.logicalKey == LogicalKeyboardKey.enter ||
          event.logicalKey == LogicalKeyboardKey.numpadEnter ||
          event.logicalKey == LogicalKeyboardKey.space ||
          event.logicalKey == LogicalKeyboardKey.select ||
          event.logicalKey == LogicalKeyboardKey.gameButtonA);

  KeyEventResult _onBarKey(KeyEvent event) {
    if (!_barFocus.hasPrimaryFocus) return KeyEventResult.ignored;
    if (_activated(event)) {
      _open();
      return KeyEventResult.handled;
    }
    if (_pressed(event, LogicalKeyboardKey.arrowRight)) {
      revealFocus(_playFocus);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  KeyEventResult _onPlayKey(KeyEvent event) {
    if (!_playFocus.hasPrimaryFocus) return KeyEventResult.ignored;
    if (_pressed(event, LogicalKeyboardKey.arrowLeft)) {
      revealFocus(_barFocus);
      return KeyEventResult.handled;
    }
    if (_pressed(event, LogicalKeyboardKey.arrowRight)) {
      revealFocus(_closeFocus);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  KeyEventResult _onCloseKey(KeyEvent event) {
    if (!_closeFocus.hasPrimaryFocus) return KeyEventResult.ignored;
    if (_pressed(event, LogicalKeyboardKey.arrowLeft)) {
      revealFocus(_playFocus);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: MusicPlayerSession.instance,
      builder: (context, _) {
        final session = MusicPlayerSession.instance;
        final song = session.current;
        if (song == null) return const SizedBox.shrink();
        final total = session.duration.inMilliseconds;
        final lyricIndex = session.lyricIndex < 0 ? 0 : session.lyricIndex;
        final lyric = session.lyrics.isEmpty
            ? ''
            : session
                  .lyrics[lyricIndex < session.lyrics.length
                      ? lyricIndex
                      : session.lyrics.length - 1]
                  .text;
        final value = total > 0
            ? (session.position.inMilliseconds / total)
                  .clamp(0.0, 1.0)
                  .toDouble()
            : null;
        return Material(
          color: colors.surfaceContainer,
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                LinearProgressIndicator(value: value),
                Focus(
                  canRequestFocus: false,
                  skipTraversal: true,
                  onKeyEvent: (_, event) => _onBarKey(event),
                  child: FocusRing(
                    radius: 12,
                    offset: -3,
                    child: InkWell(
                      focusNode: _barFocus,
                      onTap: _open,
                      child: SizedBox(
                        height: 62,
                        child: Row(
                          children: [
                            const SizedBox(width: 12),
                            MusicArtwork(
                              url: session.cover,
                              size: 44,
                              radius: 10,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    song.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  Text(
                                    lyric.isNotEmpty
                                        ? lyric
                                        : (song.artists.isEmpty
                                              ? song.album
                                              : song.artists),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: lyric.isNotEmpty
                                          ? colors.primary
                                          : colors.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Focus(
                              canRequestFocus: false,
                              skipTraversal: true,
                              onKeyEvent: (_, event) => _onPlayKey(event),
                              child: FocusRing(
                                radius: 999,
                                child: IconButton(
                                  focusNode: _playFocus,
                                  tooltip: session.playing ? '暂停' : '播放',
                                  onPressed: () => unawaited(session.toggle()),
                                  icon: Icon(
                                    session.playing
                                        ? Icons.pause_rounded
                                        : Icons.play_arrow_rounded,
                                  ),
                                ),
                              ),
                            ),
                            Focus(
                              canRequestFocus: false,
                              skipTraversal: true,
                              onKeyEvent: (_, event) => _onCloseKey(event),
                              child: FocusRing(
                                radius: 999,
                                child: IconButton(
                                  focusNode: _closeFocus,
                                  tooltip: '停止听歌',
                                  onPressed: () => unawaited(session.stop()),
                                  icon: const Icon(Icons.close_rounded),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
