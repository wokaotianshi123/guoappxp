import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../local_store.dart';
import 'music_models.dart';

/// 听歌本机数据：歌单、最近播放、落雪音源脚本。
///
/// 歌单和最近播放按当前用户隔离；音源脚本是全应用共享的管理员配置，和
/// 落雪音乐的「音源」概念一致，不随用户切换重复导入。
class MusicStore extends ChangeNotifier {
  MusicStore(this.preferences, this.profileId, {this.onSyncChanged});

  final SharedPreferences preferences;
  final String profileId;
  final void Function(SyncChange change)? onSyncChanged;
  final List<MusicPlaylist> _playlists = [];
  final List<MusicSong> _recent = [];
  final List<MusicSong> _localSongs = [];
  final List<LxMusicSource> _lxSources = [];
  bool _ready = false;

  bool get ready => _ready;
  List<MusicPlaylist> get playlists => List.unmodifiable(_playlists);
  List<MusicSong> get recent => List.unmodifiable(_recent);
  List<MusicSong> get localSongs => List.unmodifiable(_localSongs);
  List<LxMusicSource> get lxSources => List.unmodifiable(_lxSources);

  /// 听歌优先音质（128k / 320k / flac / flac24bit），在播放器和批量下载里
  /// 都能重新选择；这里保存用户最后一次选定的播放音质。
  String get musicQuality {
    final value = preferences.getString('music.quality');
    if (value != null && musicQualityOrder.contains(value)) return value;
    return '128k';
  }

  Future<void> setMusicQuality(String value) async {
    if (!musicQualityOrder.contains(value) || musicQuality == value) return;
    await preferences.setString('music.quality', value);
    await _touchSettings();
    notifyListeners();
    _sync(SyncChange.edit);
  }

  MusicCoverDisplayMode get coverDisplayMode =>
      parseMusicCoverDisplayMode(preferences.getString('music.cover.mode'));

  Future<void> setCoverDisplayMode(MusicCoverDisplayMode mode) async {
    if (mode == coverDisplayMode) return;
    await preferences.setString('music.cover.mode', mode.name);
    await _touchSettings();
    notifyListeners();
    _sync(SyncChange.edit);
  }

  MusicSourceSwitchMode get sourceSwitchMode =>
      parseMusicSourceSwitchMode(preferences.getString('music.source.mode'));

  Future<void> setSourceSwitchMode(MusicSourceSwitchMode mode) async {
    if (mode == sourceSwitchMode) return;
    await preferences.setString('music.source.mode', mode.name);
    if (mode == MusicSourceSwitchMode.manual &&
        (preferences.getString('music.source.manual')?.trim().isEmpty ??
            true) &&
        _lxSources.isNotEmpty) {
      await preferences.setString('music.source.manual', _lxSources.first.id);
    }
    await _touchSettings();
    notifyListeners();
    _sync(SyncChange.edit);
  }

  /// 手动模式下使用的音源；未显式选择时使用列表第一个，避免切到手动后没有源。
  String get manualSourceId {
    final value = preferences.getString('music.source.manual')?.trim() ?? '';
    if (value.isNotEmpty) return value;
    return _lxSources.isEmpty ? '' : _lxSources.first.id;
  }

  Future<void> setManualSourceId(String value) async {
    final id = value.trim();
    if (id.isEmpty) return;
    if ((preferences.getString('music.source.manual')?.trim() ?? '') == id) {
      return;
    }
    await preferences.setString('music.source.manual', id);
    await _touchSettings();
    notifyListeners();
    _sync(SyncChange.edit);
  }

  int get settingsUpdatedAt => preferences.getInt('music.sync.settingsAt') ?? 0;

  Future<void> _touchSettings() async {
    try {
      await preferences.setInt(
        'music.sync.settingsAt',
        DateTime.now().millisecondsSinceEpoch,
      );
    } catch (_) {}
  }

  List<String> successfulSources(MusicPlatform platform) =>
      List.unmodifiable(_readSourceSuccess()[platform.id] ?? const []);

  Map<String, List<String>> _readSourceSuccess() {
    final raw = preferences.getString('music.source.success');
    if (raw == null || raw.isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const {};
      final result = <String, List<String>>{};
      for (final entry in decoded.entries) {
        final value = entry.value;
        if (value is! List) continue;
        final list = [
          for (final item in value)
            if (item is String && item.trim().isNotEmpty) item.trim(),
        ];
        if (list.isNotEmpty) result['${entry.key}'] = list;
      }
      return result;
    } catch (_) {
      return const {};
    }
  }

