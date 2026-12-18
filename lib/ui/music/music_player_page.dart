import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../music/music_models.dart';
import '../../music/music_player.dart';
import '../widgets/status_view.dart';
import 'music_actions.dart';
import 'music_widgets.dart';

class MusicPlayerPage extends StatefulWidget {
  const MusicPlayerPage({super.key});

  @override
  State<MusicPlayerPage> createState() => _MusicPlayerPageState();
}

class _MusicPlayerPageState extends State<MusicPlayerPage> {
  double? _dragMs;

  IconData _modeIcon(MusicPlayMode mode) => switch (mode) {
    MusicPlayMode.listLoop => Icons.repeat_rounded,
    MusicPlayMode.singleLoop => Icons.repeat_one_rounded,
    MusicPlayMode.shuffle => Icons.shuffle_rounded,
  };

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: MusicPlayerSession.instance,
      builder: (context, _) {
        final session = MusicPlayerSession.instance;
        final song = session.current;
        if (song == null) {
          return Scaffold(
            appBar: AppBar(title: const Text('正在播放')),
            body: const StatusView(
              title: '还没有在播放的歌曲',
              message: '回到听歌页搜索一首歌。',
              icon: Icons.music_note_rounded,
            ),
          );
        }
        final colors = Theme.of(context).colorScheme;
        final store = session.activeStore;
        final maxMs = (session.duration.inMilliseconds > 0
                ? session.duration.inMilliseconds
                : song.durationMs)
            .toDouble();
        final currentMs =
            (_dragMs ?? session.position.inMilliseconds.toDouble())
                .clamp(0.0, maxMs <= 0 ? 0.0 : maxMs)
                .toDouble();
        final coverSize = math.min(
          MediaQuery.sizeOf(context).width * .64,
          300.0,
        );
        final lyricIndex = session.lyricIndex;
        return Scaffold(
          appBar: AppBar(
            title: const Text('正在播放'),
            actions: [
              IconButton(
                tooltip: '保存到我的歌单',
                onPressed: store == null
                    ? null
                    : () => unawaited(
                        showAddToMusicPlaylist(context, store, song),
                      ),
                icon: const Icon(Icons.playlist_add_rounded),
              ),
            ],
          ),
          body: SafeArea(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(24, 18, 24, 30),
              children: [
                Center(
                  child: MusicArtwork(
                    url: session.cover,
                    size: coverSize,
                    radius: 28,
                  ),
                ),
                const SizedBox(height: 20),
                Text(
                  song.name,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (song.artists.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      song.artists,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: colors.onSurfaceVariant),
                    ),
                  ),
                if (song.album.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Text(
                      song.album,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                if (session.loading)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: LinearProgressIndicator(),
                  ),
                if (session.error case final error?)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Text(
                      '播放失败：$error',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: colors.error),
                    ),
                  ),
                const SizedBox(height: 8),
                Slider(
                  value: maxMs > 0 ? currentMs : 0.0,
                  max: maxMs > 0 ? maxMs : 1.0,
                  onChanged: maxMs > 0 && !session.loading
                      ? (value) => setState(() => _dragMs = value)
                      : null,
                  onChangeEnd: maxMs > 0 && !session.loading
                      ? (value) {
                          setState(() => _dragMs = null);
                          unawaited(
                            session.seek(
                              Duration(milliseconds: value.round()),
                            ),
                          );
                        }
                      : null,
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        formatMusicDuration(currentMs.round()),
                        style: TextStyle(
                          fontSize: 12,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                      Text(
                        formatMusicDuration(maxMs.round()),
                        style: TextStyle(
                          fontSize: 12,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 4),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton(
                      tooltip: session.playMode.label,
                      onPressed: session.cyclePlayMode,
                      icon: Icon(_modeIcon(session.playMode)),
                    ),
                    IconButton(
                      tooltip: '上一首',
                      onPressed: session.queue.length > 1 && !session.loading
                          ? () => unawaited(session.previous())
                          : null,
                      icon: const Icon(Icons.skip_previous_rounded),
                    ),
                    IconButton.filled(
                      tooltip: session.playing ? '暂停' : '播放',
                      iconSize: 36,
                      onPressed: session.loading
                          ? null
                          : () => unawaited(session.toggle()),
                      icon: Icon(
                        session.playing
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                      ),
                    ),
                    IconButton(
                      tooltip: '下一首',
                      onPressed: session.queue.length > 1 && !session.loading
                          ? () => unawaited(session.next())
                          : null,
                      icon: const Icon(Icons.skip_next_rounded),
                    ),
                  ],
                ),
                if (session.currentSourceName.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      '音源：${session.currentSourceName}',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 11,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                const SizedBox(height: 18),
                const Divider(),
                const SizedBox(height: 6),
                Text(
                  '歌词',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                if (session.lyrics.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(
                      '暂无歌词',
                      style: TextStyle(color: colors.onSurfaceVariant),
                    ),
                  )
                else
                  for (var index = 0; index < session.lyrics.length; index++)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: Text(
                        session.lyrics[index].text,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 15,
                          height: 1.45,
                          fontWeight: index == lyricIndex
                              ? FontWeight.w700
                              : FontWeight.w400,
                          color: index == lyricIndex
                              ? colors.primary
                              : colors.onSurfaceVariant,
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
