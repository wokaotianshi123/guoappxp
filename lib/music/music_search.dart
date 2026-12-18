import 'dart:convert';

import 'package:http/http.dart' as http;

import 'music_models.dart';

class MusicSearchFailure implements Exception {
  MusicSearchFailure(this.message);
  final String message;

  @override
  String toString() => message;
}

/// 应用侧的平台搜索：落雪音源只负责播放地址 / 歌词 / 封面，歌名与歌手
/// 由 QQ 音乐、酷狗、酷我、网易云这几个公开搜索接口提供。
class MusicSearchService {
  MusicSearchService([http.Client? client])
    : _client = client ?? http.Client(),
      _ownsClient = client == null;

  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/135.0.0.0 Safari/537.36';

  final http.Client _client;
  final bool _ownsClient;

  void dispose() {
    if (_ownsClient) _client.close();
  }

  Future<List<MusicSong>> search(
    MusicPlatform platform,
    String query, {
    int limit = 20,
  }) async {
    final text = query.trim();
    if (text.isEmpty) return const [];
    final count = limit.clamp(1, 50);
    try {
      return switch (platform) {
        MusicPlatform.tx => await _qq(text, count),
        MusicPlatform.kg => await _kugou(text, count),
        MusicPlatform.kw => await _kuwo(text, count),
        MusicPlatform.wy => await _netease(text, count),
      };
    } on MusicSearchFailure {
      rethrow;
    } catch (error) {
      throw MusicSearchFailure('搜索失败：$error');
    }
  }

  Future<List<MusicSong>> _qq(String query, int limit) async {
    final uri = Uri.https('c.y.qq.com', '/soso/fcgi-bin/client_search_cp', {
      'p': '1',
      'n': '$limit',
      'w': query,
      'format': 'json',
    });
    final json = _map(await _get(uri, {'Referer': 'https://y.qq.com/'}));
    final rows = _maps(_map(_map(json?['data'])?['song'])?['list']);
    final songs = <MusicSong>[];
    for (final row in rows) {
      final songmid = _text(row['songmid']);
      if (songmid.isEmpty) continue;
      final name = _clean(row['songname']);
      final artists = _joinArtists(row['singer']);
      final album = _clean(row['albumname']);
      final albummid = _text(row['albummid']);
      final albumId = _text(row['albumid']);
      final interval = _integer(row['interval']);
      final cover = albummid.isEmpty
          ? ''
          : 'https://y.gtimg.cn/music/photo_new/T002R500x500M000$albummid.jpg';
      final info = <String, dynamic>{
        'songmid': songmid,
        'media_mid': _text(row['media_mid'] ?? row['strMediaMid']),
        'strMediaMid': _text(row['strMediaMid']),
        'name': name,
        'singer': artists,
        'albumName': album,
        'albumId': albumId,
        'interval': interval,
        'img': cover,
        'source': MusicPlatform.tx.id,
      };
      songs.add(
        MusicSong(
          platform: MusicPlatform.tx,
          songId: songmid,
          name: name.isEmpty ? songmid : name,
          artists: artists,
          album: album,
          cover: cover,
          durationMs: interval * 1000,
          musicInfo: info,
        ),
      );
    }
    return songs;
  }

  Future<List<MusicSong>> _kugou(String query, int limit) async {
    final uri = Uri.https('songsearch.kugou.com', '/song_search_v2', {
      'keyword': query,
      'page': '1',
      'pagesize': '$limit',
      'platform': 'WebFilter',
      'userid': '0',
      'clientver': '2000',
      'iscorrection': '1',
      'privilege_filter': '0',
      'filter': '10',
      'token': '',
      'appid': '1014',
    });
    final json = _map(await _get(uri, {'Referer': 'https://www.kugou.com/'}));
    final rows = _maps(_map(json?['data'])?['lists']);
    final songs = <MusicSong>[];
    for (final row in rows) {
      final hash = _firstText([
        row['FileHash'],
        row['HQFileHash'],
        row['SQFileHash'],
      ]);
      final mixed = _text(row['MixSongID'] ?? row['ID']);
      if (hash.isEmpty && mixed.isEmpty) continue;
      final name = _clean(row['SongName']);
      final artists = _clean(row['SingerName']);
      final album = _clean(row['AlbumName']);
      final albumId = _text(row['AlbumID']);
      final duration = _integer(row['Duration']);
      final cover = _text(row['Image']).replaceAll('{size}', '400');
      final info = <String, dynamic>{
        'hash': hash.isEmpty ? mixed : hash,
        'FileHash': hash,
        'HQFileHash': _text(row['HQFileHash']),
        'SQFileHash': _text(row['SQFileHash']),
        'name': name,
        'singer': artists,
        'albumName': album,
        'albumId': albumId,
        'interval': duration,
        'img': cover,
        'mixSongId': mixed,
        'EMixSongID': _text(row['EMixSongID']),
        'source': MusicPlatform.kg.id,
      };
      songs.add(
        MusicSong(
          platform: MusicPlatform.kg,
          songId: hash.isEmpty ? mixed : hash,
          name: name.isEmpty ? hash : name,
          artists: artists,
          album: album,
          cover: cover,
          durationMs: duration * 1000,
          musicInfo: info,
        ),
      );
    }
    return songs;
  }

