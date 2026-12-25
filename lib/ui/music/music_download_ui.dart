import 'dart:async';

import 'package:flutter/material.dart';

import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../music/lx_music.dart';
import '../../music/music_download.dart';
import '../../music/music_local_files.dart';
import '../../music/music_models.dart';
import '../../music/music_store.dart';
import '../settings/settings_page.dart';
import '../settings/settings_sections.dart';
import 'music_quality_ui.dart';
import 'music_widgets.dart';

/// 播放页的“下载当前歌曲”按钮。按钮本身监听全局下载队列，显示解析中 /
/// 下载中 / 已完成状态；其他页面（批量下载）发起的同一首歌也会联动。
class MusicDownloadButton extends StatelessWidget {
  const MusicDownloadButton({
    super.key,
    required this.repository,
    required this.store,
    required this.song,
  });

  final AppRepository? repository;
  final MusicStore? store;
  final MusicSong song;

  void _toast(BuildContext context, String message) {
    if (!context.mounted) return;
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _start(BuildContext context) async {
    final repo = repository;
    final musicStore = store;
    if (repo == null || musicStore == null) {
      _toast(context, '当前没有可用的音源');
      return;
    }
    final options = LxMusicService.availableQualities(
      musicStore.lxSources,
      song.platform,
    );
    final quality = await showMusicQualityPicker(
      context,
      title: '下载音质',
      current: musicStore.musicQuality,
      options: options,
    );
    if (quality == null || !context.mounted) return;
    final manager = MusicDownloadManager.instance;
    final task = manager
        .enqueue(
          repository: repo,
          store: musicStore,
          songs: [song],
          quality: quality,
        )
        .first;
    if (task.state == MusicDownloadState.completed) {
      _toast(
        context,
        task.alreadyExists ? '下载目录里已有这首歌' : '歌曲已下载：${task.filePath}',
      );
      return;
    }
    _toast(context, '开始下载：${song.name}');
    await task.done.future;
    if (!context.mounted) return;
    if (task.state == MusicDownloadState.failed) {
      _toast(context, '下载失败：${task.error ?? '未知错误'}');
    } else if (task.alreadyExists) {
      _toast(context, '下载目录里已有这首歌');
    } else {
      _toast(context, '下载完成：${task.filePath ?? ''}');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (song.isLocal) return const SizedBox.shrink();
    final manager = MusicDownloadManager.instance;
    return ListenableBuilder(
      listenable: manager,
      builder: (context, _) {
        final task = manager.taskFor(song);
        if (task != null && task.active) {
          final value = task.progress > 0 && task.progress <= 1
              ? task.progress
              : null;
          return IconButton(
            tooltip: task.state == MusicDownloadState.downloading
                ? '正在下载'
                : '准备下载',
            onPressed: null,
            icon: SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2, value: value),
            ),
          );
        }
        final completed = task?.state == MusicDownloadState.completed;
        return IconButton(
          tooltip: completed
              ? '已下载'
              : task?.state == MusicDownloadState.failed
              ? '重试下载'
              : '下载歌曲',
          onPressed: repository == null || store == null
              ? null
              : () => unawaited(_start(context)),
          icon: Icon(
            completed ? Icons.download_done_rounded : Icons.download_rounded,
          ),
        );
      },
    );
  }
}

Future<void> openMusicDownloadPicker(
  BuildContext context, {
  required AppRepository repository,
  required MusicStore store,
  required List<MusicSong> songs,
  LocalStore? localStore,
}) async {
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => MusicDownloadPickerPage(
        repository: repository,
        store: store,
        songs: songs,
        localStore: localStore,
      ),
    ),
  );
}

/// 歌单批量下载：进入后默认全选，可以取消勾选部分歌曲，也可以点右上角
/// “全部下载”直接开始。下载在本页内显示每首的解析 / 进度 / 结果。
class MusicDownloadPickerPage extends StatefulWidget {
  const MusicDownloadPickerPage({
    super.key,
    required this.repository,
    required this.store,
    required this.songs,
    this.localStore,
  });

  final AppRepository repository;
  final MusicStore store;
  final List<MusicSong> songs;
  final LocalStore? localStore;

  @override
  State<MusicDownloadPickerPage> createState() =>
      _MusicDownloadPickerPageState();
}

class _MusicDownloadPickerPageState extends State<MusicDownloadPickerPage> {
  late final List<MusicSong> _songs;
  late final Set<String> _selected;
  late String _quality;
  late final List<String> _qualityOptions;
  bool _started = false;
  String _directory = '';

  @override
  void initState() {
    super.initState();
    unawaited(
      musicDownloadRoot(widget.repository).then((root) {
        if (mounted) setState(() => _directory = '$root/music');
      }).catchError((_) {}),
    );
    final seen = <String>{};
    _songs = [
      for (final song in widget.songs)
        if (seen.add(song.id)) song,
    ];
    _selected = {for (final song in _songs) song.id};
    _quality = widget.store.musicQuality;
    final available = <String>{};
    for (final platform in {for (final song in _songs) song.platform}) {
      available.addAll(
        LxMusicService.availableQualities(widget.store.lxSources, platform),
      );
    }
    _qualityOptions = [
      for (final quality in musicQualityOrder.reversed)
        if (available.contains(quality) || quality == _quality) quality,
    ];
  }

  bool get _allSelected =>
      _songs.isNotEmpty && _selected.length == _songs.length;

  void _toggleAll() {
    if (_started) return;
    setState(() {
      if (_allSelected) {
        _selected.clear();
      } else {
        _selected.addAll(_songs.map((song) => song.id));
      }
    });
  }

  void _toggle(String id) {
    if (_started) return;
    setState(() {
      if (!_selected.remove(id)) _selected.add(id);
    });
  }

