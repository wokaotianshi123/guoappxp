import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../music/music_models.dart';
import '../../music/music_player.dart';
import '../app_scope.dart';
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
  late final PageController _coverPager;
  MusicCoverDisplayMode _coverMode = MusicCoverDisplayMode.coverAndLyrics;

  @override
  void initState() {
    super.initState();
    _coverMode =
        MusicPlayerSession.instance.activeStore?.coverDisplayMode ??
        MusicCoverDisplayMode.coverAndLyrics;
    _coverPager = PageController(
      initialPage: _coverMode == MusicCoverDisplayMode.coverOnly ? 0 : 1,
    );
  }

  @override
  void dispose() {
    _lyricScroll.dispose();
    _coverPager.dispose();
    super.dispose();
  }

  bool get _isPhone => AppScope.formFactorOf(context) == FormFactor.phone;

  Future<void> _toggleCoverMode() async {
    final next = _coverMode == MusicCoverDisplayMode.coverOnly
        ? MusicCoverDisplayMode.coverAndLyrics
        : MusicCoverDisplayMode.coverOnly;
    setState(() => _coverMode = next);
    await MusicPlayerSession.instance.activeStore?.setCoverDisplayMode(next);
    if (!mounted || !_isPhone || !_coverPager.hasClients) return;
    await _coverPager.animateToPage(
      next == MusicCoverDisplayMode.coverOnly ? 0 : 1,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  void _onCoverPageChanged(int page) {
    final next = page == 0
        ? MusicCoverDisplayMode.coverOnly
        : MusicCoverDisplayMode.coverAndLyrics;
    if (next == _coverMode) return;
    setState(() => _coverMode = next);
    unawaited(
      MusicPlayerSession.instance.activeStore?.setCoverDisplayMode(next),
    );
  }

  Widget _mainArea(
    BuildContext context,
    MusicPlayerSession session,
    MusicSong song,
    List<MusicLyricLine> lyrics,
    int activeLyric,
    ColorScheme colors,
  ) {
    final cover = _coverOnlyPage(context, session, song, colors);
    final combined = _combinedPage(
      context,
      session,
      song,
      lyrics,
      activeLyric,
      colors,
    );
    if (_isPhone) {
      return PageView(
        controller: _coverPager,
        onPageChanged: _onCoverPageChanged,
        allowImplicitScrolling: true,
        children: [cover, combined],
      );
    }
    return _coverMode == MusicCoverDisplayMode.coverOnly ? cover : combined;
  }

  Widget _coverOnlyPage(
    BuildContext context,
    MusicPlayerSession session,
    MusicSong song,
    ColorScheme colors,
  ) {
    return LayoutBuilder(
      builder: (context, box) {
        final coverSize = math
            .min(box.maxWidth * .62, box.maxHeight * .58)
            .clamp(110.0, 360.0)
            .toDouble();
        return Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: _coverInfo(context, session, song, colors, coverSize),
          ),
        );
      },
    );
  }

  Widget _combinedPage(
    BuildContext context,
    MusicPlayerSession session,
    MusicSong song,
    List<MusicLyricLine> lyrics,
    int activeLyric,
    ColorScheme colors,
  ) {
    return LayoutBuilder(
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
                  child: _coverInfo(context, session, song, colors, coverSize),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 6,
              child: _lyricsPanel(
                context,
                session,
                lyrics,
                activeLyric,
                colors,
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _coverInfo(
    BuildContext context,
    MusicPlayerSession session,
    MusicSong song,
    ColorScheme colors,
    double coverSize,
  ) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        MusicArtwork(url: session.cover, size: coverSize, radius: 24),
        const SizedBox(height: 12),
        Text(
          song.name,
          textAlign: TextAlign.center,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.titleMedium
              ?.copyWith(fontWeight: FontWeight.w700),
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
              style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
            ),
          ),
        if (session.loading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: LinearProgressIndicator(),
          ),
        if (session.error case final error?)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(
              '播放失败：$error',
              textAlign: TextAlign.center,
              style: TextStyle(color: colors.error, fontSize: 12),
            ),
          ),
      ],
    );
  }

  Widget _lyricsPanel(
    BuildContext context,
    MusicPlayerSession session,
    List<MusicLyricLine> lyrics,
    int activeLyric,
    ColorScheme colors,
  ) {
    if (lyrics.isEmpty) {
      return Center(
        child: Text('暂无歌词', style: TextStyle(color: colors.onSurfaceVariant)),
      );
    }
    return Scrollbar(
      controller: _lyricScroll,
      child: SingleChildScrollView(
        controller: _lyricScroll,
        padding: const EdgeInsets.symmetric(vertical: 22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var index = 0; index < lyrics.length; index++)
              GestureDetector(
                key: index == activeLyric ? _activeLyricKey : null,
                behavior: HitTestBehavior.opaque,
                onTap: () => unawaited(session.seek(lyrics[index].time)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Text(
                    lyrics[index].text,
                    style: TextStyle(
                      fontSize: index == activeLyric ? 16 : 14,
                      height: 1.35,
                      fontWeight: index == activeLyric
                          ? FontWeight.w700
                          : FontWeight.w400,
                      color: index == activeLyric
                          ? colors.primary
                          : colors.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _chooseSource() async {
    final session = MusicPlayerSession.instance;
    final store = session.activeStore;
    final sources = store?.lxSources ?? const [];
    if (sources.isEmpty) {
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(const SnackBar(content: Text('还没有可用音源，请先在音源页导入')));
      return;
    }
    final selected = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        final mode = store!.sourceSwitchMode;
        final colors = Theme.of(dialogContext).colorScheme;
        return AlertDialog(
          title: const Text('选择播放音源'),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '当前模式：${mode.label} · '
                    '${mode == MusicSourceSwitchMode.rotate ? '选中后优先尝试，失败仍会轮动' : '只使用选中的音源'}',
                    style: TextStyle(
                      fontSize: 12,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 6),
                  for (final source in sources)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        source.id == session.currentSourceId
                            ? Icons.radio_button_checked_rounded
                            : Icons.radio_button_unchecked_rounded,
                        color: source.id == session.currentSourceId
                            ? colors.primary
                            : null,
                      ),
                      title: Text(
                        source.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        source.platformsLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11),
                      ),
                      onTap: () => Navigator.pop(dialogContext, source.id),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('取消'),
            ),
          ],
        );
      },
    );
    if (!mounted || selected == null) return;
    await session.selectSource(selected);
    if (!mounted) return;
    if (session.error case final error?) {
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text('音源解析失败：$error')));
    }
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
            if (target == null) {
              _lastScrolledLyric = -1;
              return;
            }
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
                    child: _mainArea(
                      context,
                      session,
                      song,
                      lyrics,
                      activeLyric,
                      colors,
                    ),
                  ),
                  const SizedBox(height: 6),
                  MediaQuery(
                    data: MediaQuery.of(context)
                        .copyWith(navigationMode: NavigationMode.directional),
                    child: Slider(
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
                          onPressed: () => unawaited(_toggleCoverMode()),
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            minimumSize: const Size(0, 30),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          icon: Icon(
                            _coverMode == MusicCoverDisplayMode.coverOnly
                                ? Icons.lyrics_outlined
                                : Icons.image_outlined,
                            size: 16,
                          ),
                          label: Text('封面：${_coverMode.label}'),
                        ),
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
                        TextButton.icon(
                          onPressed: () => unawaited(_chooseSource()),
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            minimumSize: const Size(0, 30),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          icon: const Icon(Icons.swap_horiz_rounded, size: 16),
                          label: Text(
                            '音源：${session.currentSourceName.isEmpty ? '选择' : session.currentSourceName}',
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
