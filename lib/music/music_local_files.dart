import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core_bridge.dart';
import 'music_models.dart';

/// 听歌下载与本地导入文件共用的音频扩展名白名单。
const musicAudioExtensions = {
  '.mp3',
  '.flac',
  '.m4a',
  '.aac',
  '.ogg',
  '.opus',
  '.wav',
  '.ape',
  '.wma',
};

class LocalMusicFile {
  const LocalMusicFile({
    required this.name,
    required this.path,
    required this.size,
    required this.modified,
  });

  final String name;
  final String path;
  final int size;
  final DateTime modified;

  MusicSong toSong() => songFromLocalFile(path);
}

/// 与视频下载共用的下载根目录：优先核心配置的目录，未配置时退回文档目录。
Future<String> musicDownloadRoot(AppRepository repository) async {
  final configured = (await repository.downloadDirectory()).trim();
  if (configured.isNotEmpty) return configured;
  final documents = await getApplicationDocumentsDirectory();
  return p.join(documents.path, 'downloads');
}

Future<String> musicDownloadFolder(AppRepository repository) async =>
    p.join(await musicDownloadRoot(repository), 'music');

bool isWithinMusicDownloads(String candidate, String root) {
  final normalized = p.normalize(p.absolute(candidate));
  final musicDir = p.normalize(p.absolute(p.join(root, 'music')));
  return p.isWithin(musicDir, normalized) && !p.equals(normalized, musicDir);
}

/// 扫描下载目录里的音乐文件，供应用内查看、播放与删除。
Future<List<LocalMusicFile>> scanMusicDownloads(
  AppRepository repository,
) async {
  final directory = Directory(await musicDownloadFolder(repository));
  if (!await directory.exists()) return const [];
  final files = <LocalMusicFile>[];
  await for (final entry in directory.list()) {
    if (entry is! File) continue;
    if (!musicAudioExtensions.contains(p.extension(entry.path).toLowerCase())) {
      continue;
    }
    final stat = await entry.stat();
    files.add(
      LocalMusicFile(
        name: p.basename(entry.path),
        path: entry.path,
        size: stat.size,
        modified: stat.modified,
      ),
    );
  }
  files.sort((a, b) => b.modified.compareTo(a.modified));
  return files;
}

/// 只允许删除下载目录中的音乐文件，避免误删用户其它目录里的文件。
Future<void> deleteMusicDownload(String path, AppRepository repository) async {
  final normalized = p.normalize(p.absolute(path));
  if (!isWithinMusicDownloads(normalized, await musicDownloadRoot(repository))) {
    throw const FormatException('只能删除下载目录中的音乐文件');
  }
  final file = File(normalized);
  if (await file.exists()) await file.delete();
}

MusicSong songFromLocalFile(String path) {
  final normalized = p.normalize(p.absolute(path));
  final stem = p.basenameWithoutExtension(normalized);
  final parts = stem.split(RegExp(r'\s+-\s+'));
  final name = parts.length > 1 ? parts.sublist(1).join(' - ') : stem;
  final artists = parts.length > 1 ? parts.first : '本地音乐';
  return MusicSong(
    platform: MusicPlatform.local,
    songId: normalized,
    name: name.isEmpty ? p.basename(normalized) : name,
    artists: artists,
    localPath: normalized,
  );
}

/// 通过系统文件选择器导入本地音频，可多选。
Future<List<MusicSong>> pickLocalMusicFiles() async {
  final picked = await FilePicker.pickFiles(
    type: FileType.audio,
    dialogTitle: '选择本地音乐',
  );
  return [
    for (final file in picked)
      if (file.path != null && file.path!.isNotEmpty)
        songFromLocalFile(file.path!),
  ];
}

/// 在系统文件管理器中打开所在目录。返回 false 表示当前平台无法直接唤起，
/// 调用方应显示路径并让用户手动打开。
Future<bool> revealInFileManager(String path) async {
  if (path.isEmpty) return false;
  final target = Directory(path).existsSync() ? path : p.dirname(path);
  try {
    if (Platform.isWindows) {
      await Process.start('explorer', [target]);
      return true;
    }
    if (Platform.isMacOS) {
      final result = await Process.run('open', [target]);
      return result.exitCode == 0;
    }
    if (Platform.isLinux) {
      final result = await Process.run('xdg-open', [target]);
      return result.exitCode == 0;
    }
    return await launchUrl(
      Uri.parse('file://${Uri.encodeFull(target)}'),
      mode: LaunchMode.externalApplication,
    );
  } catch (_) {
    return false;
  }
}

Future<void> copyToClipboard(String text) =>
    Clipboard.setData(ClipboardData(text: text));

String formatMusicFileSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1 << 20) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1 << 30) return '${(bytes / (1 << 20)).toStringAsFixed(1)} MB';
  return '${(bytes / (1 << 30)).toStringAsFixed(2)} GB';
}
