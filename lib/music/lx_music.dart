import 'dart:convert';

import 'package:http/http.dart' as http;

import '../core_bridge.dart';
import 'music_models.dart';

class MusicFailure implements Exception {
  MusicFailure(this.message);
  final String message;

  @override
  String toString() => message;
}

class LxMusicStream {
  const LxMusicStream(this.url, {this.headers = const {}});
  final String url;
  final Map<String, String> headers;
}

class LxMusicResolution {
  const LxMusicResolution(this.source, this.stream, {required this.quality});
  final LxMusicSource source;
  final LxMusicStream stream;
  final String quality;
}

/// 落雪音源的 Dart 侧封装：脚本执行由 Go 核心的 goja 承担，这里只负责
/// 选音源、组织 musicInfo，以及解析脚本返回的 URL / 歌词 / 封面。
class LxMusicService {
  LxMusicService(this.repository, [http.Client? client])
    : _client = client ?? http.Client(),
      _ownsClient = client == null;

  final AppRepository repository;
  final http.Client _client;
  final bool _ownsClient;

  void dispose() {
    if (_ownsClient) _client.close();
  }

  Future<Map<String, dynamic>> init(LxMusicSource source) =>
      repository.lxInit(sourceId: source.id, script: source.script);

  Future<LxMusicResolution> resolveStream({
    required List<LxMusicSource> sources,
    required MusicSong song,
    String quality = '128k',
  }) async {
    final candidates = [
      for (final source in sources)
        if (source.supports(song.platform)) source,
    ];
    if (candidates.isEmpty) {
      throw MusicFailure('没有可用的${song.platform.label}音源，请先在「音源」里导入落雪音源脚本');
    }
    String? lastError;
    // 首选音质拿不到时先向下降到可用音质；若所选音质恰好完全没被任何音源声明，
    // 再把剩下的更高音质也试一遍，避免只能播某一档音质的音源直接失败。
    final downward = musicQualityFallbacks(quality);
    final qualities = [
      ...downward,
      for (final candidate in musicQualityOrder)
        if (!downward.contains(candidate)) candidate,
    ];
    for (final candidateQuality in qualities) {
      for (final source in candidates) {
        if (!source.supportsQuality(song.platform, candidateQuality)) continue;
        // 当前源解析失败时先原地重试一次，仍然失败才切到下一个源。
        for (var attempt = 0; attempt < 2; attempt++) {
          try {
            final result = await repository.lxRequest(
              sourceId: source.id,
              script: source.script,
              platform: song.platform.id,
              action: 'musicUrl',
              info: {'type': candidateQuality, 'musicInfo': song.musicInfo},
            );
            final stream = _stream(result);
            if (stream != null) {
              return LxMusicResolution(
                source,
                stream,
                quality: candidateQuality,
              );
            }
            lastError = '音源「${source.name}」未返回播放地址';
          } catch (error) {
            lastError = '音源「${source.name}」解析失败：$error';
          }
        }
      }
    }
    throw MusicFailure(lastError ?? '音源未返回播放地址');
  }

  Future<String> lyric({
    required LxMusicSource source,
    required MusicSong song,
    String quality = '128k',
  }) async {
    final result = await repository.lxRequest(
      sourceId: source.id,
      script: source.script,
      platform: song.platform.id,
      action: 'lyric',
      info: {'type': quality, 'musicInfo': song.musicInfo},
    );
    return _lyricText(result);
  }

  Future<String> picture({
    required LxMusicSource source,
    required MusicSong song,
    String quality = '128k',
  }) async {
    final result = await repository.lxRequest(
      sourceId: source.id,
      script: source.script,
      platform: song.platform.id,
      action: 'pic',
      info: {'type': quality, 'musicInfo': song.musicInfo},
    );
    return _url(result);
  }

