import 'package:flutter/material.dart';

import '../../music/music_models.dart';

class MusicArtwork extends StatelessWidget {
  const MusicArtwork({
    super.key,
    required this.url,
    this.size = 52,
    this.radius = 12,
  });

  final String url;
  final double size;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final fallback = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: colors.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(radius),
      ),
      child: Icon(
        Icons.music_note_rounded,
        size: size * .48,
        color: colors.onSurfaceVariant,
      ),
    );
    final address = url.trim();
    if (address.isEmpty) return fallback;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: Image.network(
        address,
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (context, error, stackTrace) => fallback,
        loadingBuilder: (context, child, progress) =>
            progress == null ? child : fallback,
      ),
    );
  }
}

class MusicSongListTile extends StatelessWidget {
  const MusicSongListTile({
    super.key,
    required this.song,
    required this.onTap,
    this.onAdd,
    this.busy = false,
    this.showAlbum = true,
  });

  final MusicSong song;
  final VoidCallback onTap;
  final VoidCallback? onAdd;
  final bool busy;
  final bool showAlbum;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final secondary = [
      if (song.artists.isNotEmpty) song.artists,
      if (showAlbum && song.album.isNotEmpty) song.album,
    ].join(' · ');
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      leading: MusicArtwork(url: song.cover, size: 50),
      title: Text(
        song.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: secondary.isEmpty
          ? null
          : Text(
              secondary,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
            ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (song.durationMs > 0)
            Text(
              song.durationLabel,
              style: TextStyle(fontSize: 11, color: colors.onSurfaceVariant),
            ),
          if (onAdd != null && !busy)
            IconButton(
              tooltip: '保存到我的歌单',
              onPressed: onAdd,
              icon: const Icon(Icons.playlist_add_rounded),
            ),
          if (busy)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 12),
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
        ],
      ),
      onTap: busy ? null : onTap,
    );
  }
}
