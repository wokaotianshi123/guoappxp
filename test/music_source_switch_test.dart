import 'dart:convert';

import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/music/lx_music.dart';
import 'package:duanju_app/music/music_models.dart';
import 'package:duanju_app/music/music_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

class _RetryRepository extends FakeRepository {
  final requests = <String>[];

  @override
  Future<Object?> lxRequest({
    required String sourceId,
    required String script,
    required String platform,
    required String action,
    required Map<String, dynamic> info,
  }) async {
    requests.add('$sourceId:${info['type']}');
    if (sourceId == 'a') throw Exception('source down');
    return 'https://music.example/$sourceId';
  }
}

LxMusicSource _source(String id, int importedAt) => LxMusicSource(
  id: id,
  name: '音源$id',
  description: '',
  version: '1',
  author: '',
  script: id,
  supported: ['kw'],
  qualities: const {
    'kw': ['128k'],
  },
  importedAt: importedAt,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('当前音源失败会重试一次，仍然失败才切换', () async {
    final repository = _RetryRepository();
    final service = LxMusicService(repository);
    addTearDown(service.dispose);
    final song = MusicSong(
      platform: MusicPlatform.kw,
      songId: '1',
      name: '晴天',
      artists: '周杰伦',
    );
    final resolution = await service.resolveStream(
      sources: [_source('a', 2), _source('b', 1)],
      song: song,
      quality: '128k',
    );
    expect(resolution.source.id, 'b');
    expect(repository.requests, ['a:128k', 'a:128k', 'b:128k']);
  });

  test('轮动切源优先成功源，手动切源固定选中源', () async {
    SharedPreferences.setMockInitialValues({
      'music.lx.sources': jsonEncode([
        _source('a', 1).toJson(),
        _source('b', 2).toJson(),
        _source('c', 3).toJson(),
      ]),
      'music.source.success': jsonEncode({
        'kw': ['b'],
      }),
    });
    final store = MusicStore(await SharedPreferences.getInstance(), 'default')
      ..load();
    expect(
      store.sourcesForPlayback(MusicPlatform.kw).map((source) => source.id),
      ['b', 'a', 'c'],
    );
    await store.rememberSourceSuccess(MusicPlatform.kw, 'c');
    expect(
      store.sourcesForPlayback(MusicPlatform.kw).map((source) => source.id),
      ['c', 'b', 'a'],
    );
    await store.setManualSourceId('a');
    await store.setSourceSwitchMode(MusicSourceSwitchMode.manual);
    expect(
      store.sourcesForPlayback(MusicPlatform.kw).map((source) => source.id),
      ['a'],
    );
    expect(store.sourceSwitchMode, MusicSourceSwitchMode.manual);
  });
  test('听歌数据变化会通知 WebDAV 自动同步', () async {
    SharedPreferences.setMockInitialValues({});
    final changes = <SyncChange>[];
    final store = MusicStore(
      await SharedPreferences.getInstance(),
      'default',
      onSyncChanged: changes.add,
    )..load();
    await store.createPlaylist('新歌单');
    expect(changes, [SyncChange.edit]);
    await store.remember(
      MusicSong(
        platform: MusicPlatform.kw,
        songId: 'recent',
        name: '晴天',
        artists: '周杰伦',
      ),
    );
    expect(changes.last, SyncChange.deferred);
    await store.setMusicQuality('320k');
    expect(changes.last, SyncChange.edit);
    expect(store.coverDisplayMode, MusicCoverDisplayMode.coverAndLyrics);
    await store.setCoverDisplayMode(MusicCoverDisplayMode.coverOnly);
    expect(store.coverDisplayMode, MusicCoverDisplayMode.coverOnly);
    expect(changes.last, SyncChange.edit);
  });
}
