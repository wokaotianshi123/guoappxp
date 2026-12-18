import 'dart:io';

import 'package:duanju_app/music/music_download.dart';
import 'package:duanju_app/music/music_models.dart';
import 'package:duanju_app/music/music_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

class _FakeRepository extends FakeRepository {
  _FakeRepository(this.url, this.directory);
  final String url;
  final String directory;

  @override
  Future<String> downloadDirectory() async => directory;

  @override
  Future<Object?> lxRequest({
    required String sourceId,
    required String script,
    required String platform,
    required String action,
    required Map<String, dynamic> info,
  }) async => url;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('歌曲下载会解析播放地址并写入下载目录的 music 子目录', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final bytes = List<int>.generate(4096, (index) => index % 251);
    server.listen((request) async {
      request.response.headers.contentType = ContentType('audio', 'mpeg');
      request.response.add(bytes);
      await request.response.close();
    });
    final directory = await Directory.systemTemp.createTemp('music-download-');
    addTearDown(() async {
      await server.close(force: true);
      await directory.delete(recursive: true);
    });

    SharedPreferences.setMockInitialValues({});
    final store = MusicStore(await SharedPreferences.getInstance(), 'default');
    await store.saveLxSource(
      const LxMusicSource(
        id: 'test',
        name: '测试音源',
        description: '',
        version: '1',
        author: '',
        script: 'lx.on("request", () => "")',
        supported: ['kw'],
      ),
    );
    final repository = _FakeRepository(
      'http://${server.address.address}:${server.port}/song.mp3',
      directory.path,
    );
    final song = MusicSong(
      platform: MusicPlatform.kw,
      songId: 's1',
      name: '测试歌曲',
      artists: '测试歌手',
      musicInfo: const {'songmid': 's1'},
    );
    final task = MusicDownloadManager.instance
        .enqueue(
          repository: repository,
          store: store,
          songs: [song],
          quality: '320k',
        )
        .single;
    await task.done.future;
    expect(task.state, MusicDownloadState.completed);
    expect(task.error, isNull);
    expect(task.filePath, isNotNull);
    expect(
      task.filePath,
      contains('${Platform.pathSeparator}music${Platform.pathSeparator}'),
    );
    expect(task.filePath, contains('[320K]'));
    expect(task.quality, '320k');
    expect(File(task.filePath!).readAsBytesSync(), bytes);
  });
  test('听歌音质选择可以持久化', () async {
    SharedPreferences.setMockInitialValues({});
    final store = MusicStore(await SharedPreferences.getInstance(), 'default');
    expect(store.musicQuality, '128k');
    await store.setMusicQuality('flac24bit');
    expect(store.musicQuality, 'flac24bit');
    expect(store.preferences.getString('music.quality'), 'flac24bit');
    await store.setMusicQuality('unknown');
    expect(store.musicQuality, 'flac24bit');
  });
}
