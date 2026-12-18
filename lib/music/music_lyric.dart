import 'dart:convert';

import 'package:http/http.dart' as http;

import 'music_models.dart';

/// 平台歌词接口。落雪音源的 lyric 动作并非每个脚本都实现，因此优先使用
/// lx-music 原本的平台歌词接口；仍取不到时再由播放器尝试音源脚本。
class MusicLyricService {
  MusicLyricService({http.Client? client})
    : _client = client ?? http.Client(),
      _ownsClient = client == null;

  final http.Client _client;
  final bool _ownsClient;

  void dispose() {
    if (_ownsClient) _client.close();
  }

  Future<String> fetch(MusicSong song) async => switch (song.platform) {
    MusicPlatform.kw => _kuwo(song),
    MusicPlatform.kg => _kugou(song),
    MusicPlatform.tx => _qq(song),
    MusicPlatform.wy => _netease(song),
    MusicPlatform.mg => _migu(song),
  };

  Future<String> _kuwo(MusicSong song) async {
    final id = _text(
      song.musicInfo['songmid'] ?? song.musicInfo['rid'] ?? song.songId,
    );
    final uri = Uri.https('m.kuwo.cn', '/newh5/singles/songinfoandlrc', {
      'musicId': id,
    });
    final json = _map(await _json(uri, {'User-Agent': _ua}));
    final rows = _list(_map(json?['data'])?['lrclist']);
    final lines = <String>[];
    for (final row in rows) {
      final info = _map(row);
      if (info == null) continue;
      final text = _decodeEntities(_text(info['lineLyric']));
      if (text.isEmpty) continue;
      final seconds = double.tryParse(_text(info['time'])) ?? 0;
      final minutes = seconds ~/ 60;
      final rest = seconds - minutes * 60;
      lines.add(
        '[${minutes.toString().padLeft(2, '0')}:'
        '${rest.toStringAsFixed(2).padLeft(5, '0')}]$text',
      );
    }
    if (lines.isEmpty) throw const MusicLyricFailure('酷我歌词为空');
    return lines.join('\n');
  }

  Future<String> _kugou(MusicSong song) async {
    final info = song.musicInfo;
    final name = _text(info['name']).isNotEmpty
        ? _text(info['name'])
        : song.name;
    final hash = _text(
      info['FileHash'] ?? info['hash'] ?? info['songmid'] ?? song.songId,
    );
    final interval = song.durationMs > 0
        ? song.durationMs
        : (_int(info['interval']) ?? 0) * 1000;
    final search = Uri.https('lyrics.kugou.com', '/search', {
      'ver': '1',
      'man': 'yes',
      'client': 'pc',
      'keyword': name,
      'hash': hash,
      'timelength': '$interval',
      'lrctxt': '1',
    });
    final found = _map(await _json(search, _kgHeaders));
    final candidates = _list(found?['candidates']);
    if (candidates.isEmpty) throw const MusicLyricFailure('酷狗没有歌词候选');
    final candidate = _map(candidates.first)!;
    final id = _text(candidate['id']);
    final accessKey = _text(candidate['accesskey']);
    if (id.isEmpty || accessKey.isEmpty) {
      throw const MusicLyricFailure('酷狗歌词候选缺少标识');
    }
    final download = Uri.https('lyrics.kugou.com', '/download', {
      'ver': '1',
      'client': 'pc',
      'id': id,
      'accesskey': accessKey,
      'fmt': 'lrc',
      'charset': 'utf8',
    });
    final infoBody = _map(await _json(download, _kgHeaders));
    final format = _text(infoBody?['fmt']);
    final content = _text(infoBody?['content']);
    if (content.isEmpty || format != 'lrc') {
      throw const MusicLyricFailure('酷狗没有返回 LRC 歌词');
    }
    return utf8.decode(base64Decode(content), allowMalformed: true);
  }

