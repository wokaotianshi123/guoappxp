import 'package:duanju_app/playback_stream_proxy.dart';
import 'package:flutter_test/flutter_test.dart';

/// 字节范围清单（`#EXT-X-BYTERANGE`）的处理。
///
/// 这类清单里多个分片共用同一个文件，靠偏移切分。直接删片或改 URI 会让偏移
/// 错位，ExoPlayer 报 `ERROR_CODE_PARSING_CONTAINER_MALFORMED: Invalid NAL length`。
/// 现在的做法是先把字节范围展开成独立分片 URI（`#br=len@offset`），
/// 再照常走去广告，两个功能都不丢。
void main() {
  final base = Uri.parse('https://cdn.example.com/vod/index.m3u8');

  group('字节范围识别', () {
    test('普通清单不触发', () {
      const playlist = '''
#EXTM3U
#EXT-X-VERSION:3
#EXTINF:10.0,
seg1.ts
#EXTINF:10.0,
seg2.ts
''';
      expect(PlaybackStreamProxy.hasByteRange(playlist), isFalse);
    });

    test('带 BYTERANGE 的清单触发', () {
      const playlist = '''
#EXTM3U
#EXTINF:10.0,
#EXT-X-BYTERANGE:75232@0
video.ts
''';
      expect(PlaybackStreamProxy.hasByteRange(playlist), isTrue);
    });

    test('小写标签也能识别', () {
      const playlist = '''
#EXTM3U
#EXTINF:10.0,
#ext-x-byterange:1000@0
video.ts
''';
      expect(PlaybackStreamProxy.hasByteRange(playlist), isTrue);
    });

    test('注释里提到 BYTERANGE 不算', () {
      const playlist = '''
#EXTM3U
# 这个源以前用过 EXT-X-BYTERANGE
#EXTINF:10.0,
seg1.ts
''';
      expect(PlaybackStreamProxy.hasByteRange(playlist), isFalse);
    });
  });

  group('字节范围展开', () {
    test('显式偏移展开成 #br 片段', () {
      const playlist = '''
#EXTM3U
#EXTINF:10.0,
#EXT-X-BYTERANGE:75232@0
video.ts
#EXTINF:10.0,
#EXT-X-BYTERANGE:82112@75232
video.ts
''';
      final expanded = PlaybackStreamProxy.expandByteRanges(playlist, base);
      expect(expanded, contains('video.ts#br=75232@0'));
      expect(expanded, contains('video.ts#br=82112@75232'));
      // 原来的标签要去掉，否则播放器会再按一次偏移。
      expect(expanded.toUpperCase(), isNot(contains('#EXT-X-BYTERANGE')));
    });

    test('省略偏移时接在上一个分片末尾', () {
      const playlist = '''
#EXTM3U
#EXTINF:10.0,
#EXT-X-BYTERANGE:1000@0
video.ts
#EXTINF:10.0,
#EXT-X-BYTERANGE:2000
video.ts
''';
      final expanded = PlaybackStreamProxy.expandByteRanges(playlist, base);
      expect(expanded, contains('video.ts#br=1000@0'));
      // 第二片省略偏移，接在第一片末尾（1000）。
      expect(expanded, contains('video.ts#br=2000@1000'));
    });

    test('换文件时省略偏移重置为 0', () {
      const playlist = '''
#EXTM3U
#EXTINF:10.0,
#EXT-X-BYTERANGE:1000@0
a.ts
#EXTINF:10.0,
#EXT-X-BYTERANGE:2000
b.ts
''';
      final expanded = PlaybackStreamProxy.expandByteRanges(playlist, base);
      expect(expanded, contains('a.ts#br=1000@0'));
      expect(expanded, contains('b.ts#br=2000@0'));
    });

    test('没有字节范围的清单原样返回', () {
      const playlist = '''
#EXTM3U
#EXTINF:10.0,
seg1.ts
''';
      expect(
        PlaybackStreamProxy.expandByteRanges(playlist, base),
        playlist,
      );
    });
  });

  group('Range 解析', () {
    test('正常片段解出 Range', () {
      expect(
        PlaybackStreamProxy.parseByteRange('br=75232@0'),
        'bytes=0-75231',
      );
      expect(
        PlaybackStreamProxy.parseByteRange('br=82112@75232'),
        'bytes=75232-157343',
      );
    });

    test('非法片段返回 null', () {
      expect(PlaybackStreamProxy.parseByteRange(''), isNull);
      expect(PlaybackStreamProxy.parseByteRange('br=0@0'), isNull);
      expect(PlaybackStreamProxy.parseByteRange('br=abc@0'), isNull);
      expect(PlaybackStreamProxy.parseByteRange('other'), isNull);
    });
  });
}
