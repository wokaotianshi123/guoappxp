import 'dart:convert';

import 'package:crypto/crypto.dart';

/// 听歌模块支持的平台搜索。落雪音源脚本里的 source 使用这些 id。
enum MusicPlatform {
  kw('kw', '酷我'),
  kg('kg', '酷狗'),
  tx('tx', 'QQ音乐'),
  wy('wy', '网易云'),
  mg('mg', '咪咕'),
  local('local', '本地');

  const MusicPlatform(this.id, this.label);
  final String id;
  final String label;

  /// 可联网搜索 / 取流的平台；[local] 只用于本地音频文件。
  static const onlineValues = [kw, kg, tx, wy, mg];

  static MusicPlatform? byId(String? id) {
    for (final platform in values) {
      if (platform.id == id) return platform;
    }
    return null;
  }
}

/// 落雪音质从高到低。界面按这个顺序显示，失败降级时反向尝试。
const musicQualityOrder = ['flac24bit', 'flac', '320k', '128k'];

String musicQualityLabel(String quality) => switch (quality) {
  'flac24bit' => 'Hi-Res',
  'flac' => '无损',
  '320k' => '320K',
  '128k' => '128K',
  _ => quality,
};

List<String> musicQualityFallbacks(String quality) {
  final index = musicQualityOrder.indexOf(quality);
  if (index < 0) return [quality, ...musicQualityOrder];
  return musicQualityOrder.sublist(index);
}

/// 播放取流失败时是否自动轮动音源。
enum MusicSourceSwitchMode { rotate, manual }

extension MusicSourceSwitchModeLabel on MusicSourceSwitchMode {
  String get label => switch (this) {
    MusicSourceSwitchMode.rotate => '轮动切源',
    MusicSourceSwitchMode.manual => '手动切源',
  };
}

enum MusicCoverDisplayMode { coverOnly, coverAndLyrics }

extension MusicCoverDisplayModeLabel on MusicCoverDisplayMode {
  String get label => switch (this) {
    MusicCoverDisplayMode.coverOnly => '仅封面',
    MusicCoverDisplayMode.coverAndLyrics => '封面+歌词',
  };
}

MusicCoverDisplayMode parseMusicCoverDisplayMode(String? value) =>
    value == MusicCoverDisplayMode.coverOnly.name
    ? MusicCoverDisplayMode.coverOnly
    : MusicCoverDisplayMode.coverAndLyrics;

MusicSourceSwitchMode parseMusicSourceSwitchMode(String? value) =>
    value == MusicSourceSwitchMode.manual.name
    ? MusicSourceSwitchMode.manual
    : MusicSourceSwitchMode.rotate;

String formatMusicDuration(int milliseconds) {
  final total = milliseconds <= 0 ? 0 : milliseconds ~/ 1000;
  final minutes = total ~/ 60;
  final seconds = total % 60;
  return '$minutes:${seconds.toString().padLeft(2, '0')}';
}

/// 内置在线歌单 / 排行榜的来源类型。两者在平台接口里走不同端点。
enum MusicCollectionKind { playlist, board }

/// 平台推荐歌单或排行榜的一个条目。
///
/// `id` 是平台原始 id（如网易云歌单 id、QQ 排行 topid），不是应用内的
/// [MusicPlaylist.id]，避免和用户自己的歌单混淆。
class MusicCollectionInfo {
  const MusicCollectionInfo({
    required this.source,
    required this.id,
    required this.name,
    required this.kind,
    this.cover = '',
    this.author = '',
    this.description = '',
    this.trackCount = 0,
    this.playCount = '',
    this.updateFrequency = '',
  });

  final MusicPlatform source;
  final String id;
  final String name;
  final MusicCollectionKind kind;
  final String cover;
  final String author;
  final String description;
  final int trackCount;
  final String playCount;
  final String updateFrequency;

  String get key => '${source.id}:${kind.name}:$id';
}

String formatMusicCount(Object? value) {
  if (value is String) {
    final parsed = num.tryParse(value.trim());
    if (parsed != null) return formatMusicCount(parsed);
    return value.trim();
  }
  if (value is num) {
    final count = value.toInt();
    if (count >= 100000000) {
      final text = (count / 100000000).toStringAsFixed(1);
      return '${text.replaceFirst(RegExp(r'\.0$'), '')}亿';
    }
    if (count >= 10000) {
      final text = (count / 10000).toStringAsFixed(1);
      return '${text.replaceFirst(RegExp(r'\.0$'), '')}万';
    }
    return '$count';
  }
  return '${value ?? ''}'.trim();
}

