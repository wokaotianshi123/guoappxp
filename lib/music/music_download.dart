import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core_bridge.dart';
import 'lx_music.dart';
import 'music_models.dart';
import 'music_store.dart';

enum MusicDownloadState { queued, resolving, downloading, completed, failed }

class MusicDownloadTask {
  MusicDownloadTask({
    required this.song,
    required this.repository,
    required this.store,
    this.quality = '128k',
  });

  final MusicSong song;
  final AppRepository repository;
  final MusicStore store;
  final String quality;

  MusicDownloadState state = MusicDownloadState.queued;
  double progress = 0;
  String? filePath;
  String? error;
  bool alreadyExists = false;
  final Completer<void> done = Completer<void>();

  bool get active =>
      state == MusicDownloadState.queued ||
      state == MusicDownloadState.resolving ||
      state == MusicDownloadState.downloading;
}

/// 听歌下载队列。下载在应用进程内顺序执行，多个页面（播放页、歌单批量下载）
/// 共用同一份任务状态，离开页面后仍然继续；退出应用时未完成的任务会结束。
class MusicDownloadManager extends ChangeNotifier {
  MusicDownloadManager._();

  static final MusicDownloadManager instance = MusicDownloadManager._();

  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/135.0.0.0 Safari/537.36';

  final _tasks = <String, MusicDownloadTask>{};
  final _queue = <MusicDownloadTask>[];
  bool _running = false;

  MusicDownloadTask? taskFor(MusicSong song, {String? quality}) {
    if (quality != null) return _tasks[_taskKey(song, quality)];
    MusicDownloadTask? found;
    for (final task in _tasks.values) {
      if (task.song.id != song.id) continue;
      if (task.active) return task;
      found = task;
    }
    return found;
  }

  String _taskKey(MusicSong song, String quality) => '${song.id}@$quality';

  /// 将歌曲加入下载队列。已存在的进行中任务会复用，已下载且文件仍在的歌曲
  /// 不会重复下载；失败的歌曲再次入队时会重新尝试。
  List<MusicDownloadTask> enqueue({
    required AppRepository repository,
    required MusicStore store,
    required Iterable<MusicSong> songs,
    String quality = '128k',
  }) {
    final selected = musicQualityOrder.contains(quality) ? quality : '128k';
    final result = <MusicDownloadTask>[];
    final seen = <String>{};
    for (final song in songs) {
      final key = _taskKey(song, selected);
      if (!seen.add(key)) continue;
      final existing = _tasks[key];
      if (existing != null && existing.active) {
        result.add(existing);
        continue;
      }
      if (existing != null &&
          existing.state == MusicDownloadState.completed &&
          existing.filePath != null &&
          File(existing.filePath!).existsSync()) {
        result.add(existing);
        continue;
      }
      final task = MusicDownloadTask(
        song: song,
        repository: repository,
        store: store,
        quality: selected,
      );
      _tasks[key] = task;
      _queue.add(task);
      result.add(task);
    }
    if (_queue.isNotEmpty) unawaited(_drain());
    return result;
  }

  Future<void> _drain() async {
    if (_running) return;
    _running = true;
    try {
      while (_queue.isNotEmpty) {
        final task = _queue.removeAt(0);
        await _run(task);
        if (!task.done.isCompleted) task.done.complete();
        notifyListeners();
      }
    } finally {
      _running = false;
      notifyListeners();
    }
  }