  void _begin(Iterable<MusicSong> songs) {
    if (_started || songs.isEmpty) return;
    final list = List<MusicSong>.of(songs);
    setState(() => _started = true);
    MusicDownloadManager.instance.enqueue(
      repository: widget.repository,
      store: widget.store,
      songs: list,
      quality: _quality,
    );
  }

  void _startSelected() {
    _begin([
      for (final song in _songs)
        if (_selected.contains(song.id)) song,
    ]);
  }

  void _startAll() {
    if (_allSelected) {
      _begin(_songs);
      return;
    }
    setState(() => _selected.addAll(_songs.map((song) => song.id)));
    _begin(_songs);
  }

  @override
  Widget build(BuildContext context) {
    final manager = MusicDownloadManager.instance;
    return Scaffold(
      appBar: AppBar(
        title: const Text('批量下载'),
        actions: [
          TextButton(
            onPressed: _started || _songs.isEmpty ? null : _startAll,
            child: const Text('全部下载'),
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: manager,
        builder: (context, _) {
          final selectedSongs = [
            for (final song in _songs)
              if (_selected.contains(song.id)) song,
          ];
          final active = selectedSongs
              .where(
                (song) =>
                    manager.taskFor(song, quality: _quality)?.active ?? false,
              )
              .length;
          final failed = selectedSongs
              .where(
                (song) =>
                    manager.taskFor(song, quality: _quality)?.state ==
                    MusicDownloadState.failed,
              )
              .length;
          final colors = Theme.of(context).colorScheme;
          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '已选 ${_selected.length}/${_songs.length} 首',
                            style: TextStyle(
                              fontSize: 12,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: _started ? null : _toggleAll,
                          child: Text(_allSelected ? '取消全选' : '全选'),
                        ),
                      ],
                    ),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            _directory.isEmpty
                                ? '保存到下载目录的 music 文件夹'
                                : '保存到 $_directory',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                        if (widget.localStore != null)
                          TextButton(
                            onPressed: () async {
                              await Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) => SettingsPage(
                                    store: widget.localStore!,
                                    initialGroup: SettingsGroup.storage,
                                  ),
                                ),
                              );
                              if (!mounted) return;
                              final root = await musicDownloadRoot(
                                widget.repository,
                              );
                              if (mounted) {
                                setState(() => _directory = '$root/music');
                              }
                            },
                            child: const Text('更改目录'),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      '下载音质',
                      style: TextStyle(
                        fontSize: 12,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                    for (final quality in _qualityOptions)
                      ChoiceChip(
                        label: Text(musicQualityLabel(quality)),
                        selected: _quality == quality,
                        onSelected: _started
                            ? null
                            : (_) => setState(() => _quality = quality),
                      ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: ListView.builder(
                  padding: const EdgeInsets.fromLTRB(8, 4, 8, 12),
                  itemCount: _songs.length,
                  itemBuilder: (context, index) {
                    final song = _songs[index];
                    final task = manager.taskFor(song, quality: _quality);
                    return ListTile(
                      contentPadding: const EdgeInsets.fromLTRB(4, 0, 8, 0),
                      leading: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Checkbox(
                            value: _selected.contains(song.id),
                            onChanged: _started
                                ? null
                                : (_) => _toggle(song.id),
                          ),
                          MusicArtwork(url: song.cover, size: 40, radius: 8),
                        ],
                      ),
                      title: Text(
                        song.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        song.artists.isEmpty ? song.album : song.artists,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                      trailing: _DownloadStatus(task: task),
                      onTap: _started ? null : () => _toggle(song.id),
                    );
                  },
                ),
              ),
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _started
                          ? (active > 0
                                ? null
                                : () => Navigator.of(context).pop())
                          : (_selected.isEmpty ? null : _startSelected),
                      icon: _started && active > 0
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Icon(
                              _started
                                  ? (failed > 0
                                        ? Icons.error_outline_rounded
                                        : Icons.check_rounded)
                                  : Icons.download_rounded,
                            ),
                      label: Text(
                        !_started
                            ? (_selected.isEmpty
                                  ? '请选择歌曲'
                                  : '下载已选 (${_selected.length})')
                            : active > 0
                            ? '下载中 · $active 首进行中'
                            : (failed > 0 ? '完成（$failed 首失败）' : '完成'),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _DownloadStatus extends StatelessWidget {
  const _DownloadStatus({required this.task});

  final MusicDownloadTask? task;

  @override
  Widget build(BuildContext context) {
    final current = task;
    if (current == null) return const SizedBox(width: 40);
    switch (current.state) {
      case MusicDownloadState.queued:
        return Text(
          '等待',
          style: TextStyle(
            fontSize: 12,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        );
      case MusicDownloadState.resolving:
        return const SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(strokeWidth: 2),
        );
      case MusicDownloadState.downloading:
        final value = current.progress > 0 && current.progress <= 1
            ? current.progress
            : 0.0;
        return SizedBox(
          width: 64,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              LinearProgressIndicator(
                value: current.progress > 0 && current.progress <= 1
                    ? value
                    : null,
              ),
              const SizedBox(height: 2),
              Text(
                current.progress > 0
                    ? '${(current.progress * 100).round()}%'
                    : '下载中',
                style: TextStyle(
                  fontSize: 10,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        );
      case MusicDownloadState.completed:
        return Tooltip(
          message: current.alreadyExists
              ? '下载目录里已有'
              : (current.filePath ?? '已下载'),
          child: const Icon(Icons.download_done_rounded),
        );
      case MusicDownloadState.failed:
        return Tooltip(
          message: current.error ?? '下载失败',
          child: Icon(
            Icons.error_outline_rounded,
            color: Theme.of(context).colorScheme.error,
          ),
        );
    }
  }
}
