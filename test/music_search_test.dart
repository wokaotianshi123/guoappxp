import 'dart:convert';

import 'package:duanju_app/music/music_models.dart';
import 'package:duanju_app/music/lx_music.dart';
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
      if (request.url.host == 'u.y.qq.com') {
        // 新签名接口异常时，服务应回退到旧搜索接口。
        return http.Response(
          jsonEncode({'code': 0}),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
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
  test('落雪 inited.sources 对象与数组两种格式都能识别', () {
    expect(
      LxMusicService.supportedFromInit({
        'inited': {
          'sources': {
            'kw': {
              'type': 'music',
              'actions': ['musicUrl'],
              'qualitys': ['128k'],
            },
            'tx': {
              'type': 'music',
              'actions': ['musicUrl'],
            },
            'video': {'type': 'video', 'actions': []},
          },
        },
      }),
      ['kw', 'tx'],
    );
    expect(
      LxMusicService.supportedFromInit({
        'inited': {
          'sources': ['kw', ' tx '],
        },
      }),
      ['kw', 'tx'],
    );
  });

  test('咪咕搜索解析并补齐时长', () async {
    final client = MockClient((request) async {
      expect(request.url.host, 'jadeite.migu.cn');
      expect(request.headers['sign'], isNotEmpty);
      return http.Response(
        jsonEncode({
          'code': '000000',
          'songResultData': {
            'resultList': [
              [
                {
                  'songId': '1140505222',
                  'copyrightId': '60054704965',
                  'name': '圣诞星',
                  'singerList': [
                    {'name': '周杰伦'},
                  ],
                  'album': '圣诞星',
                  'albumId': '1',
                  'duration': 182,
                  'img3': '/data/oss/cover.webp',
                },
              ],
            ],
          },
        }),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    final service = MusicSearchService(client);
    final songs = await service.search(MusicPlatform.mg, '圣诞星', limit: 5);
    expect(songs, hasLength(1));
    expect(songs.single.name, '圣诞星');
    expect(songs.single.durationMs, 182000);
    expect(
      songs.single.cover,
      'https://d.musicapp.migu.cn/data/oss/cover.webp',
    );
    expect(songs.single.musicInfo['copyrightId'], '60054704965');
  });

  test('QQ 音乐搜索使用签名接口', () async {
    final client = MockClient((request) async {
      expect(request.url.host, 'u.y.qq.com');
      expect(request.url.path, '/cgi-bin/musics.fcg');
      expect(request.url.queryParameters['sign'], startsWith('zzc'));
      return http.Response(
        jsonEncode({
          'code': 0,
          'music.search.SearchCgiService': {
            'code': 0,
            'data': {
              'body': {
                'song': {
                  'list': [
                    {
                      'mid': '002eDlpu4U223F',
                      'id': 214920523,
                      'title': '溯',
                      'singer': [
                        {'mid': '004569pS4AaBj8', 'name': 'CORSAK胡梦周'},
                      ],
                      'album': {
                        'mid': '002yOiJ347ly2o',
                        'id': 4217864,
                        'name': '溯',
                      },
                      'interval': 192,
                      'file': {'media_mid': '002eDlpu4U223F'},
                    },
                  ],
                },
              },
              'meta': {'sum': 1},
            },
          },
        }),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    final service = MusicSearchService(client);
    final songs = await service.search(MusicPlatform.tx, '溯', limit: 5);
    expect(songs, hasLength(1));
    expect(songs.single.name, '溯');
    expect(songs.single.musicInfo['songmid'], '002eDlpu4U223F');
    expect(songs.single.musicInfo['strMediaMid'], '002eDlpu4U223F');
    expect(songs.single.durationMs, 192000);
  });
  test('网易云热门搜索词解析', () async {
    final client = MockClient((request) async {
      expect(request.url.host, 'music.163.com');
      expect(request.url.path, '/api/search/chart/detail');
      return http.Response(
        jsonEncode({
          'code': 200,
          'data': {
            'itemList': [
              {'searchWord': '晴天'},
              {'searchWord': '七里香'},
            ],
          },
        }),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    final service = MusicSearchService(client);
    expect(await service.hotSearches(MusicPlatform.wy), ['晴天', '七里香']);
  });
}
