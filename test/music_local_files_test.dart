import 'dart:io';

import 'package:duanju_app/music/music_local_files.dart';
import 'package:duanju_app/music/music_models.dart';
import 'package:duanju_app/music/music_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

class _DownloadRepository extends FakeRepository {
  _DownloadRepository(this.directory);
  final String directory;

  @override
  Future<String> downloadDirectory() async => directory;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('本地音乐文件名可解析歌名与歌手并往返序列化', () {
    final file = p.join(p.current, '周杰伦 - 晴天.mp3');
    final song = songFromLocalFile(file);
    expect(song.isLocal, true);
    expect(song.name, '晴天');
    expect(song.artists, '周杰伦');
    expect(song.localPath, p.normalize(p.absolute(file)));
    final decoded = MusicSong.fromJson(song.toJson());
    expect(decoded?.isLocal, true);
    expect(decoded?.localPath, song.localPath);
    expect(decoded?.name, '晴天');
  });

  test('扫描与删除仅作用于下载目录的 music 子目录', () async {
    final root = await Directory.systemTemp.createTemp('music-local-');
    addTearDown(() => root.delete(recursive: true));
    final musicDir = Directory(p.join(root.path, 'music'));
    await musicDir.create(recursive: true);
    final kept = File(p.join(musicDir.path, 'a.mp3'))
      ..writeAsBytesSync([1, 2, 3]);
    final removed = File(p.join(musicDir.path, 'b.flac'))
      ..writeAsBytesSync([4, 5, 6]);
    File(p.join(musicDir.path, 'c.mp3.part')).writeAsBytesSync([7]);
    final outside = File(p.join(root.path, 'outside.mp3'))
      ..writeAsBytesSync([8, 9]);

    final repository = _DownloadRepository(root.path);
    final files = await scanMusicDownloads(repository);
    expect(files.map((file) => p.basename(file.name)).toSet(), {
      'a.mp3',
      'b.flac',
    });
    expect(isWithinMusicDownloads(outside.path, root.path), isFalse);

    await deleteMusicDownload(removed.path, repository);
    expect(await removed.exists(), isFalse);
    expect(await kept.exists(), isTrue);
    expect(
      deleteMusicDownload(outside.path, repository),
      throwsA(isA<FormatException>()),
    );
    expect(await outside.exists(), isTrue);
  });

  test('本地导入歌曲按用户持久化且可移除', () async {
    SharedPreferences.setMockInitialValues({});
    final store = MusicStore(await SharedPreferences.getInstance(), 'default')
      ..load();
    final song = songFromLocalFile(p.join(p.current, 'demo.m4a'));
    expect(await store.addLocalSongs([song, song]), 1);
    expect(await store.addLocalSongs([song]), 0);
    expect(store.localSongs, hasLength(1));
    expect(store.localSongs.first.name, 'demo');
    expect(await store.removeLocalSong(song.localPath!), isTrue);
    expect(store.localSongs, isEmpty);
  });
}
