import 'dart:convert';

import 'package:duanju_app/music/music_lyric.dart';
import 'package:duanju_app/music/music_models.dart';
import 'package:duanju_app/music/music_search.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

http.Response _json(Object value) => http.Response.bytes(
  utf8.encode(jsonEncode(value)),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

MusicSong _song(
  MusicPlatform platform, {
  String id = '1',
  String name = '晴天',
  Map<String, dynamic> info = const {},
}) => MusicSong(
  platform: platform,
  songId: id,
  name: name,
  artists: '周杰伦',
  durationMs: 269000,
  musicInfo: info,
);

void main() {
  test('酷我歌词接口解析', () async {
    final service = MusicLyricService(
      client: MockClient((request) async {
        expect(request.url.host, 'm.kuwo.cn');
        expect(request.url.queryParameters['musicId'], '228908');
        return _json({
          'data': {
            'lrclist': [
              {'time': '1.5', 'lineLyric': '第一句'},
              {'time': '65.25', 'lineLyric': '第二句'},
            ],
          },
        });
      }),
    );
    addTearDown(service.dispose);
    final text = await service.fetch(
      _song(MusicPlatform.kw, id: '228908', info: {'songmid': '228908'}),
    );
    expect(text, contains('[00:01.50]第一句'));
    expect(text, contains('[01:05.25]第二句'));
  });

  test('酷狗歌词两步搜索与 LRC 下载', () async {
    var sawDownload = false;
    final service = MusicLyricService(
      client: MockClient((request) async {
        expect(request.url.host, 'lyrics.kugou.com');
        if (request.url.path == '/search') {
          expect(request.url.queryParameters['hash'], 'HASH');
          expect(request.headers['KG-RC'], '1');
          return _json({
            'candidates': [
              {'id': '123', 'accesskey': 'KEY', 'krctype': 1},
            ],
          });
        }
        expect(request.url.path, '/download');
        expect(request.url.queryParameters['fmt'], 'lrc');
        sawDownload = true;
        return _json({
          'fmt': 'lrc',
          'content': base64Encode(utf8.encode('[00:02.00]酷狗歌词')),
        });
      }),
    );
    addTearDown(service.dispose);
    final text = await service.fetch(
      _song(
        MusicPlatform.kg,
        info: {'name': '晴天', 'hash': 'HASH', 'interval': 269},
      ),
    );
    expect(sawDownload, isTrue);
    expect(text, contains('[00:02.00]酷狗歌词'));
  });

  test('QQ 音乐歌词接口', () async {
    final service = MusicLyricService(
      client: MockClient((request) async {
        expect(request.url.host, 'c.y.qq.com');
        expect(request.url.queryParameters['songmid'], '0039MnYb0qxYhV');
        expect(
          request.headers['referer'],
          'https://y.qq.com/portal/player.html',
        );
        return _json({'lyric': '[00:01.00]QQ歌词'});
      }),
    );
    addTearDown(service.dispose);
    final text = await service.fetch(
      _song(
        MusicPlatform.tx,
        id: '0039MnYb0qxYhV',
        info: {'songmid': '0039MnYb0qxYhV'},
      ),
    );
    expect(text, contains('QQ歌词'));
  });

  test('网易云歌词接口', () async {
    final service = MusicLyricService(
      client: MockClient((request) async {
        expect(request.url.host, 'music.163.com');
        expect(request.url.queryParameters['id'], '2668397359');
        expect(request.headers['referer'], 'https://music.163.com/');
        return _json({
          'lrc': {'lyric': '[00:01.000]网易歌词'},
        });
      }),
    );
    addTearDown(service.dispose);
    final text = await service.fetch(
      _song(MusicPlatform.wy, id: '2668397359', info: {'songId': '2668397359'}),
    );
    expect(text, contains('网易歌词'));
  });

  test('咪咕歌词 URL 直接读取', () async {
    final service = MusicLyricService(
      client: MockClient((request) async {
        expect(request.url.toString(), 'https://d.musicapp.migu.cn/lrc/abc');
        return http.Response.bytes(
          utf8.encode('[00:01.00]咪咕歌词'),
          200,
          headers: {'content-type': 'text/plain; charset=utf-8'},
        );
      }),
    );
    addTearDown(service.dispose);
    final text = await service.fetch(
      _song(
        MusicPlatform.mg,
        info: {'lrcUrl': 'https://d.musicapp.migu.cn/lrc/abc'},
      ),
    );
    expect(text, contains('咪咕歌词'));
  });
  test('当前平台没歌词时按歌名歌手匹配其他平台歌词', () async {
    final client = MockClient((request) async {
      if (request.url.host == 'm.kuwo.cn') {
        return _json({'data': null});
      }
      if (request.url.host == 'c.y.qq.com') {
        return _json({'lyric': '[00:01.00]匹配到的歌词'});
      }
      throw StateError('unexpected ${request.url}');
    });
    final search = _FakeSearchService([
      MusicSong(
        platform: MusicPlatform.wy,
        songId: 'cover',
        name: '晴天',
        artists: '翻唱歌手',
        durationMs: 269000,
      ),
      MusicSong(
        platform: MusicPlatform.tx,
        songId: '0039MnYb0qxYhV',
        name: '晴天',
        artists: '周杰伦',
        durationMs: 269000,
        musicInfo: const {'songmid': '0039MnYb0qxYhV'},
      ),
    ]);
    final service = MusicLyricService(client: client, searchService: search);
    addTearDown(service.dispose);
    addTearDown(search.dispose);
    final text = await service.fetch(
      MusicSong(
        platform: MusicPlatform.kw,
        songId: '228908',
        name: '晴天',
        artists: '周杰伦',
        durationMs: 269000,
        musicInfo: const {'songmid': '228908'},
      ),
    );
    expect(text, contains('匹配到的歌词'));
    expect(search.queries.single, '晴天 周杰伦');
  });
}

class _FakeSearchService extends MusicSearchService {
  _FakeSearchService(this.candidates)
    : super(MockClient((_) async => http.Response('{}', 200)));

  final List<MusicSong> candidates;
  final queries = <String>[];

  @override
  Future<List<MusicSong>> searchAll(String query, {int limit = 20}) async {
    queries.add(query);
    return candidates;
  }
}