Map<String, dynamic> _musicInfoWithMeta(Map<String, dynamic>? input) {
  final info = <String, dynamic>{...?input};
  final meta = <String, dynamic>{};
  final existing = info['meta'];
  if (existing is Map) {
    for (final entry in existing.entries) {
      meta['${entry.key}'] = entry.value;
    }
  }
  for (final entry in info.entries) {
    if (entry.key == 'meta' || entry.value == null) continue;
    meta[entry.key] = entry.value;
  }
  info['meta'] = Map.unmodifiable(meta);
  return info;
}

class MusicSong {
  MusicSong({
    required this.platform,
    required this.songId,
    required this.name,
    required this.artists,
    this.album = '',
    this.cover = '',
    this.durationMs = 0,
    this.localPath,
    Map<String, dynamic>? musicInfo,
  }) : musicInfo = Map.unmodifiable(_musicInfoWithMeta(musicInfo));

  final MusicPlatform platform;
  final String songId;
  final String name;
  final String artists;
  final String album;
  final String cover;
  final int durationMs;

  /// 本地音频文件的绝对路径；仅 [MusicPlatform.local] 使用。
  final String? localPath;

  /// 给落雪音源脚本的 musicInfo。平台字段名保持落雪生态里的约定。
  final Map<String, dynamic> musicInfo;

  String get id => '${platform.id}:$songId';
  String get durationLabel => formatMusicDuration(durationMs);
  bool get isLocal => platform == MusicPlatform.local;

  MusicSong withCover(String value) => MusicSong(
    platform: platform,
    songId: songId,
    name: name,
    artists: artists,
    album: album,
    cover: value.isNotEmpty ? value : cover,
    durationMs: durationMs,
    localPath: localPath,
    musicInfo: musicInfo,
  );

  Map<String, dynamic> toJson() => {
    'platform': platform.id,
    'songId': songId,
    'name': name,
    'artists': artists,
    'album': album,
    'cover': cover,
    'durationMs': durationMs,
    if (localPath != null && localPath!.isNotEmpty) 'localPath': localPath,
    'musicInfo': musicInfo,
  };

  static MusicSong? fromJson(Object? value) {
    if (value is! Map) return null;
    final map = Map<String, dynamic>.from(value);
    final platform = MusicPlatform.byId('${map['platform'] ?? ''}');
    final songId = '${map['songId'] ?? map['id'] ?? ''}'.trim();
    if (platform == null || songId.isEmpty) return null;
    final name = '${map['name'] ?? ''}'.trim();
    final info = map['musicInfo'];
    final localPath = '${map['localPath'] ?? ''}'.trim();
    return MusicSong(
      platform: platform,
      songId: songId,
      name: name.isEmpty ? songId : name,
      artists: '${map['artists'] ?? ''}'.trim(),
      album: '${map['album'] ?? ''}'.trim(),
      cover: '${map['cover'] ?? ''}'.trim(),
      durationMs: int.tryParse('${map['durationMs'] ?? 0}') ?? 0,
      localPath: localPath.isEmpty ? null : localPath,
      musicInfo: info is Map ? Map<String, dynamic>.from(info) : null,
    );
  }
}

class MusicPlaylist {
  MusicPlaylist({
    required this.id,
    required this.name,
    List<MusicSong>? songs,
    this.createdAt = 0,
  }) : songs = List<MusicSong>.of(songs ?? const []);

  final String id;
  String name;
  final List<MusicSong> songs;
  final int createdAt;

  bool contains(String songId) => songs.any((song) => song.id == songId);

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'createdAt': createdAt,
    'songs': [for (final song in songs) song.toJson()],
  };

  static MusicPlaylist? fromJson(Object? value) {
    if (value is! Map) return null;
    final map = Map<String, dynamic>.from(value);
    final id = '${map['id'] ?? ''}'.trim();
    if (id.isEmpty) return null;
    final rawSongs = map['songs'];
    return MusicPlaylist(
      id: id,
      name: '${map['name'] ?? '未命名歌单'}'.trim(),
      songs: [
        if (rawSongs is List)
          for (final row in rawSongs)
            if (MusicSong.fromJson(row) case final song?) song,
      ],
      createdAt: int.tryParse('${map['createdAt'] ?? 0}') ?? 0,
    );
  }
}

/// 落雪音乐（LX Music）自定义音源脚本。脚本本体随音源一起持久化；
/// [supported] 来自脚本初始化时上报的 `inited.sources`。
class LxMusicSource {
  const LxMusicSource({
    required this.id,
    required this.name,
    required this.description,
    required this.version,
    required this.author,
    required this.script,
    this.supported = const [],
    this.qualities = const {},
    this.importedAt = 0,
  });

