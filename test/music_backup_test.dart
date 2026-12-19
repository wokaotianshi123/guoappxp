import 'dart:convert';

import 'package:duanju_app/music/music_models.dart';
import 'package:duanju_app/music/music_store.dart';
import 'package:duanju_app/webdav_sync_data.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('导出和恢复备份保留听歌音源、歌单、最近播放和切源设置', () async {
    const source = LxMusicSource(
      id: 'src1',
      name: '测试音源',
      description: '说明',
      version: '1.0',
      author: '作者',
      script: 'lx.on("request", () => null)',
      supported: ['kw', 'tx'],
      qualities: {
        'kw': ['128k', '320k'],
      },
    );
    final song = MusicSong(
      platform: MusicPlatform.kw,
      songId: 'song1',
      name: '晴天',
      artists: '周杰伦',
    );
    final playlist = MusicPlaylist(
      id: 'playlist:1',
      name: '我的歌单',
      songs: [song],
      createdAt: 123,
    );
    final store = await openStore({
      'music.lx.sources': jsonEncode([source.toJson()]),
      'music.playlists': jsonEncode([playlist.toJson()]),
      'music.recent': jsonEncode([song.toJson()]),
      'music.quality': 'flac',
      'music.source.mode': 'manual',
      'music.source.manual': 'src1',
      'music.source.success': jsonEncode({
        'kw': ['src1'],
      }),
      'music.cover.mode': 'coverOnly',
      'music.sync.settingsAt': 456,
    });

    final backup = await store.exportBackup();
    expect(jsonDecode(backup)['music'], isA<Map>());

    final restored = await openStore();
    await restored.importBackup(backup);
    final music = MusicStore(restored.preferences, 'default')..load();
    expect(music.lxSources.single.id, 'src1');
    expect(music.lxSources.single.qualities['kw'], ['128k', '320k']);
    expect(music.playlists.single.name, '我的歌单');
    expect(music.playlists.single.songs.single.name, '晴天');
    expect(music.recent.single.name, '晴天');
    expect(music.musicQuality, 'flac');
    expect(music.sourceSwitchMode, MusicSourceSwitchMode.manual);
    expect(music.manualSourceId, 'src1');
    expect(music.successfulSources(MusicPlatform.kw), ['src1']);
    expect(music.coverDisplayMode, MusicCoverDisplayMode.coverOnly);
    expect(music.settingsUpdatedAt, 456);
  });
  test('WebDAV 快照保留听歌音源、最近播放和切源记忆', () async {
    const source = LxMusicSource(
      id: 'src-webdav',
      name: '云同步音源',
      description: '',
      version: '1',
      author: '',
      script: 'lx.on("request", () => null)',
      supported: ['kw'],
    );
    final song = MusicSong(
      platform: MusicPlatform.kw,
      songId: 'w1',
      name: '七里香',
      artists: '周杰伦',
    );
    final other = MusicSong(
      platform: MusicPlatform.kw,
      songId: 'w2',
      name: '稻香',
      artists: '周杰伦',
    );
    final local = await openStore({
      'music.lx.sources': jsonEncode([source.toJson()]),
      'music.recent': jsonEncode([song.toJson(), other.toJson()]),
      'music.quality': '320k',
      'music.source.mode': 'manual',
      'music.source.manual': 'src-webdav',
      'music.source.success': jsonEncode({
        'kw': ['src-webdav'],
      }),
      'music.cover.mode': 'coverOnly',
    });
    final snapshot = await local.exportSyncSnapshot();
    expect(snapshot.music.sources.single.id, 'src-webdav');
    expect(snapshot.music.recent.map((item) => item.name), ['七里香', '稻香']);
    expect(snapshot.music.quality, '320k');
    expect(snapshot.music.sourceMode, MusicSourceSwitchMode.manual);
    expect(snapshot.music.manualSourceId, 'src-webdav');
    expect(snapshot.music.coverMode, MusicCoverDisplayMode.coverOnly);

    final restored = await openStore();
    expect(
      await restored.applySyncSnapshot(
        SyncSnapshot.decode(snapshot.encode()),
        epoch: restored.profileEpoch,
      ),
      isTrue,
    );
    final music = MusicStore(restored.preferences, 'default')..load();
    expect(music.lxSources.single.id, 'src-webdav');
    expect(music.recent.map((item) => item.name), ['七里香', '稻香']);
    expect(music.musicQuality, '320k');
    expect(music.sourceSwitchMode, MusicSourceSwitchMode.manual);
    expect(music.manualSourceId, 'src-webdav');
    expect(music.coverDisplayMode, MusicCoverDisplayMode.coverOnly);
  });
}
