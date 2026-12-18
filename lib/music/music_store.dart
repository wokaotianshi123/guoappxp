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
  MusicStore(this.preferences, this.profileId);

  final SharedPreferences preferences;
  final String profileId;
  final List<MusicPlaylist> _playlists = [];
  final List<MusicSong> _recent = [];
  final List<LxMusicSource> _lxSources = [];
  bool _ready = false;

  bool get ready => _ready;
  List<MusicPlaylist> get playlists => List.unmodifiable(_playlists);
  List<MusicSong> get recent => List.unmodifiable(_recent);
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
    notifyListeners();
  }

  String _scope(String key) =>
      profileId == 'default' ? key : 'profile.$profileId.$key';

  void load() {
    _playlists
      ..clear()
      ..addAll(_readPlaylists(_scope('music.playlists')));
    _recent
      ..clear()
      ..addAll(_readSongs(_scope('music.recent')));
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
    return playlist;
  }

  Future<bool> addToPlaylist(String playlistId, MusicSong song) async {
    final playlist = _playlist(playlistId);
    if (playlist == null) return false;
    if (playlist.contains(song.id)) return false;
    playlist.songs.add(song);
    notifyListeners();
    await _writePlaylists();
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
    return true;
  }

  Future<bool> renamePlaylist(String playlistId, String name) async {
    final playlist = _playlist(playlistId);
    final clean = name.trim();
    if (playlist == null || clean.isEmpty) return false;
    playlist.name = clean;
    notifyListeners();
    await _writePlaylists();
    return true;
  }

  Future<bool> removePlaylist(String playlistId) async {
    final before = _playlists.length;
    _playlists.removeWhere((playlist) => playlist.id == playlistId);
    if (_playlists.length == before) return false;
    notifyListeners();
    await _writePlaylists();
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
  }

  Future<void> clearRecent() async {
    _recent.clear();
    notifyListeners();
    await _write(_scope('music.recent'), const <Object?>[]);
  }

  Future<void> saveLxSource(LxMusicSource source) async {
    _lxSources.removeWhere((item) => item.id == source.id);
    _lxSources.insert(0, source);
    notifyListeners();
    await _writeSources();
  }

  Future<bool> removeLxSource(String id) async {
    final before = _lxSources.length;
    _lxSources.removeWhere((item) => item.id == id);
    if (_lxSources.length == before) return false;
    notifyListeners();
    await _writeSources();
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
    _shared = MusicStore(owner.preferences, owner.profile.id)..load();
    _sharedOwner = owner;
    _sharedProfile = owner.profile.id;
  }
  return _shared!;
}
