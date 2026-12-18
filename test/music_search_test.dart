import 'dart:convert';

import 'package:duanju_app/music/music_models.dart';
import 'package:duanju_app/music/music_search.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('LX 音源头部元数据与歌曲 JSON 往返', () {
    const script = '''/*!
 * @name 星海音乐
 * @description 测试音源
 * @version 1.2.3
 * @author alice
 */
lx.on('request', () => null);
''';
    final source = LxMusicSource.parse(script);
    expect(source.name, '星海音乐');
    expect(source.description, '测试音源');
    expect(source.version, '1.2.3');
    expect(source.author, 'alice');

    final song = MusicSong(
      platform: MusicPlatform.kw,
      songId: '118990',
      name: '发如雪',
      artists: '周杰伦',
      album: '十一月的萧邦',
      cover: 'https://img.example/cover.jpg',
      durationMs: 299000,
      musicInfo: const {'songmid': '118990', 'singer': '周杰伦'},
    );
    final restored = MusicSong.fromJson(song.toJson());
    expect(restored?.id, 'kw:118990');
    expect(restored?.name, '发如雪');
    expect(restored?.artists, '周杰伦');
    expect(restored?.durationMs, 299000);
    expect(restored?.musicInfo['songmid'], '118990');
  });

  test('QQ 音乐搜索结果解析', () async {
    final client = MockClient((request) async {
      expect(request.url.host, 'c.y.qq.com');
      return http.Response(
        jsonEncode({
          'code': 0,
          'data': {
            'song': {
              'list': [
                {
                  'songmid': '0027oMO61wWi55',
                  'songname': '发如雪',
                  'singer': [
                    {'name': '周杰伦'},
                  ],
                  'albumname': '十一月的萧邦',
                  'albummid': '0024bjiL2aocxT',
                  'albumid': 60671,
                  'interval': 299,
                  'media_mid': '002A6j2q1tdUUP',
                },
              ],
            },
          },
        }),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    final service = MusicSearchService(client);
    final songs = await service.search(MusicPlatform.tx, '发如雪', limit: 5);
    expect(songs, hasLength(1));
    final song = songs.single;
    expect(song.id, 'tx:0027oMO61wWi55');
    expect(song.name, '发如雪');
    expect(song.artists, '周杰伦');
    expect(song.album, '十一月的萧邦');
    expect(song.durationMs, 299000);
    expect(song.musicInfo['songmid'], '0027oMO61wWi55');
    expect(song.cover, contains('0024bjiL2aocxT'));
  });

  test('搜索接口返回非 2xx 时给出可读错误', () async {
    final client = MockClient(
      (_) async => http.Response('upstream error', 502),
    );
    final service = MusicSearchService(client);
    await expectLater(
      service.search(MusicPlatform.kg, '晴天'),
      throwsA(isA<MusicSearchFailure>()),
    );
  });
}
