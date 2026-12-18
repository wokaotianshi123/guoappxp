import 'package:flutter/material.dart';

import '../../music/music_models.dart';
import '../../music/music_store.dart';
import '../widgets/focus_ring.dart';

/// 把歌曲保存到本机歌单：点已有歌单直接加入，或先新建一个歌单。
Future<void> showAddToMusicPlaylist(
  BuildContext context,
  MusicStore store,
  MusicSong song,
) async {
  final picked = await showDialog<String>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('保存到我的歌单'),
      content: SizedBox(
        width: 440,
        child: ListenableBuilder(
          listenable: store,
          builder: (context, _) {
            if (store.playlists.isEmpty) {
              return const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Text('还没有歌单，先新建一个'),
              );
            }
            return ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 360),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final playlist in store.playlists)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.queue_music_rounded),
                        title: Text(
                          playlist.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          '${playlist.songs.length} 首'
                          '${playlist.contains(song.id) ? ' · 已加入' : ''}',
                        ),
                        onTap: () =>
                            Navigator.pop(dialogContext, playlist.id),
                      ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
      actions: [
        FocusRing(
          radius: 20,
          child: TextButton.icon(
            onPressed: () => Navigator.pop(dialogContext, '__new__'),
            icon: const Icon(Icons.add_rounded),
            label: const Text('新建歌单'),
          ),
        ),
        FocusRing(
          radius: 20,
          child: TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
        ),
      ],
    ),
  );
  if (picked == null) return;
  if (picked == '__new__') {
    final playlist = await _createPlaylist(context, store);
    if (playlist == null) return;
    final added = await store.addToPlaylist(playlist.id, song);
    if (!context.mounted) return;
    _notify(
      context,
      added ? '已保存到歌单「${playlist.name}」' : '歌单「${playlist.name}」里已有这首歌',
    );
    return;
  }
  final added = await store.addToPlaylist(picked, song);
  if (!context.mounted) return;
  if (!added) {
    _notify(context, '歌单里已有这首歌');
    return;
  }
  final name = store.playlists
      .where((playlist) => playlist.id == picked)
      .map((playlist) => playlist.name)
      .firstOrNull;
  _notify(context, name == null ? '已加入歌单' : '已保存到歌单「$name」');
}

Future<MusicPlaylist?> _createPlaylist(
  BuildContext context,
  MusicStore store,
) async {
  final controller = TextEditingController();
  final name = await showDialog<String>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('新建歌单'),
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
        FocusRing(
          radius: 20,
          child: TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
        ),
        FocusRing(
          radius: 20,
          child: FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text),
            child: const Text('保存'),
          ),
        ),
      ],
    ),
  );
  controller.dispose();
  if (name == null || name.trim().isEmpty) return null;
  return store.createPlaylist(name);
}

void _notify(BuildContext context, String message) {
  ScaffoldMessenger.maybeOf(
    context,
  )?.showSnackBar(SnackBar(content: Text(message)));
}
