import 'dart:convert';

import 'package:duanju_app/music/music_catalog.dart';
import 'package:duanju_app/music/music_models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('网易云内置歌单、排行榜与歌曲解析', () async {
    final client = MockClient((request) async {
      if (request.url.path == '/api/toplist') {
        return http.Response(
          jsonEncode({
            'code': 200,
            'list': [
              {
                'id': 19723756,
                'name': '飙升榜',
                'coverImgUrl': 'https://img.example/board.jpg',
                'trackCount': 100,
                'playCount': 10000,
                'updateFrequency': '刚刚更新',
                'description': '榜单说明',
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      if (request.url.path == '/api/playlist/list') {
        return http.Response(
          jsonEncode({
            'code': 200,
            'playlists': [
              {
                'id': 123,
                'name': '推荐歌单',
                'coverImgUrl': 'https://img.example/list.jpg',
                'creator': {'nickname': '作者'},
                'description': '歌单说明',
                'trackCount': 10,
                'playCount': 20000,
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      if (request.url.path == '/api/v3/playlist/detail') {
        return http.Response(
          jsonEncode({
            'code': 200,
            'playlist': {
              'trackIds': [
                {'id': 2},
              ],
              'tracks': [],
            },
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      if (request.url.path == '/api/song/detail') {
        return http.Response(
          jsonEncode({
            'code': 200,
            'songs': [
              {
                'id': 2,
                'name': '歌曲',
                'artists': [
                  {'name': '歌手'},
                ],
                'album': {
                  'name': '专辑',
                  'id': 3,
                  'picUrl': 'https://img.example/song.jpg',
                },
                'duration': 123000,
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      return http.Response('[]', 200);
    });
    final service = MusicCatalogService(client);
    final boards = await service.boards(MusicPlatform.wy);
    expect(boards.single.name, '飙升榜');
    expect(boards.single.kind, MusicCollectionKind.board);
    expect(boards.single.playCount, '1万');
    final lists = await service.playlists(MusicPlatform.wy, sort: 'hot');
    expect(lists.single.name, '推荐歌单');
    expect(lists.single.author, '作者');
    final songs = await service.collectionSongs(lists.single);
    expect(songs.single.name, '歌曲');
    expect(songs.single.durationMs, 123000);
    expect(songs.single.musicInfo['songmid'], '2');
  });

  test('酷狗歌单 HTML 歌曲解析', () async {
    final html =
        '<script>global.data = ${jsonEncode([
          {'songname': '酷狗歌曲', 'singername': '酷狗歌手', 'album_name': '酷狗专辑', 'album_id': 1, 'audio_id': 2, 'duration': 123000, 'hash': 'HASH'},
        ])};</script>';
    final client = MockClient((request) async {
      expect(request.url.host, 'www2.kugou.kugou.com');
      return http.Response(
        html,
        200,
        headers: {'content-type': 'text/html; charset=utf-8'},
      );
    });
    final service = MusicCatalogService(client);
    final songs = await service.collectionSongs(
      const MusicCollectionInfo(
        source: MusicPlatform.kg,
        id: '3339907',
        name: '酷狗歌单',
        kind: MusicCollectionKind.playlist,
      ),
    );
    expect(songs.single.name, '酷狗歌曲');
    expect(songs.single.artists, '酷狗歌手');
    expect(songs.single.durationMs, 123000);
    expect(songs.single.musicInfo['hash'], 'HASH');
  });
}