  final String id;
  final String name;
  final String description;
  final String version;
  final String author;
  final String script;
  final List<String> supported;
  final Map<String, List<String>> qualities;
  final int importedAt;

  bool supports(MusicPlatform platform) =>
      supported.isEmpty || supported.contains(platform.id);

  /// 音源没有声明具体音质时按兼容处理，让调度器实际请求后再降级。
  bool supportsQuality(MusicPlatform platform, String quality) {
    final list = qualities[platform.id];
    if (list == null || list.isEmpty) return true;
    return list.contains(quality);
  }

  String get platformsLabel {
    if (supported.isEmpty) return '未声明平台';
    return [for (final id in supported) MusicPlatform.byId(id)?.label ?? id]
        .join(' / ');
  }

  /// 解析脚本头部注释里的 `@name` / `@description` / `@version` / `@author`。
  /// 常见格式是 `/*! ... */` 或 `/** ... */`，没有头部时退回文件名。
  static LxMusicSource parse(
    String script, {
    String? id,
    String? fallbackName,
    List<String> supported = const [],
    int importedAt = 0,
  }) {
    final tags = _headerTags(script);
    final clean = script.replaceFirst('\ufeff', '');
    final digest = sha256.convert(utf8.encode(clean)).toString();
    final sourceId = (id ?? '').trim().isNotEmpty
        ? id!.trim()
        : 'lx_${digest.substring(0, 16)}';
    final name = (tags['name'] ?? '').trim();
    return LxMusicSource(
      id: sourceId,
      name: name.isNotEmpty
          ? name
          : ((fallbackName?.trim().isNotEmpty ?? false)
                ? fallbackName!.trim()
                : sourceId),
      description: (tags['description'] ?? '').trim(),
      version: (tags['version'] ?? '').trim(),
      author: (tags['author'] ?? '').trim(),
      script: clean,
      supported: List.unmodifiable(supported),
      importedAt: importedAt,
    );
  }

  static Map<String, String> _headerTags(String script) {
    final tags = <String, String>{};
    final text = script.replaceFirst('\ufeff', '').trimLeft();
    final head = RegExp(r'/\*!?([\s\S]*?)\*/').firstMatch(text);
    final block = head ?? RegExp(r'/\*!?([\s\S]*?)\*/').firstMatch(script);
    if (block == null) return tags;
    for (final line in block.group(1)!.split(RegExp(r'\r?\n'))) {
      final cleaned = line.replaceFirst(RegExp(r'^\s*[*#]\s?'), '').trim();
      final match = RegExp(r'^@([A-Za-z0-9_-]+)\s+(.+)$').firstMatch(cleaned);
      if (match == null) continue;
      tags[match.group(1)!.toLowerCase()] = match.group(2)!.trim();
    }
    return tags;
  }

  LxMusicSource withSupported(
    List<String> values, {
    Map<String, List<String>>? qualities,
  }) => LxMusicSource(
    id: id,
    name: name,
    description: description,
    version: version,
    author: author,
    script: script,
    supported: List.unmodifiable(values),
    qualities: qualities ?? this.qualities,
    importedAt: importedAt,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'description': description,
    'version': version,
    'author': author,
    'script': script,
    'supported': supported,
    'qualities': qualities,
    'importedAt': importedAt,
  };

  static LxMusicSource? fromJson(Object? value) {
    if (value is! Map) return null;
    final map = Map<String, dynamic>.from(value);
    final id = '${map['id'] ?? ''}'.trim();
    final script = '${map['script'] ?? ''}';
    if (id.isEmpty || script.trim().isEmpty) return null;
    final rawSupported = map['supported'];
    final parsedQualities = <String, List<String>>{};
    final rawQualities = map['qualities'];
    if (rawQualities is Map) {
      for (final entry in rawQualities.entries) {
        final rawList = entry.value;
        if (rawList is! List) continue;
        final list = [
          for (final item in rawList)
            if (item is String && item.trim().isNotEmpty) item.trim(),
        ];
        if (list.isNotEmpty) parsedQualities['${entry.key}'] = list;
      }
    }
    return LxMusicSource(
      id: id,
      name: '${map['name'] ?? id}'.trim(),
      description: '${map['description'] ?? ''}'.trim(),
      version: '${map['version'] ?? ''}'.trim(),
      author: '${map['author'] ?? ''}'.trim(),
      script: script,
      supported: [
        if (rawSupported is List)
          for (final item in rawSupported)
            if (item is String && item.trim().isNotEmpty) item.trim(),
      ],
      qualities: parsedQualities,
      importedAt: int.tryParse('${map['importedAt'] ?? 0}') ?? 0,
    );
  }
}
