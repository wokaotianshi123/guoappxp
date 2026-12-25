import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

import '../core_bridge.dart';
import 'lx_music.dart';
import 'music_lyric.dart';
import 'music_models.dart';
import 'music_store.dart';

enum MusicPlayMode {
  listLoop('列表循环'),
  singleLoop('单曲循环'),
  shuffle('随机播放');

  const MusicPlayMode(this.label);
  final String label;
}

class MusicLyricLine {
  const MusicLyricLine(this.time, this.text);
  final Duration time;
  final String text;
}

List<MusicLyricLine> parseLrc(String source) {
  final lines = <MusicLyricLine>[];
  final tag = RegExp(r'\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]');
  for (final raw in source.split(RegExp(r'\r?\n'))) {
    final matches = tag.allMatches(raw);
    if (matches.isEmpty) continue;
    final text = raw.replaceAll(tag, '').trim();
    if (text.isEmpty) continue;
    for (final match in matches) {
      final minutes = int.tryParse(match.group(1) ?? '') ?? 0;
      final seconds = int.tryParse(match.group(2) ?? '') ?? 0;
      final fraction = match.group(3) ?? '';
      final milliseconds = switch (fraction.length) {
        0 => 0,
        1 => (int.tryParse(fraction) ?? 0) * 100,
        2 => (int.tryParse(fraction) ?? 0) * 10,
        _ => int.tryParse(fraction.substring(0, 3)) ?? 0,
      };
      lines.add(
        MusicLyricLine(
          Duration(
            minutes: minutes,
            seconds: seconds,
            milliseconds: milliseconds,
          ),
          text,
        ),
      );
    }
  }
  lines.sort((a, b) => a.time.compareTo(b.time));
  if (lines.isEmpty && source.trim().isNotEmpty) {
    return [MusicLyricLine(Duration.zero, source.trim())];
  }
  return lines;
}

/// 全应用唯一的听歌播放会话。离开听歌页面后声音继续播放，迷你播放条和
/// 播放页共用同一个实例；切换歌曲时用 generation 丢弃已经过期的取流结果。
class MusicPlayerSession extends ChangeNotifier {
  MusicPlayerSession._();

  static final MusicPlayerSession instance = MusicPlayerSession._();

  @visibleForTesting
  static Player Function()? debugPlayerFactory;

  Player? _player;
  final List<StreamSubscription<Object?>> _subs = [];
  AppRepository? _repository;
  MusicStore? _store;
  LxMusicService? _lx;
  String _sourceOverrideId = '';
  int _generation = 0;
  bool _handledEnd = false;

  MusicSong? current;
  List<MusicSong> queue = const [];
  int index = -1;
  bool playing = false;
  bool loading = false;
  bool ready = false;
  String? error;

  /// 实际解析出播放地址的音源名称，以及脚本补充的封面（平台搜索没给封面时）。
  String currentSourceName = '';
  String currentSourceId = '';
  String coverOverride = '';
  List<MusicLyricLine> lyrics = const [];
  Duration position = Duration.zero;
  Duration duration = Duration.zero;
  MusicPlayMode playMode = MusicPlayMode.listLoop;

  /// 用户选择的优先音质。未选择的音源或不支持的歌曲会在解析时自动降级。
  String _quality = '128k';
  String get quality => _quality;

  List<String> get availableQualities {
    final store = _store;
    final song = current;
    if (store == null || song == null) {
      return List<String>.of(musicQualityOrder);
    }
    return LxMusicService.availableQualities(store.lxSources, song.platform);
  }

  String get cover =>
      coverOverride.isNotEmpty ? coverOverride : (current?.cover ?? '');

  /// 当前播放所属的听歌数据，供播放页保存到歌单。
  MusicStore? get activeStore => _store;

  /// 当前播放所用的仓库，供播放页发起下载。
  AppRepository? get activeRepository => _repository;

  int get lyricIndex {
    if (lyrics.isEmpty) return -1;
    var found = -1;
    for (var index = 0; index < lyrics.length; index++) {
      if (lyrics[index].time > position) break;
      found = index;
    }
    return found;
  }

