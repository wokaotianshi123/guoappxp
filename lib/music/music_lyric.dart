import 'dart:convert';

import 'package:http/http.dart' as http;

import 'music_models.dart';
import 'music_search.dart';

/// 平台歌词接口。落雪音源的 lyric 动作并非每个脚本都实现，因此优先使用
/// lx-music 原本的平台歌词接口；仍取不到时再由播放器尝试音源脚本。
class MusicLyricService {
  MusicLyricService({http.Client? client, MusicSearchService? searchService})
    : _client = client ?? http.Client(),
      _ownsClient = client == null,
      _searchService = searchService;

  final http.Client _client;
  final bool _ownsClient;
  final MusicSearchService? _searchService;

  void dispose() {
    if (_ownsClient) _client.close();
  }

  Future<String> fetch(MusicSong song) async {
    String? lastError;
    try {
      final text = await _fetchPlatform(song);
      if (text.trim().isNotEmpty) return text;
    } catch (error) {
      lastError = '$error';
    }
    // 当前平台歌词拿不到时，按歌名 + 歌手去其它平台搜索，再按名称、
    // 歌手和时长挑出最匹配的歌曲，取它所在平台的歌词。
    try {
      final matched = await _fetchMatched(song);
      if (matched.trim().isNotEmpty) return matched;
    } catch (error) {
      lastError ??= '$error';
    }
    throw MusicLyricFailure(lastError ?? '没有找到匹配歌词');
  }

  Future<String> _fetchPlatform(MusicSong song) async =>
      switch (song.platform) {
        MusicPlatform.kw => _kuwo(song),
        MusicPlatform.kg => _kugou(song),
        MusicPlatform.tx => _qq(song),
        MusicPlatform.wy => _netease(song),
        MusicPlatform.mg => _migu(song),
        MusicPlatform.local => '',
      };

  Future<String> _fetchMatched(MusicSong target) async {
    final name = target.name.trim();
    if (name.isEmpty) return '';
    final withArtist = [
      name,
      if (target.artists.trim().isNotEmpty) target.artists.trim(),
    ].join(' ');
    final service = _searchService ?? MusicSearchService(_client);
    final tried = <String>{};
    try {
      for (final query in [withArtist, name]) {
        if (query.trim().isEmpty) continue;
        final candidates = await _searchQuery(service, query);
        final ranked = _rankCandidates(target, candidates);
        for (final candidate in ranked.take(5)) {
          if (candidate.id == target.id || !tried.add(candidate.id)) continue;
          try {
            final text = await _fetchPlatform(candidate);
            if (text.trim().isNotEmpty) return text;
          } catch (_) {
            // 换下一个匹配结果继续取歌词。
          }
        }
      }
    } finally {
      if (_searchService == null) service.dispose();
    }
    return '';
  }

  Future<List<MusicSong>> _searchQuery(
    MusicSearchService service,
    String query,
  ) async {
    try {
      return await service.searchAll(query, limit: 5);
    } catch (_) {
      return const [];
    }
  }

  List<MusicSong> _rankCandidates(
    MusicSong target,
    List<MusicSong> candidates,
  ) {
    final scored = <({MusicSong song, int score})>[];
    for (final candidate in candidates) {
      final score = _scoreCandidate(target, candidate);
      if (score != null) scored.add((song: candidate, score: score));
    }
    scored.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      return a.song.id.compareTo(b.song.id);
    });
    return [for (final item in scored) item.song];
  }

  int? _scoreCandidate(MusicSong target, MusicSong candidate) {
    final targetName = _normalize(target.name);
    final candidateName = _normalize(candidate.name);
    if (targetName.isEmpty || candidateName.isEmpty) return null;
    final exact = targetName == candidateName;
    final contains =
        targetName.contains(candidateName) ||
        candidateName.contains(targetName);
    if (!exact && !contains) return null;
    var score = exact ? 100 : 70;
    final extra = (candidateName.length - targetName.length).abs();
    score -= extra > 20 ? 20 : extra;

    final targetArtist = _normalize(target.artists);
    final candidateArtist = _normalize(candidate.artists);
    if (targetArtist.isNotEmpty) {
      if (candidateArtist.isEmpty) {
        score -= 20;
      } else if (candidateArtist.contains(targetArtist) ||
          targetArtist.contains(candidateArtist)) {
        score += 40;
      } else {
        // 同名不同歌手很容易匹配到翻唱、伴奏或他人版本，直接排除。
        return null;
      }
    }
    if (target.durationMs > 0 && candidate.durationMs > 0) {
      final diff = (target.durationMs - candidate.durationMs).abs();
      if (diff <= 2000) {
        score += 30;
      } else if (diff <= 5000) {
        score += 20;
      } else if (diff <= 10000) {
        score += 10;
      } else if (diff > 20000) {
        score -= 30;
      }
    }
    final targetLower = target.name.toLowerCase();
    final candidateLower = candidate.name.toLowerCase();
    for (final tag in const [
      '伴奏',
      '纯音乐',
      '翻唱',
      'cover',
      'karaoke',
      'instrumental',
      'remix',
      'dj',
      '现场',
      'live',
      '改版',
      '女声版',
      '男声版',
      '降调',
      '升调',
    ]) {
      if (candidateLower.contains(tag) && !targetLower.contains(tag)) {
        score -= 35;
      }
    }
    return score >= 70 ? score : null;
  }

  String _normalize(String value) => value.toLowerCase().replaceAll(
    RegExp(r'[\s\u3000，。！？、：；·「」『』（）【】《》“”‘’.,!?:;\-_/()\[\]{}]+'),
    '',
  );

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