  Future<void> rememberSourceSuccess(
    MusicPlatform platform,
    String sourceId,
  ) async {
    final id = sourceId.trim();
    if (id.isEmpty) return;
    final map = <String, List<String>>{
      for (final entry in _readSourceSuccess().entries)
        entry.key: List<String>.of(entry.value),
    };
    final list = map[platform.id] ?? <String>[];
    if (list.isNotEmpty && list.first == id) return;
    list
      ..remove(id)
      ..insert(0, id);
    if (list.length > 24) list.removeRange(24, list.length);
    map[platform.id] = list;
    try {
      await preferences.setString('music.source.success', jsonEncode(map));
      notifyListeners();
      _sync(SyncChange.deferred);
    } catch (_) {}
  }

  /// 播放（以及下载）实际应从哪些音源取流。手动模式固定用选中的源；
  /// 轮动模式优先手动指定 / 最近成功 / 其它已导入音源。
  List<LxMusicSource> sourcesForPlayback(
    MusicPlatform platform, {
    String? preferredSourceId,
  }) {
    final all = _lxSources;
    if (all.isEmpty) return const [];
    if (sourceSwitchMode == MusicSourceSwitchMode.manual) {
      final wanted = (preferredSourceId?.trim().isNotEmpty ?? false)
          ? preferredSourceId!.trim()
          : manualSourceId;
      final match = all.where((source) => source.id == wanted).firstOrNull;
      return [match ?? all.first];
    }
    final ordered = <LxMusicSource>[];
    final seen = <String>{};
    void addId(String? id) {
      final value = id?.trim() ?? '';
      if (value.isEmpty || !seen.add(value)) return;
      final match = all.where((source) => source.id == value).firstOrNull;
      if (match != null) ordered.add(match);
    }

    addId(preferredSourceId);
    for (final id in successfulSources(platform)) {
      addId(id);
    }
    for (final source in all) {
      addId(source.id);
    }
    return ordered;
  }

  void _sync(SyncChange change) => onSyncChanged?.call(change);

  String _scope(String key) =>
      profileId == 'default' ? key : 'profile.$profileId.$key';

  void load() {
    _playlists
      ..clear()
      ..addAll(_readPlaylists(_scope('music.playlists')));
    _recent
      ..clear()
      ..addAll(_readSongs(_scope('music.recent')));
    _localSongs
      ..clear()
      ..addAll(_readSongs(_scope('music.local')));
    _lxSources
      ..clear()
      ..addAll(_readSources());
    _ready = true;
    notifyListeners();
  }

  Future<MusicPlaylist> createPlaylist(String name) async {
    final clean = name.trim();
    final playlist = MusicPlaylist(
      id: 'playlist:${DateTime.now().microsecondsSinceEpoch}',
      name: clean.isEmpty ? '未命名歌单' : clean,
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );
    _playlists.insert(0, playlist);
    notifyListeners();
    await _writePlaylists();
    _sync(SyncChange.edit);
    return playlist;
  }

  Future<bool> addToPlaylist(String playlistId, MusicSong song) async {
    final playlist = _playlist(playlistId);
    if (playlist == null) return false;
    if (playlist.contains(song.id)) return false;
    playlist.songs.add(song);
    notifyListeners();
    await _writePlaylists();
    _sync(SyncChange.edit);
    return true;
  }

  Future<bool> removeFromPlaylist(String playlistId, String songId) async {
    final playlist = _playlist(playlistId);
    if (playlist == null) return false;
    final before = playlist.songs.length;
    playlist.songs.removeWhere((song) => song.id == songId);
    if (playlist.songs.length == before) return false;
    notifyListeners();
    await _writePlaylists();
    _sync(SyncChange.edit);
    return true;
  }

  Future<bool> renamePlaylist(String playlistId, String name) async {
    final playlist = _playlist(playlistId);
    final clean = name.trim();
    if (playlist == null || clean.isEmpty) return false;
    playlist.name = clean;
    notifyListeners();
    await _writePlaylists();
    _sync(SyncChange.edit);
    return true;
  }

  Future<bool> removePlaylist(String playlistId) async {
    final before = _playlists.length;
    _playlists.removeWhere((playlist) => playlist.id == playlistId);
    if (_playlists.length == before) return false;
    notifyListeners();
    await _writePlaylists();
    _sync(SyncChange.edit);
    return true;
  }