  Future<String> _qq(MusicSong song) async {
    final info = song.musicInfo;
    final songmid = _text(
      info['songmid'] ??
          info['strMediaMid'] ??
          info['media_mid'] ??
          song.songId,
    );
    final uri = Uri.https(
      'c.y.qq.com',
      '/lyric/fcgi-bin/fcg_query_lyric_new.fcg',
      {
        'songmid': songmid,
        'format': 'json',
        'nobase64': '1',
        'g_tk': '5381',
        'loginUin': '0',
        'hostUin': '0',
        'inCharset': 'utf8',
        'outCharset': 'utf-8',
        'platform': 'yqq',
      },
    );
    final json = _map(
      await _json(uri, {
        'Referer': 'https://y.qq.com/portal/player.html',
        'User-Agent': _ua,
      }),
    );
    final lyric = _decodeEntities(_text(json?['lyric']));
    if (lyric.isEmpty) throw const MusicLyricFailure('QQ音乐歌词为空');
    return lyric;
  }

  Future<String> _netease(MusicSong song) async {
    final info = song.musicInfo;
    final id = _text(info['songId'] ?? info['id'] ?? song.songId);
    final uri = Uri.https('music.163.com', '/api/song/lyric', {
      'id': id,
      'lv': '1',
      'kv': '1',
      'tv': '-1',
    });
    final json = _map(
      await _json(uri, {
        'Referer': 'https://music.163.com/',
        'User-Agent': _ua,
      }),
    );
    final lyric = _decodeEntities(
      _text(_map(json?['lrc'])?['lyric'] ?? _map(json?['klyric'])?['lyric']),
    );
    if (lyric.isEmpty) throw const MusicLyricFailure('网易云歌词为空');
    return lyric;
  }

  Future<String> _migu(MusicSong song) async {
    final info = song.musicInfo;
    var url = _text(info['lrcUrl']);
    if (url.isEmpty) throw const MusicLyricFailure('咪咕歌曲没有 LRC 歌词地址');
    if (url.startsWith('//')) url = 'https:$url';
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) {
      throw const MusicLyricFailure('咪咕歌词地址无效');
    }
    final text = await _textBody(uri);
    if (text.trim().isEmpty) throw const MusicLyricFailure('咪咕歌词为空');
    return text;
  }

  Future<Object?> _json(Uri uri, Map<String, String> headers) async =>
      jsonDecode(await _textBody(uri, headers: headers));

  Future<String> _textBody(
    Uri uri, {
    Map<String, String> headers = const {},
  }) async {
    final response = await _client
        .get(uri, headers: headers)
        .timeout(const Duration(seconds: 18));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw MusicLyricFailure('歌词接口返回 HTTP ${response.statusCode}');
    }
    return utf8.decode(response.bodyBytes, allowMalformed: true);
  }

  static const _ua =
      'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36';
  static const _kgHeaders = {
    'User-Agent': 'KuGou2012-9020-ExpandSearchManager',
    'KG-RC': '1',
    'KG-THash': 'expand_search_manager.cpp:852736169:451',
  };

  static String _text(Object? value) =>
      value is String ? value.trim() : (value == null ? '' : '$value'.trim());

  static int? _int(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse('${value ?? ''}'.trim());
  }

  static Map<String, dynamic>? _map(Object? value) =>
      value is Map ? Map<String, dynamic>.from(value) : null;

  static List<Object?> _list(Object? value) => value is List ? value : const [];

  static String _decodeEntities(String value) {
    if (!value.contains('&')) return value;
    final numeric = RegExp(r'&#(x[0-9a-fA-F]+|\d+);');
    return value
        .replaceAllMapped(numeric, (match) {
          final raw = match.group(1)!;
          final code = raw.startsWith('x') || raw.startsWith('X')
              ? int.tryParse(raw.substring(1), radix: 16)
              : int.tryParse(raw);
          return code == null ? match.group(0)! : String.fromCharCode(code);
        })
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&amp;', '&');
  }
}

class MusicLyricFailure implements Exception {
  const MusicLyricFailure(this.message);
  final String message;

  @override
  String toString() => message;
}