  Future<List<MusicSong>> _kuwo(String query, int limit) async {
    final uri = Uri.https('search.kuwo.cn', '/r.s', {
      'client': 'kt',
      'all': query,
      'pn': '0',
      'rn': '$limit',
      'uid': '794762570',
      'ver': 'kwplayer_ar_9.2.2.1',
      'vipver': '1',
      'show_copyright_off': '1',
      'newver': '1',
      'ft': 'music',
      'cluster': '0',
      'strategy': '2012',
      'encoding': 'utf8',
      'rformat': 'json',
      'vermerge': '1',
      'mobi': '1',
      'issubtitle': '1',
    });
    final json = _map(await _get(uri, {'Referer': 'https://www.kuwo.cn/'}));
    final rows = _maps(json?['abslist']);
    final songs = <MusicSong>[];
    for (final row in rows) {
      final musicRid = _text(row['MUSICRID']);
      final rid = _text(
        row['DC_TARGETID'] ??
            musicRid.replaceFirst(RegExp(r'^MUSIC_', caseSensitive: false), ''),
      );
      if (rid.isEmpty) continue;
      final name = _clean(row['NAME']);
      final artists = _clean(row['ARTIST']);
      final album = _clean(row['ALBUM']);
      final albumId = _text(row['ALBUMID']);
      final duration = _integer(row['DURATION']);
      final short = _text(row['web_albumpic_short']);
      final cover = short.isEmpty
          ? ''
          : 'https://img1.kuwo.cn/star/albumcover/$short';
      final info = <String, dynamic>{
        'songmid': rid,
        'songId': rid,
        'rid': rid,
        'musicrid': musicRid.isEmpty ? 'MUSIC_$rid' : musicRid,
        'name': name,
        'singer': artists,
        'albumName': album,
        'albumId': albumId,
        'interval': duration,
        'img': cover,
        'source': MusicPlatform.kw.id,
      };
      songs.add(
        MusicSong(
          platform: MusicPlatform.kw,
          songId: rid,
          name: name.isEmpty ? rid : name,
          artists: artists,
          album: album,
          cover: cover,
          durationMs: duration * 1000,
          musicInfo: info,
        ),
      );
    }
    return songs;
  }

  Future<List<MusicSong>> _netease(String query, int limit) async {
    final uri = Uri.https('music.163.com', '/api/search/get/web', {
      'csrf_token': '',
      's': query,
      'type': '1',
      'offset': '0',
      'total': 'true',
      'limit': '$limit',
    });
    final json = _map(await _get(uri, {'Referer': 'https://music.163.com/'}));
    final rows = _maps(_map(json?['result'])?['songs']);
    final songs = <MusicSong>[];
    for (final row in rows) {
      final id = _text(row['id']);
      if (id.isEmpty) continue;
      final name = _clean(row['name']);
      final artists = _joinArtists(row['artists']);
      final albumMap = _map(row['album']);
      final album = _clean(albumMap?['name']);
      final albumId = _text(albumMap?['id']);
      final cover = _text(albumMap?['picUrl']);
      final durationMs = _integer(row['duration']);
      final info = <String, dynamic>{
        'songmid': id,
        'songId': id,
        'id': id,
        'name': name,
        'singer': artists,
        'albumName': album,
        'albumId': albumId,
        'interval': durationMs ~/ 1000,
        'img': cover,
        'source': MusicPlatform.wy.id,
      };
      songs.add(
        MusicSong(
          platform: MusicPlatform.wy,
          songId: id,
          name: name.isEmpty ? id : name,
          artists: artists,
          album: album,
          cover: cover,
          durationMs: durationMs,
          musicInfo: info,
        ),
      );
    }
    return songs;
  }

  Future<Object?> _get(Uri uri, Map<String, String> headers) async {
    final response = await _client
        .get(uri, headers: {...headers, 'User-Agent': _ua})
        .timeout(const Duration(seconds: 15));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw MusicSearchFailure(
        '${_host(uri)}返回 HTTP ${response.statusCode}',
      );
    }
    final text = utf8.decode(response.bodyBytes, allowMalformed: true);
    try {
      return jsonDecode(text);
    } catch (_) {
      throw MusicSearchFailure('${_host(uri)}返回的内容无法解析');
    }
  }

  String _host(Uri uri) => uri.host;

  Map<String, dynamic>? _map(Object? value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) {
      return value.map((key, item) => MapEntry('$key', item));
    }
    return null;
  }

  List<Map<String, dynamic>> _maps(Object? value) {
    if (value is! List) return const [];
    return [
      for (final item in value)
        if (_map(item) case final map?) map,
    ];
  }

  String _joinArtists(Object? value) {
    if (value is! List) return '';
    final names = <String>[];
    for (final item in value) {
      final name = _clean(
        item is Map ? item['name'] : item,
      );
      if (name.isNotEmpty) names.add(name);
    }
    return names.join(' / ');
  }

  String _clean(Object? value) {
    var text = '${value ?? ''}';
    text = text.replaceAll(RegExp(r'<[^>]+>'), '');
    const escaped = {
      '&amp;': '&',
      '&quot;': '"',
      '&#39;': "'",
      '&apos;': "'",
      '&lt;': '<',
      '&gt;': '>',
      '&nbsp;': ' ',
    };
    for (final entry in escaped.entries) {
      text = text.replaceAll(entry.key, entry.value);
    }
    return text.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  String _text(Object? value) => value == null ? '' : '$value'.trim();

  String _firstText(List<Object?> values) {
    for (final value in values) {
      final text = _text(value);
      if (text.isNotEmpty) return text;
    }
    return '';
  }

  int _integer(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse('$value') ?? 0;
  }
}
