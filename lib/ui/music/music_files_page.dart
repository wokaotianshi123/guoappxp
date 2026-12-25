import 'dart:async';

import 'package:flutter/material.dart';

import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../music/music_local_files.dart';
import '../../music/music_models.dart';
import '../../music/music_player.dart';
import '../../music/music_store.dart';
import '../settings/settings_page.dart';
import '../settings/settings_sections.dart';
import '../widgets/focus_ring.dart';
import '../widgets/status_view.dart';
import 'music_player_page.dart';

/// 听歌的文件管理页：查看 / 播放 / 删除下载目录里的歌曲，
/// 管理导入的本地音乐，并可随时更改下载目录或在系统文件管理器中打开。
class MusicFilesPage extends StatefulWidget {
  const MusicFilesPage({
    super.key,
    required this.store,
    required this.repository,
  });

  final LocalStore store;
  final AppRepository repository;

  @override
  State<MusicFilesPage> createState() => _MusicFilesPageState();
}

class _MusicFilesPageState extends State<MusicFilesPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 2, vsync: this);
  List<LocalMusicFile> _files = const [];
  String _root = '';
  String? _error;
  bool _loading = true;

  MusicStore get _musicStore => musicStoreFor(widget.store);

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final root = await musicDownloadRoot(widget.repository);
      final files = await scanMusicDownloads(widget.repository);
      if (!mounted) return;
      setState(() {
        _root = root;
        _files = files;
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

  Future<void> _pickLocal() async {
    try {
      final songs = await pickLocalMusicFiles();
      if (songs.isEmpty) return;
      final added = await _musicStore.addLocalSongs(songs);
      _toast(added > 0 ? '已导入 $added 首本地音乐' : '所选音乐已经在列表中');
    } catch (error) {
      _toast('导入失败：$error');
    }
  }

  Future<void> _changeDirectory() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SettingsPage(
          store: widget.store,
          initialGroup: SettingsGroup.storage,
        ),
      ),
    );
    if (mounted) await _refresh();
  }

  Future<void> _reveal(String path) async {
    final opened = await revealInFileManager(path);
    if (opened) return;
    await copyToClipboard(path);
    _toast('当前系统不支持直接打开，已复制路径：$path');
  }

  Future<void> _play(MusicSong song) async {
    final session = MusicPlayerSession.instance;
    try {
      await session.start(
        repository: widget.repository,
        store: _musicStore,
        song: song,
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
      _toast('播放失败：$error');
    }
  }

  Future<bool> _confirmDelete(String name, {required bool localOnly}) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除这首音乐？'),
        content: Text(
          localOnly
              ? '仅从「本地导入」列表移除「$name」，不会删除磁盘上的文件。'
              : '将从下载目录删除「$name」，磁盘文件会一并清除。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    return accepted == true;
  }

  Future<void> _deleteDownload(LocalMusicFile file) async {
    if (!await _confirmDelete(file.name, localOnly: false)) return;
    try {
      await deleteMusicDownload(file.path, widget.repository);
      await _refresh();
      _toast('已删除：${file.name}');
    } catch (error) {
      _toast('删除失败：$error');
    }
  }

  Future<void> _deleteLocal(MusicSong song) async {
    if (!await _confirmDelete(song.name, localOnly: true)) return;
    final path = song.localPath;
    if (path != null) await _musicStore.removeLocalSong(path);
    _toast('已从列表移除');
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('本地与下载音乐'),
        bottom: TabBar(
          controller: _tabs,
          tabs: [
            Tab(text: '已下载 (${_files.length})'),
            const Tab(text: '本地导入'),
          ],
        ),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '下载目录：$_root/music',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                    FocusRing(
                      radius: 999,
                      child: IconButton(
                        tooltip: '复制路径',
                        onPressed: () async {
                          await copyToClipboard('$_root/music');
                          _toast('已复制下载目录路径');
                        },
                        icon: const Icon(Icons.copy_rounded),
                      ),
                    ),
                    FocusRing(
                      radius: 999,
                      child: IconButton(
                        tooltip: '在系统文件管理器中打开',
                        onPressed: () => unawaited(
                          _reveal('$_root/music'),
                        ),
                        icon: const Icon(Icons.folder_open_rounded),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: () => unawaited(_pickLocal()),
                      icon: const Icon(Icons.add_rounded),
                      label: const Text('导入本地音乐'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => unawaited(_changeDirectory()),
                      icon: const Icon(Icons.folder_shared_outlined),
                      label: const Text('更改下载目录'),
                    ),
                    TextButton.icon(
                      onPressed: () => unawaited(_refresh()),
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text('刷新'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: TabBarView(
              controller: _tabs,
              children: [
                _downloadTab(),
                ListenableBuilder(
                  listenable: _musicStore,
                  builder: (context, _) => _importedTab(),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _downloadTab() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return StatusView(
        title: '无法读取下载目录',
        message: _error,
        icon: Icons.folder_off_outlined,
        action: '重试',
        onAction: () => unawaited(_refresh()),
      );
    }
    if (_files.isEmpty) {
      return const StatusView(
        title: '还没有下载的歌曲',
        message: '在搜索结果、歌单或播放页点下载按钮，歌曲会保存到下载目录的 music 文件夹。',
        icon: Icons.music_note_outlined,
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 24),
      itemCount: _files.length,
      separatorBuilder: (_, _) => const Divider(height: 1, indent: 56),
      itemBuilder: (context, index) {
        final file = _files[index];
        return ListTile(
          leading: const Icon(Icons.audio_file_outlined),
          title: Text(
            file.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(
            '${formatMusicFileSize(file.size)} · ${file.path}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          onTap: () => unawaited(_play(file.toSong())),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              FocusRing(
                radius: 999,
                child: IconButton(
                  tooltip: '在系统文件管理器中打开',
                  onPressed: () => unawaited(_reveal(file.path)),
                  icon: const Icon(Icons.folder_open_outlined),
                ),
              ),
              FocusRing(
                radius: 999,
                child: IconButton(
                  tooltip: '删除文件',
                  onPressed: () => unawaited(_deleteDownload(file)),
                  icon: const Icon(Icons.delete_outline_rounded),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _importedTab() {
    final songs = _musicStore.localSongs;
    if (songs.isEmpty) {
      return StatusView(
        title: '还没有导入本地音乐',
        message: '点上方「导入本地音乐」，选择设备上的音频文件后即可在听歌里播放和加入歌单。',
        icon: Icons.library_music_outlined,
        action: '选择文件',
        onAction: () => unawaited(_pickLocal()),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 24),
      itemCount: songs.length,
      separatorBuilder: (_, _) => const Divider(height: 1, indent: 56),
      itemBuilder: (context, index) {
        final song = songs[index];
        return ListTile(
          leading: const Icon(Icons.music_note_outlined),
          title: Text(song.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            song.localPath ?? song.artists,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          onTap: () => unawaited(_play(song)),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              FocusRing(
                radius: 999,
                child: IconButton(
                  tooltip: '在系统文件管理器中打开',
                  onPressed: () async {
                    final path = song.localPath;
                    if (path != null) await _reveal(path);
                  },
                  icon: const Icon(Icons.folder_open_outlined),
                ),
              ),
              FocusRing(
                radius: 999,
                child: IconButton(
                  tooltip: '从列表移除',
                  onPressed: () => unawaited(_deleteLocal(song)),
                  icon: const Icon(Icons.delete_outline_rounded),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
