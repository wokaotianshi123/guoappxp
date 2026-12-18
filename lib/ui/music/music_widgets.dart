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
    this.showPlatform = false,
  });

  final MusicSong song;
  final VoidCallback onTap;
  final VoidCallback? onAdd;
  final bool busy;
  final bool showAlbum;
  final bool showPlatform;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final secondary = [
      if (showPlatform) song.platform.label,
      if (song.artists.isNotEmpty) song.artists,
      if (showAlbum && song.album.isNotEmpty) song.album,
    ].join(' · ');
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      leading: MusicArtwork(url: song.cover, size: 50),
      title: Text(song.name, maxLines: 1, overflow: TextOverflow.ellipsis),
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

/// 内置歌单 / 排行榜条目。封面较大、信息密度比普通列表低一点，方便手机上浏览。
class MusicCollectionTile extends StatelessWidget {
  const MusicCollectionTile({
    super.key,
    required this.collection,
    required this.onTap,
    this.showPlatform = false,
  });

  final MusicCollectionInfo collection;
  final VoidCallback onTap;
  final bool showPlatform;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final details = <String>[
      if (showPlatform) collection.source.label,
      if (collection.author.isNotEmpty) collection.author,
      if (collection.trackCount > 0) '${collection.trackCount} 首',
      if (collection.playCount.isNotEmpty) collection.playCount,
      if (collection.updateFrequency.isNotEmpty) collection.updateFrequency,
    ];
    final subtitle = details.join(' · ');
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            children: [
              MusicArtwork(url: collection.cover, size: 68, radius: 10),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      collection.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        height: 1.25,
                      ),
                    ),
                    if (subtitle.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        subtitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (collection.description.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        collection.description,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          color: colors.onSurfaceVariant.withValues(alpha: .8),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Icon(Icons.chevron_right_rounded, color: colors.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }
}