  Future<void> _run(MusicDownloadTask task) async {
    task.state = MusicDownloadState.resolving;
    task.progress = 0;
    task.error = null;
    task.filePath = null;
    task.alreadyExists = false;
    notifyListeners();
    final lx = LxMusicService(task.repository);
    http.Client? client;
    File? temporary;
    IOSink? sink;
    try {
      final resolution = await lx.resolveStream(
        sources: task.store.sourcesForPlayback(task.song.platform),
        song: task.song,
        quality: task.quality,
      );
      final root = await _downloadRoot(task.repository);
      final directory = Directory(p.join(root, 'music'));
      await directory.create(recursive: true);
      final uri = Uri.tryParse(resolution.stream.url);
      if (uri == null ||
          !(uri.scheme == 'http' || uri.scheme == 'https') ||
          uri.host.isEmpty) {
        throw MusicFailure('音源没有返回可下载的地址');
      }
      client = http.Client();
      final request = http.Request('GET', uri);
      request.headers.addAll(resolution.stream.headers);
      if (!request.headers.keys.any(
        (key) => key.toLowerCase() == 'user-agent',
      )) {
        request.headers['User-Agent'] = _ua;
      }
      final response = await client
          .send(request)
          .timeout(const Duration(seconds: 30));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw MusicFailure('下载地址返回 HTTP ${response.statusCode}');
      }
      final contentType = (response.headers['content-type'] ?? '')
          .toLowerCase();
      if (contentType.startsWith('text/') || contentType.contains('html')) {
        throw MusicFailure('音源返回的是网页，不是音频文件');
      }
      final extension = _extensionFor(uri, contentType);
      final suffix = ' [${musicQualityLabel(resolution.quality)}]';
      final base = _safeFilename(
        '${task.song.artists} - ${task.song.name}',
        fallback: task.song.name.isNotEmpty ? task.song.name : task.song.songId,
      );
      final fittedBase = _fitFilename(
        base,
        math.max(1, 220 - utf8.encode(suffix).length),
      );
      final target = p.join(directory.path, '$fittedBase$suffix$extension');
      final targetFile = File(target);
      if (await targetFile.exists() && await targetFile.length() > 0) {
        task.alreadyExists = true;
        task.filePath = target;
        task.progress = 1;
        task.state = MusicDownloadState.completed;
        notifyListeners();
        return;
      }
      task.state = MusicDownloadState.downloading;
      task.progress = response.contentLength == null ? -1 : 0;
      notifyListeners();
      temporary = File('$target.part');
      if (await temporary.exists()) await temporary.delete();
      sink = temporary.openWrite();
      var received = 0;
      final total = response.contentLength ?? -1;
      var lastNotify = DateTime.fromMillisecondsSinceEpoch(0);
      await for (final chunk in response.stream.timeout(
        const Duration(seconds: 30),
      )) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) task.progress = received / total;
        final now = DateTime.now();
        if (now.difference(lastNotify) > const Duration(milliseconds: 150)) {
          lastNotify = now;
          notifyListeners();
        }
      }
      await sink.flush();
      await sink.close();
      sink = null;
      if (received <= 0) throw MusicFailure('下载内容为空');
      if (await targetFile.exists()) await targetFile.delete();
      await temporary.rename(target);
      temporary = null;
      task.progress = 1;
      task.filePath = target;
      task.state = MusicDownloadState.completed;
      notifyListeners();
    } catch (error) {
      task.error = '$error';
      task.progress = 0;
      task.state = MusicDownloadState.failed;
      notifyListeners();
      if (sink != null) {
        try {
          await sink.close();
        } catch (_) {}
        sink = null;
      }
      if (temporary != null) {
        try {
          await temporary.delete();
        } catch (_) {}
      }
    } finally {
      if (sink != null) {
        try {
          await sink.close();
        } catch (_) {}
      }
      client?.close();
      lx.dispose();
    }
  }

  Future<String> _downloadRoot(AppRepository repository) async {
    final configured = (await repository.downloadDirectory()).trim();
    if (configured.isNotEmpty) return configured;
    final documents = await getApplicationDocumentsDirectory();
    return p.join(documents.path, 'downloads');
  }

  String _safeFilename(String value, {required String fallback}) {
    var name = value
        .replaceAll(RegExp(r'[\\/:*?"<>|\r\n\t]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (name.isEmpty) {
      name = fallback
          .replaceAll(RegExp(r'[\\/:*?"<>|\r\n\t]'), ' ')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
    }
    if (name.isEmpty) name = 'music';
    name = name.replaceAll(RegExp(r'[. ]+$'), '');
    return name.isEmpty ? 'music' : name;
  }

  String _fitFilename(String value, int maxBytes) {
    if (utf8.encode(value).length <= maxBytes) return value;
    final buffer = StringBuffer();
    var bytes = 0;
    for (final rune in value.runes) {
      final char = String.fromCharCode(rune);
      final size = utf8.encode(char).length;
      if (bytes + size > maxBytes) break;
      buffer.write(char);
      bytes += size;
    }
    final result = buffer.toString().trim();
    return result.isEmpty ? 'music' : result;
  }

  String _extensionFor(Uri uri, String contentType) {
    const supported = {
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
    final fromUrl = p.extension(uri.path).toLowerCase();
    if (supported.contains(fromUrl)) return fromUrl;
    final type = contentType.split(';').first.trim().toLowerCase();
    return switch (type) {
      'audio/mpeg' || 'audio/mp3' => '.mp3',
      'audio/flac' || 'audio/x-flac' => '.flac',
      'audio/mp4' || 'audio/x-m4a' || 'audio/m4a' => '.m4a',
      'audio/aac' || 'audio/x-aac' => '.aac',
      'audio/ogg' || 'application/ogg' => '.ogg',
      'audio/opus' => '.opus',
      'audio/wav' || 'audio/x-wav' => '.wav',
      'audio/x-ape' => '.ape',
      'audio/x-ms-wma' => '.wma',
      _ => '.mp3',
    };
  }
}
