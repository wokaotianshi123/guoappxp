import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../music/music_models.dart';
import '../../music/music_player.dart';
import '../widgets/status_view.dart';
import 'music_actions.dart';
import 'music_download_ui.dart';
import 'music_quality_ui.dart';
import 'music_widgets.dart';

class MusicPlayerPage extends StatefulWidget {
  const MusicPlayerPage({super.key});

  @override
  State<MusicPlayerPage> createState() => _MusicPlayerPageState();
}

class _MusicPlayerPageState extends State<MusicPlayerPage> {
  double? _dragMs;
  final _lyricScroll = ScrollController();
  final _activeLyricKey = GlobalKey();
  List<MusicLyricLine>? _lastLyrics;
  int _lastScrolledLyric = -1;

  @override
  void dispose() {
    _lyricScroll.dispose();
    super.dispose();
  }

  Future<void> _chooseQuality() async {
    final session = MusicPlayerSession.instance;
    final selected = await showMusicQualityPicker(
      context,
      title: '播放音质',
      current: session.quality,
      options: session.availableQualities,
    );
    if (!mounted || selected == null || selected == session.quality) return;
    await session.setQuality(selected);
    if (!mounted) return;
    if (session.error case final error?) {
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text('切换音质失败：$error')));
    }
  }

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
        final repository = session.activeRepository;
        final maxMs =
            (session.duration.inMilliseconds > 0
                    ? session.duration.inMilliseconds
                    : song.durationMs)
                .toDouble();
        final currentMs =
            (_dragMs ?? session.position.inMilliseconds.toDouble())
                .clamp(0.0, maxMs <= 0 ? 0.0 : maxMs)
                .toDouble();
        final lyrics = session.lyrics;
        final lyricIndex = session.lyricIndex;
        final activeLyric = lyrics.isEmpty
            ? -1
            : (lyricIndex < 0 ? 0 : math.min(lyricIndex, lyrics.length - 1));
        if (!identical(lyrics, _lastLyrics)) {
          _lastLyrics = lyrics;
          _lastScrolledLyric = -1;
        }
        if (activeLyric >= 0 && activeLyric != _lastScrolledLyric) {
          _lastScrolledLyric = activeLyric;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            final target = _activeLyricKey.currentContext;
            if (target == null) return;
            Scrollable.ensureVisible(
              target,
              alignment: .5,
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOut,
            );
          });
        }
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
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
              child: Column(
                children: [
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, box) {
                        final coverSize = math
                            .min(box.maxWidth * .36, box.maxHeight * .64)
                            .clamp(84.0, 300.0)
                            .toDouble();
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(
                              flex: 5,
                              child: Center(
                                child: SingleChildScrollView(
                                  padding: const EdgeInsets.only(right: 10),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      MusicArtwork(
                                        url: session.cover,
                                        size: coverSize,
                                        radius: 24,
                                      ),
                                      const SizedBox(height: 12),
                                      Text(
                                        song.name,
                                        textAlign: TextAlign.center,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: Theme.of(context)
                                            .textTheme
                                            .titleMedium
                                            ?.copyWith(
                                              fontWeight: FontWeight.w700,
                                            ),
                                      ),
                                      if (song.artists.isNotEmpty)
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            top: 6,
                                          ),
                                          child: Text(
                                            song.artists,
                                            textAlign: TextAlign.center,
                                            style: TextStyle(
                                              color: colors.onSurfaceVariant,
                                            ),
                                          ),
                                        ),
                                      if (song.album.isNotEmpty)
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            top: 3,
                                          ),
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
                                          padding: EdgeInsets.symmetric(
                                            vertical: 12,
                                          ),
                                          child: LinearProgressIndicator(),
                                        ),
                                      if (session.error case final error?)
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            top: 10,
                                          ),
                                          child: Text(
                                            '播放失败：$error',
                                            textAlign: TextAlign.center,
                                            style: TextStyle(
                                              color: colors.error,
                                              fontSize: 12,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              flex: 6,
                              child: lyrics.isEmpty
                                  ? Center(
                                      child: Text(
                                        '暂无歌词',
                                        style: TextStyle(
                                          color: colors.onSurfaceVariant,
                                        ),
                                      ),
                                    )
                                  : Scrollbar(
                                      controller: _lyricScroll,
                                      child: SingleChildScrollView(
                                        controller: _lyricScroll,
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 22,
                                        ),
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            for (
                                              var index = 0;
                                              index < lyrics.length;
                                              index++
                                            )
                                              GestureDetector(
                                                key: index == activeLyric
                                                    ? _activeLyricKey
                                                    : null,
                                                behavior:
                                                    HitTestBehavior.opaque,
                                                onTap: () => unawaited(
                                                  session.seek(
                                                    lyrics[index].time,
                                                  ),
                                                ),
                                                child: Padding(
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                        vertical: 6,
                                                      ),
                                                  child: Text(
                                                    lyrics[index].text,
                                                    style: TextStyle(
                                                      fontSize:
                                                          index == activeLyric
                                                          ? 16
                                                          : 14,
                                                      height: 1.35,
                                                      fontWeight:
                                                          index == activeLyric
                                                          ? FontWeight.w700
                                                          : FontWeight.w400,
                                                      color:
                                                          index == activeLyric
                                                          ? colors.primary
                                                          : colors
                                                                .onSurfaceVariant,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                    ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 6),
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
                  const SizedBox(height: 2),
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
                      MusicDownloadButton(
                        repository: repository,
                        store: store,
                        song: song,
                      ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Wrap(
                      alignment: WrapAlignment.center,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      children: [
                        TextButton.icon(
                          onPressed: () => unawaited(_chooseQuality()),
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            minimumSize: const Size(0, 30),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          icon: const Icon(Icons.graphic_eq_rounded, size: 16),
                          label: Text(
                            '音质 ${musicQualityLabel(session.quality)}',
                          ),
                        ),
                        if (session.currentSourceName.isNotEmpty)
                          Text(
                            '音源：${session.currentSourceName}',
                            style: TextStyle(
                              fontSize: 11,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