  static List<String> supportedFromInit(Map<String, dynamic> result) {
    final inited = result['inited'];
    if (inited is! Map) return const [];
    final sources = inited['sources'];
    if (sources is List) {
      return [
        for (final item in sources)
          if (item is String && item.trim().isNotEmpty) item.trim(),
      ];
    }
    if (sources is! Map) return const [];
    // 官方落雪 2.x 的 inited.sources 是 {source: {type, actions, qualitys}}
    // 对象；部分旧脚本/移植脚本则上报字符串数组。两种格式都要接受，否则
    // 音源会被误显示成「未声明平台」，后续也没法按平台过滤。
    return [
      for (final entry in sources.entries)
        if (entry.key is String &&
            '${entry.key}'.trim().isNotEmpty &&
            (entry.value is! Map ||
                entry.value['type'] == null ||
                entry.value['type'] == 'music'))
          '${entry.key}'.trim(),
    ];
  }

  static Map<String, List<String>> qualitiesFromInit(
    Map<String, dynamic> result,
  ) {
    final inited = result['inited'];
    if (inited is! Map) return const {};
    final sources = inited['sources'];
    if (sources is! Map) return const {};
    final out = <String, List<String>>{};
    for (final entry in sources.entries) {
      final value = entry.value;
      if (value is! Map) continue;
      if (value['type'] != null && value['type'] != 'music') continue;
      final raw = value['qualitys'];
      if (raw is! List) continue;
      final list = [
        for (final item in raw)
          if (item is String && item.trim().isNotEmpty) item.trim(),
      ];
      if (list.isNotEmpty) out['${entry.key}'] = list;
    }
    return out;
  }

  /// 当前音源实际可能提供的音质。所有音源都没有声明时按落雪四档全部列出，
  /// 具体歌曲是否支持由播放 / 下载时的降级逻辑再判断。
  static List<String> availableQualities(
    List<LxMusicSource> sources,
    MusicPlatform platform,
  ) {
    final declared = <String>{};
    var anyDeclared = false;
    var anyUndeclared = false;
    for (final source in sources) {
      if (!source.supports(platform)) continue;
      final list = source.qualities[platform.id];
      if (list == null || list.isEmpty) {
        anyUndeclared = true;
        continue;
      }
      anyDeclared = true;
      declared.addAll(list);
    }
    // 只要有一个可用音源没有声明音质，就无法安全推断上限，直接列全四档。
    if (!anyDeclared || anyUndeclared) {
      return List<String>.of(musicQualityOrder);
    }
    return [
      for (final quality in musicQualityOrder)
        if (declared.contains(quality)) quality,
    ];
  }

  LxMusicStream? _stream(Object? value) {
    final url = _url(value);
    if (url.isEmpty) return null;
    var headers = const <String, String>{};
    if (value is Map) {
      final raw = value['headers'] ?? value['header'];
      if (raw is Map) {
        headers = {
          for (final entry in raw.entries)
            if (entry.value != null) '${entry.key}': '${entry.value}',
        };
      }
    }
    return LxMusicStream(url, headers: headers);
  }

  String _url(Object? value) {
    if (value is String) return value.trim();
    if (value is List) {
      for (final item in value) {
        final url = _url(item);
        if (url.isNotEmpty) return url;
      }
      return '';
    }
    if (value is Map) {
      for (final key in const ['url', 'playUrl', 'src', 'pic', 'img']) {
        final item = value[key];
        if (item is String && item.trim().isNotEmpty) return item.trim();
      }
      final data = value['data'];
      if (data != null) {
        final nested = _url(data);
        if (nested.isNotEmpty) return nested;
      }
    }
    return '';
  }

  Future<String> _lyricText(Object? value) async {
    if (value is String) return value;
    if (value is! Map) return '';
    for (final key in const ['lyric', 'lrc', 'text']) {
      final item = value[key];
      if (item is String && item.trim().isNotEmpty) return item;
    }
    final data = value['data'];
    if (data != null) {
      final nested = await _lyricText(data);
      if (nested.isNotEmpty) return nested;
    }
    final address = _url(value);
    if (address.isEmpty) return '';
    final uri = Uri.tryParse(address);
    if (uri == null) return '';
    final response = await _client
        .get(uri)
        .timeout(const Duration(seconds: 12));
    if (response.statusCode < 200 || response.statusCode >= 300) return '';
    return utf8.decode(response.bodyBytes, allowMalformed: true);
  }
}