  Player get player {
    final existing = _player;
    if (existing != null) return existing;
    final created = debugPlayerFactory?.call() ?? Player();
    _player = created;
    _subs
      ..add(
        created.stream.position.listen((value) {
          if (current == null) return;
          position = value;
          notifyListeners();
        }),
      )
      ..add(
        created.stream.duration.listen((value) {
          if (current == null) return;
          duration = value;
          notifyListeners();
        }),
      )
      ..add(
        created.stream.playing.listen((value) {
          playing = value;
          notifyListeners();
        }),
      )
      ..add(
        created.stream.completed.listen((done) {
          if (done) unawaited(_completed());
        }),
      )
      ..add(
        created.stream.error.listen((value) {
          if (current == null) return;
          loading = false;
          ready = false;
          error = value.toString();
          notifyListeners();
        }),
      );
    return created;
  }

  Future<void> start({
    required AppRepository repository,
    required MusicStore store,
    required MusicSong song,
    List<MusicSong>? queue,
  }) async {
    final list = List<MusicSong>.of(
      queue == null || queue.isEmpty ? [song] : queue,
    );
    var target = list.indexWhere((item) => item.id == song.id);
    if (target < 0) {
      list.insert(0, song);
      target = 0;
    }
    if (!identical(_repository, repository) || _lx == null) {
      _lx?.dispose();
      _lx = LxMusicService(repository);
    }
    _repository = repository;
    _store = store;
    _quality = store.musicQuality;
    this.queue = list;
    index = target;
    if (current?.id == song.id && ready) {
      if (!player.state.playing) await player.play();
      notifyListeners();
      return;
    }
    await _open(song);
  }

  Future<void> _open(MusicSong song, {Duration? startAt, bool? play}) async {
    final generation = ++_generation;
    _handledEnd = true;
    current = song;
    ready = false;
    loading = true;
    error = null;
    position = startAt ?? Duration.zero;
    duration = Duration(milliseconds: song.durationMs);
    lyrics = const [];
    currentSourceName = '';
    currentSourceId = '';
    coverOverride = song.cover;
    notifyListeners();
    final existing = _player;
    if (existing != null) unawaited(existing.pause());
    try {
      final lx = _lx;
      final store = _store;
      if (lx == null || store == null) {
        throw MusicFailure('听歌播放器尚未准备好');
      }
      final preferredSourceId = _sourceOverrideId;
      _sourceOverrideId = '';
      final localPath = song.localPath;
      if (song.isLocal && localPath != null && localPath.isNotEmpty) {
        await player.open(
          Media(Uri.file(localPath).toString()),
          play: play ?? true,
        );
        if (generation != _generation) return;
        loading = false;
        ready = true;
        _handledEnd = false;
        currentSourceName = '本地文件';
        currentSourceId = '';
        notifyListeners();
        unawaited(store.remember(song));
        return;
      }
      final resolution = await lx.resolveStream(
        sources: store.sourcesForPlayback(
          song.platform,
          preferredSourceId: preferredSourceId.isEmpty
              ? null
              : preferredSourceId,
        ),
        song: song,
        quality: _quality,
      );
      if (generation != _generation) return;
      final stream = resolution.stream;
      await player.open(
        Media(
          stream.url,
          httpHeaders: stream.headers.isEmpty ? null : stream.headers,
        ),
        play: play ?? true,
      );
      if (generation != _generation) return;
      if (startAt != null && startAt > Duration.zero) {
        await player.seek(startAt);
        if (generation != _generation) return;
      }
      loading = false;
      ready = true;
      _handledEnd = false;
      currentSourceName = resolution.source.name;
      currentSourceId = resolution.source.id;
      notifyListeners();
      await store.rememberSourceSuccess(song.platform, resolution.source.id);
      unawaited(store.remember(song));
      unawaited(_loadExtras(song, resolution.source, generation));
    } catch (failure) {
      if (generation != _generation) return;
      loading = false;
      ready = false;
      error = '$failure';
      notifyListeners();
    }
  }