  Future<void> remember(MusicSong song) async {
    _recent.removeWhere((item) => item.id == song.id);
    _recent.insert(0, song);
    if (_recent.length > 60) _recent.removeRange(60, _recent.length);
    notifyListeners();
    await _write(_scope('music.recent'), [
      for (final item in _recent) item.toJson(),
    ]);
    _sync(SyncChange.deferred);
  }

  Future<void> clearRecent() async {
    _recent.clear();
    notifyListeners();
    await _write(_scope('music.recent'), const <Object?>[]);
    _sync(SyncChange.deferred);
  }

  Future<int> addLocalSongs(Iterable<MusicSong> songs) async {
    var added = 0;
    for (final song in songs) {
      final path = song.localPath;
      if (!song.isLocal || path == null || path.isEmpty) continue;
      if (_localSongs.any((item) => item.localPath == path)) continue;
      _localSongs.add(song);
      added++;
    }
    if (added > 0) {
      notifyListeners();
      await _write(_scope('music.local'), [
        for (final item in _localSongs) item.toJson(),
      ]);
      _sync(SyncChange.deferred);
    }
    return added;
  }

  Future<bool> removeLocalSong(String path) async {
    final before = _localSongs.length;
    _localSongs.removeWhere((item) => item.localPath == path);
    if (_localSongs.length == before) return false;
    notifyListeners();
    await _write(_scope('music.local'), [
      for (final item in _localSongs) item.toJson(),
    ]);
    _sync(SyncChange.deferred);
    return true;
  }

  Future<void> saveLxSource(LxMusicSource source) async {
    _lxSources.removeWhere((item) => item.id == source.id);
    _lxSources.insert(0, source);
    notifyListeners();
    await _writeSources();
    await _touchSettings();
    _sync(SyncChange.edit);
  }

  Future<bool> removeLxSource(String id) async {
    final before = _lxSources.length;
    _lxSources.removeWhere((item) => item.id == id);
    if (_lxSources.length == before) return false;
    notifyListeners();
    await _writeSources();
    await _touchSettings();
    _sync(SyncChange.edit);
    return true;
  }

  MusicPlaylist? _playlist(String id) {
    for (final playlist in _playlists) {
      if (playlist.id == id) return playlist;
    }
    return null;
  }

  Future<void> _writePlaylists() => _write(_scope('music.playlists'), [
    for (final playlist in _playlists) playlist.toJson(),
  ]);

  Future<void> _writeSources() => _write('music.lx.sources', [
    for (final source in _lxSources) source.toJson(),
  ]);

  List<MusicPlaylist> _readPlaylists(String key) {
    final raw = preferences.getString(key);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return [
        for (final row in decoded)
          if (MusicPlaylist.fromJson(row) case final playlist?) playlist,
      ];
    } catch (_) {
      return const [];
    }
  }

  List<MusicSong> _readSongs(String key) {
    final raw = preferences.getString(key);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return [
        for (final row in decoded)
          if (MusicSong.fromJson(row) case final song?) song,
      ];
    } catch (_) {
      return const [];
    }
  }

  List<LxMusicSource> _readSources() {
    final raw = preferences.getString('music.lx.sources');
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return [
        for (final row in decoded)
          if (LxMusicSource.fromJson(row) case final source?) source,
      ];
    } catch (_) {
      return const [];
    }
  }

  Future<void> _write(String key, Object value) async {
    try {
      await preferences.setString(key, jsonEncode(value));
    } catch (_) {
      // 听歌数据写入失败不应当阻断播放；下次变更会再写一次。
    }
  }
}

MusicStore? _shared;
LocalStore? _sharedOwner;
String _sharedProfile = '';

/// 按当前用户取听歌数据。音源列表虽然全局共享，但歌单与最近播放按用户隔离。
MusicStore musicStoreFor(LocalStore owner) {
  if (_shared == null ||
      !identical(_sharedOwner, owner) ||
      _sharedProfile != owner.profile.id) {
    _shared?.dispose();
    _shared = MusicStore(
      owner.preferences,
      owner.profile.id,
      onSyncChanged: owner.markMusicChanged,
    )..load();
    _sharedOwner = owner;
    _sharedProfile = owner.profile.id;
  }
  return _shared!;
}

/// 外部（备份恢复 / WebDAV 同步）写入偏好后，让当前持有 MusicStore 的界面
/// 立刻重新读取；不会销毁实例，正在播放会话也能看到新的音源列表。
void refreshMusicStore() {
  final shared = _shared;
  if (shared != null) shared.load();
}
