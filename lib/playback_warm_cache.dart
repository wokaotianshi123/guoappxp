import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

/// 起播预热缓存：把当前集与后续几集的开头分片先拉到本机，
/// 由 [PlaybackStreamProxy] 在片段请求命中时直接回放，切集不用再等首片。
class PlaybackWarmCache {
  PlaybackWarmCache._();

  static final PlaybackWarmCache instance = PlaybackWarmCache._();

  static const int maxBytes = 48 << 20;
  static const int defaultSeconds = 30;
  static const int maxSegments = 12;
  static const int concurrency = 3;

  final Map<String, Uint8List> _items = {};
  final Map<String, int> _used = {};
  int _bytes = 0;
  int _seq = 0;

  @visibleForTesting
  int get bytes => _bytes;

  Uint8List? take(String url) {
    final data = _items[url];
    if (data == null) return null;
    _used[url] = ++_seq;
    return data;
  }

  void put(String url, Uint8List data) {
    if (url.isEmpty || data.isEmpty) return;
    final old = _items.remove(url);
    if (old != null) _bytes -= old.length;
    _items[url] = data;
    _used[url] = ++_seq;
    _bytes += data.length;
    _evict();
  }

  void clear() {
    _items.clear();
    _used.clear();
    _bytes = 0;
  }

  void _evict() {
    while (_bytes > maxBytes && _items.isNotEmpty) {
      String? oldest;
      var stamp = 0;
      for (final key in _items.keys) {
        final value = _used[key] ?? 0;
        if (oldest == null || value < stamp) {
          oldest = key;
          stamp = value;
        }
      }
      if (oldest == null) return;
      final dropped = _items.remove(oldest);
      _used.remove(oldest);
      if (dropped != null) _bytes -= dropped.length;
    }
  }

  /// 预热一集开头 [seconds] 秒的分片；非 m3u8 / 取不到就安静跳过。
  Future<void> warm(
    String playlistUrl,
    Map<String, String> headers, {
    int seconds = defaultSeconds,
    int limit = maxSegments,
  }) async {
    final uri = Uri.tryParse(playlistUrl.trim());
    if (uri == null || uri.host.isEmpty) return;
    if (!uri.scheme.startsWith('http')) return;
    final text = await _getText(uri, headers);
    if (text == null || !text.contains('#EXTM3U')) return;
    var segments = _firstSegments(text, uri, seconds: seconds, limit: limit);
    if (segments.isEmpty && text.contains('#EXT-X-STREAM-INF')) {
      final variant = _firstVariant(text, uri);
      if (variant != null) {
        final child = await _getText(variant, headers);
        if (child != null) {
          segments = _firstSegments(child, variant, seconds: seconds, limit: limit);
        }
      }
    }
    if (segments.isEmpty) return;
    final pending = [
      for (final segment in segments)
        if (!_items.containsKey(segment.toString())) segment,
    ];
    for (var start = 0; start < pending.length; start += concurrency) {
      final batch = pending.skip(start).take(concurrency).toList();
      await Future.wait(batch.map((segment) => _fetch(segment, headers)));
    }
  }

  static List<Uri> _firstSegments(
    String text,
    Uri base, {
    required int seconds,
    required int limit,
  }) {
    final out = <Uri>[];
    var total = 0.0;
    double? pending;
    for (final raw in const LineSplitter().convert(text)) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('#EXTINF:')) {
        pending =
            double.tryParse(line.substring(8).split(',').first.trim()) ?? 0;
        continue;
      }
      if (line.startsWith('#')) continue;
      // 只有跟在 #EXTINF 后面的裸 URI 才是分片；变体清单 URI 不能当分片预热，
      // 否则会把 m3u8 正文塞进分片缓存。
      if (pending == null) continue;
      out.add(base.resolve(line));
      total += pending;
      pending = null;
      if (total >= seconds || out.length >= limit) break;
    }
    return out;
  }

  static Uri? _firstVariant(String text, Uri base) {
    for (final raw in const LineSplitter().convert(text)) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      return base.resolve(line);
    }
    return null;
  }

  Future<String?> _getText(Uri uri, Map<String, String> headers) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10)
      ..autoUncompress = false;
    try {
      final request = await client.getUrl(uri);
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      headers.forEach((key, value) {
        if (value.isNotEmpty) request.headers.set(key, value);
      });
      final response = await request.close().timeout(const Duration(seconds: 12));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return null;
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(const Duration(seconds: 12))) {
        bytes.add(chunk);
        if (bytes.length > 2 << 20) break;
      }
      return utf8.decode(bytes.takeBytes(), allowMalformed: true);
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _fetch(Uri uri, Map<String, String> headers) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10)
      ..autoUncompress = false;
    try {
      final request = await client.getUrl(uri);
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      headers.forEach((key, value) {
        if (value.isNotEmpty) request.headers.set(key, value);
      });
      final response = await request.close().timeout(const Duration(seconds: 15));
      if (response.statusCode < 200 || response.statusCode >= 300) return;
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(const Duration(seconds: 20))) {
        bytes.add(chunk);
        if (bytes.length > 24 << 20) break;
      }
      put(uri.toString(), bytes.takeBytes());
    } catch (_) {
      // 预热失败不影响播放，切集时照常走上游。
    } finally {
      client.close(force: true);
    }
  }
}