  Future<void> _loadExtras(
    MusicSong song,
    LxMusicSource source,
    int generation,
  ) async {
    final lx = _lx;
    if (lx == null) return;
    if (song.cover.isEmpty) {
      try {
        final picture = await lx.picture(
          source: source,
          song: song,
          quality: _quality,
        );
        if (generation == _generation && picture.isNotEmpty) {
          coverOverride = picture;
          notifyListeners();
        }
      } catch (_) {
        // 封面取不到时保留默认封面，不影响播放。
      }
    }
    // 平台歌词接口是首选；落雪音源脚本的 lyric 动作只在平台取不到时兜底，
    // 因为多数音源脚本只实现了 musicUrl，不实现 lyric。
    try {
      final lyricService = MusicLyricService();
      String text;
      try {
        text = await lyricService.fetch(song);
      } finally {
        lyricService.dispose();
      }
      if (generation != _generation) return;
      final parsed = parseLrc(text);
      if (parsed.isNotEmpty) {
        lyrics = parsed;
        notifyListeners();
        return;
      }
    } catch (_) {
      // 继续尝试音源脚本的 lyric 动作。
    }
    try {
      final text = await lx.lyric(
        source: source,
        song: song,
        quality: _quality,
      );
      if (generation != _generation) return;
      lyrics = parseLrc(text);
      notifyListeners();
    } catch (_) {
      // 歌词失败只显示「暂无歌词」。
    }
  }

  Future<void> setQuality(String value) async {
    if (!musicQualityOrder.contains(value) || value == _quality) return;
    final song = current;
    final wasPlaying = _player?.state.playing ?? false;
    final at = position;
    _quality = value;
    await _store?.setMusicQuality(value);
    notifyListeners();
    if (song == null) return;
    await _open(song, startAt: at, play: wasPlaying);
  }

  /// 播放页快捷选源：明确选择后重新解析当前歌曲；手动模式下只使用它，
  /// 轮动模式下它作为本次播放优先源，失败后仍会按轮动规则继续尝试。
  Future<void> selectSource(String sourceId) async {
    final store = _store;
    final id = sourceId.trim();
    if (store == null || id.isEmpty) return;
    await store.setManualSourceId(id);
    _sourceOverrideId = id;
    final song = current;
    if (song == null) {
      notifyListeners();
      return;
    }
    final wasPlaying = _player?.state.playing ?? false;
    final at = position;
    await _open(song, startAt: at, play: wasPlaying);
  }

  Future<void> toggle() async {
    if (current == null || loading) return;
    if (!ready) {
      await _open(current!);
      return;
    }
    if (player.state.playing) {
      await player.pause();
    } else {
      await player.play();
    }
  }

  Future<void> seek(Duration value) async {
    if (current == null) return;
    await player.seek(value);
  }

  Future<void> next() => _advance(1, manual: true);

  Future<void> previous() => _advance(-1, manual: true);

  Future<void> _advance(int delta, {required bool manual}) async {
    if (current == null || queue.isEmpty) return;
    if (!manual && playMode == MusicPlayMode.singleLoop) {
      await player.seek(Duration.zero);
      await player.play();
      _handledEnd = false;
      return;
    }
    var target = index;
    if (queue.length == 1) {
      target = 0;
    } else if (playMode == MusicPlayMode.shuffle) {
      target = math.Random().nextInt(queue.length - 1);
      if (target >= index) target++;
    } else {
      target = (index + delta) % queue.length;
      if (target < 0) target += queue.length;
    }
    index = target;
    await _open(queue[target]);
  }

  Future<void> _completed() async {
    if (_handledEnd || !ready || current == null) return;
    _handledEnd = true;
    if (queue.length <= 1 && playMode == MusicPlayMode.singleLoop) {
      await player.seek(Duration.zero);
      await player.play();
      _handledEnd = false;
      return;
    }
    await _advance(1, manual: false);
  }

  void cyclePlayMode() {
    playMode = switch (playMode) {
      MusicPlayMode.listLoop => MusicPlayMode.singleLoop,
      MusicPlayMode.singleLoop => MusicPlayMode.shuffle,
      MusicPlayMode.shuffle => MusicPlayMode.listLoop,
    };
    notifyListeners();
  }

  Future<void> stop() async {
    _generation++;
    _handledEnd = true;
    await _player?.stop();
    current = null;
    queue = const [];
    index = -1;
    playing = false;
    loading = false;
    ready = false;
    error = null;
    currentSourceName = '';
    currentSourceId = '';
    coverOverride = '';
    lyrics = const [];
    position = Duration.zero;
    duration = Duration.zero;
    notifyListeners();
  }
}
