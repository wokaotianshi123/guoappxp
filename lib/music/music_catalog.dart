import 'dart:convert';

import 'package:http/http.dart' as http;

import 'music_models.dart';

class MusicCatalogFailure implements Exception {
  MusicCatalogFailure(this.message);
  final String message;

  @override
  String toString() => message;
}

class MusicCatalogSort {
  const MusicCatalogSort(this.id, this.label);
  final String id;
  final String label;
}

/// 从落雪音乐移动端移植的内置歌单 / 排行榜数据源。
///
/// 只处理“浏览、取歌单详情、取排行榜歌曲”这三件事；播放地址仍由 UI 侧
/// 交给 LX 自定义音源解析。平台接口的会话 / 登录信息不在这里处理，使用公开
/// 网页 API，维持和 lx-music 相同的数据来源和字段。
class MusicCatalogService {
  MusicCatalogService([http.Client? client])
    : _client = client ?? http.Client(),
      _ownsClient = client == null;

  static const _pageSize = 30;
  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/135.0.0.0 Safari/537.36';
  static const _miguUa =
      'Mozilla/5.0 (iPhone; CPU iPhone OS 13_2_3 like Mac OS X) '
      'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/13.0.3 '
      'Mobile/15E148 Safari/604.1';

  final http.Client _client;
  final bool _ownsClient;

  void dispose() {
    if (_ownsClient) _client.close();
  }

  List<MusicCatalogSort> sortsFor(MusicPlatform source) => switch (source) {
    MusicPlatform.tx => const [MusicCatalogSort('recommend', '推荐')],
    MusicPlatform.kg => const [
      MusicCatalogSort('recommend', '推荐'),
      MusicCatalogSort('hot', '最热'),
      MusicCatalogSort('new', '最新'),
      MusicCatalogSort('hot_collect', '热藏'),
      MusicCatalogSort('rise', '飙升'),
    ],
    MusicPlatform.kw => const [
      MusicCatalogSort('hot', '最热'),
      MusicCatalogSort('new', '最新'),
    ],
    MusicPlatform.wy => const [
      MusicCatalogSort('hot', '最热'),
      MusicCatalogSort('new', '最新'),
    ],
    MusicPlatform.mg => const [MusicCatalogSort('recommend', '推荐')],
    MusicPlatform.local => const [MusicCatalogSort('recommend', '推荐')],
  };

  String defaultSort(MusicPlatform source) => sortsFor(source).first.id;

  Future<List<MusicCollectionInfo>> playlists(
    MusicPlatform source, {
    String? sort,
    int page = 1,
  }) async {
    final order = (sort == null || sort.isEmpty) ? defaultSort(source) : sort;
    try {
      return switch (source) {
        MusicPlatform.wy => await _wyPlaylists(order, page),
        MusicPlatform.kw => await _kwPlaylists(order, page),
        MusicPlatform.tx => await _txPlaylists(page),
        MusicPlatform.kg => await _kgPlaylists(order, page),
        MusicPlatform.mg => await _mgPlaylists(page),
        MusicPlatform.local => const [],
      };
    } on MusicCatalogFailure {
      rethrow;
    } catch (error) {
      throw MusicCatalogFailure('载入内置歌单失败：$error');
    }
  }

  Future<List<MusicCollectionInfo>> boards(MusicPlatform source) async {
    try {
      return switch (source) {
        MusicPlatform.wy => await _wyBoards(),
        MusicPlatform.kw => await _kwBoards(),
        MusicPlatform.tx => await _txBoards(),
        MusicPlatform.kg => await _kgBoards(),
        MusicPlatform.mg => await _mgBoards(),
        MusicPlatform.local => const [],
      };
    } on MusicCatalogFailure {
      rethrow;
    } catch (error) {
      throw MusicCatalogFailure('载入排行榜失败：$error');
    }
  }

  Future<List<MusicSong>> collectionSongs(
    MusicCollectionInfo collection,
  ) async {
    try {
      return switch (collection.source) {
        MusicPlatform.wy => await _wySongs(collection.id),
        MusicPlatform.kw =>
          collection.kind == MusicCollectionKind.board
              ? await _kwBoardSongs(collection.id)
              : await _kwPlaylistSongs(collection.id),
        MusicPlatform.tx =>
          collection.kind == MusicCollectionKind.board
              ? await _txBoardSongs(collection.id)
              : await _txPlaylistSongs(collection.id),
        MusicPlatform.kg =>
          collection.kind == MusicCollectionKind.board
              ? await _kgBoardSongs(collection.id)
              : await _kgPlaylistSongs(collection.id),
        MusicPlatform.mg =>
          collection.kind == MusicCollectionKind.board
              ? await _mgBoardSongs(collection.id)
              : await _mgPlaylistSongs(collection.id),
        MusicPlatform.local => const [],
      };
    } on MusicCatalogFailure {
      rethrow;
    } catch (error) {
      throw MusicCatalogFailure('载入歌曲失败：$error');
    }
  }

  // ---------------------------------------------------------------- 网易云

  Future<List<MusicCollectionInfo>> _wyPlaylists(String sort, int page) async {
    final uri = Uri.https('music.163.com', '/api/playlist/list', {
      'cat': '全部',
      'order': sort == 'new' ? 'new' : 'hot',
      'limit': '$_pageSize',
      'offset': '${(page - 1) * _pageSize}',
      'total': 'true',
    });
    final json = _map(
      await _json(uri, headers: {'Referer': 'https://music.163.com/'}),
    );
    final rows = _maps(json?['playlists']);
    return [
      for (final row in rows)
        if (_text(row['id']).isNotEmpty)
          MusicCollectionInfo(
            source: MusicPlatform.wy,
            id: _text(row['id']),
            name: _clean(row['name']),
            kind: MusicCollectionKind.playlist,
            cover: _text(row['coverImgUrl']),
            author: _text(_map(row['creator'])?['nickname']),
            description: _clean(row['description']),
            trackCount: _int(row['trackCount']),
            playCount: formatMusicCount(row['playCount']),
          ),
    ];
  }

  Future<List<MusicCollectionInfo>> _wyBoards() async {
    final json = _map(
      await _json(
        Uri.https('music.163.com', '/api/toplist'),
        headers: {'Referer': 'https://music.163.com/'},
      ),
    );
    final rows = _maps(json?['list']);
    return [
      for (final row in rows)
        if (_text(row['id']).isNotEmpty)
          MusicCollectionInfo(
            source: MusicPlatform.wy,
            id: _text(row['id']),
            name: _clean(row['name']),
            kind: MusicCollectionKind.board,
            cover: _text(row['coverImgUrl']),
            description: _clean(row['description']),
            trackCount: _int(row['trackCount']),
            playCount: formatMusicCount(row['playCount']),
            updateFrequency: _text(row['updateFrequency']),
          ),
    ];
  }

  Future<List<MusicSong>> _wySongs(String id) async {
    final uri = Uri.https('music.163.com', '/api/v3/playlist/detail', {
      'id': id,
      'n': '1000',
      's': '8',
    });
    final json = _map(
      await _json(uri, headers: {'Referer': 'https://music.163.com/'}),
    );
    final playlist =
        _map(json?['playlist']) ??
        _map(_map(json?['result'])?['playlist']) ??
        _map(json?['result']);
    final firstTracks = _maps(playlist?['tracks']);
    final ids = <int>[];
    final rawIds = playlist?['trackIds'];
    if (rawIds is List) {
      for (final item in rawIds) {
        final value = item is Map ? item['id'] : item;
        final parsed = int.tryParse(_text(value));
        if (parsed != null) ids.add(parsed);
      }
    }
    final songs = <MusicSong>[];
    final seen = <String>{};
    if (ids.isEmpty) {
      for (final row in firstTracks) {
        final song = _wySong(row);
        if (song != null && seen.add(song.id)) songs.add(song);
      }
      return songs;
    }
    // v3 接口只带前 10 首，完整歌曲需要按 trackIds 分批查详情。失败时保留
    // 前 10 首，至少不会让整个歌单空掉。
    for (var offset = 0; offset < ids.length; offset += 200) {
      final end = (offset + 200).clamp(0, ids.length);
      final batch = ids.sublist(offset, end);
      try {
        final detail = _map(
          await _json(
            Uri.https('music.163.com', '/api/song/detail', {
              'ids': jsonEncode(batch),
            }),
            headers: {'Referer': 'https://music.163.com/'},
          ),
        );
        for (final row in _maps(detail?['songs'])) {
          final song = _wySong(row);
          if (song != null && seen.add(song.id)) songs.add(song);
        }
      } catch (_) {
        break;
      }
    }
    for (final row in firstTracks) {
      final song = _wySong(row);
      if (song != null && seen.add(song.id)) songs.add(song);
    }
    return songs;
  }

  MusicSong? _wySong(Map<String, dynamic> row) {
    final id = _text(row['id'] ?? row['songmid']);
    if (id.isEmpty) return null;
    final name = _clean(row['name']);
    final artists = _joinArtists(row['artists'] ?? row['ar']);
    final albumMap = _map(row['album'] ?? row['al']);
    final album = _clean(albumMap?['name']);
    final albumId = _text(albumMap?['id']);
    final cover = _text(albumMap?['picUrl']);
    final durationMs = _int(row['duration'] ?? row['dt']);
    final info = <String, dynamic>{
      'songmid': id,
      'songId': id,
      'id': id,
      'name': name,
      'singer': artists,
      'albumName': album,
      'albumId': albumId,
      'interval': durationMs ~/ 1000,
      'img': cover,
      'source': MusicPlatform.wy.id,
    };
    return MusicSong(
      platform: MusicPlatform.wy,
      songId: id,
      name: name.isEmpty ? id : name,
      artists: artists,
      album: album,
      cover: cover,
      durationMs: durationMs,
      musicInfo: info,
    );
  }

  // ------------------------------------------------------------------ 酷我

  Future<List<MusicCollectionInfo>> _kwPlaylists(String sort, int page) async {
    final uri = Uri.parse(
      'https://wapi.kuwo.cn/api/pc/classify/playlist/getRcmPlayList'
      '?loginUid=0&loginSid=0&appUid=76039576&pn=$page&rn=$_pageSize'
      '&order=${sort == 'new' ? 'new' : 'hot'}',
    );
    final json = _map(
      await _json(uri, headers: {'Referer': 'https://www.kuwo.cn/'}),
    );
    if (_int(json?['code']) != 200) {
      throw MusicCatalogFailure('酷我歌单接口返回异常');
    }
    final rows = _maps(_map(json?['data'])?['data']);
    return [
      for (final row in rows)
        if (_text(row['id']).isNotEmpty)
          MusicCollectionInfo(
            source: MusicPlatform.kw,
            id: _text(row['id']),
            name: _clean(row['name']),
            kind: MusicCollectionKind.playlist,
            cover: _text(row['img']),
            author: _text(row['uname']),
            description: _clean(row['desc'] ?? row['info']),
            trackCount: _int(row['total']),
            playCount: formatMusicCount(row['listencnt'] ?? row['play_count']),
          ),
    ];
  }

  Future<List<MusicCollectionInfo>> _kwBoards() async {
    final json = _map(
      await _json(
        Uri.parse(
          'https://qukudata.kuwo.cn/q.k?op=query&cont=tree&node=2&pn=0'
          '&rn=1000&fmt=json&level=2',
        ),
        headers: {'Referer': 'https://www.kuwo.cn/'},
      ),
    );
    final boards = <MusicCollectionInfo>[];
    final seen = <String>{};
    void walk(Object? value) {
      if (value is Map) {
        final node = _map(value);
        if (node == null) return;
        if (_text(node['source']) == '1' &&
            _text(node['sourceid']).isNotEmpty &&
            seen.add(_text(node['sourceid']))) {
          boards.add(
            MusicCollectionInfo(
              source: MusicPlatform.kw,
              id: _text(node['sourceid']),
              name: _clean(node['name'] ?? node['disname']),
              kind: MusicCollectionKind.board,
              cover: _text(node['pic']),
              description: _clean(node['tips']),
              updateFrequency: _clean(node['info']),
              playCount: formatMusicCount(node['listen']),
            ),
          );
        }
        for (final child in node.values) {
          walk(child);
        }
      } else if (value is List) {
        for (final child in value) {
          walk(child);
        }
      }
    }

    walk(json?['child']);
    return boards;
  }

  Future<List<MusicSong>> _kwPlaylistSongs(String id) async {
    final uri = Uri.parse(
      'https://nplserver.kuwo.cn/pl.svc?op=getlistinfo&pid=$id&pn=0'
      '&rn=1000&encode=utf8&keyset=pl2012&identity=kuwo&pcmp4=1'
      '&vipver=MUSIC_9.0.5.0_W1&newver=1',
    );
    final json = _map(
      await _json(uri, headers: {'Referer': 'https://www.kuwo.cn/'}),
    );
    final rows = _maps(json?['musiclist']);
    return [
      for (final row in rows)
        if (_kwSong(row) case final song?) song,
    ];
  }

  Future<List<MusicSong>> _kwBoardSongs(String id) async {
    final uri = Uri.parse(
      'https://kbangserver.kuwo.cn/ksong.s?from=pc&fmt=json&pn=0&rn=300'
      '&type=bang&data=content&id=$id&show_copyright_off=0&pcmp4=1'
      '&isbang=1',
    );
    final json = _map(
      await _json(uri, headers: {'Referer': 'https://www.kuwo.cn/'}),
    );
    final rows = _maps(json?['musiclist']);
    return [
      for (final row in rows)
        if (_kwSong(row, board: true) case final song?) song,
    ];
  }

  MusicSong? _kwSong(Map<String, dynamic> row, {bool board = false}) {
    var id = _text(row['id'] ?? row['rid'] ?? row['musicrid']);
    if (id.startsWith('MUSIC_')) id = id.substring(6);
    if (id.isEmpty) return null;
    final name = _clean(row['name'] ?? row['title']);
    final artists = _clean(row['artist']);
    final album = _clean(row['album']);
    final albumId = _text(row['albumid'] ?? row['albumId']);
    final duration = _int(
      board ? row['song_duration'] ?? row['duration'] : row['duration'],
    );
    final cover = _firstText([
      row['albumpic'],
      row['musicPic'],
      row['artistPic'],
      board ? row['pic'] : null,
    ]);
    final info = <String, dynamic>{
      'songmid': id,
      'songId': id,
      'id': id,
      'rid': id,
      'musicrid': 'MUSIC_$id',
      'name': name,
      'singer': artists,
      'albumName': album,
      'albumId': albumId,
      'interval': duration,
      'img': cover,
      'source': MusicPlatform.kw.id,
    };
    return MusicSong(
      platform: MusicPlatform.kw,
      songId: id,
      name: name.isEmpty ? id : name,
      artists: artists,
      album: album,
      cover: cover,
      durationMs: duration * 1000,
      musicInfo: info,
    );
  }

  // -------------------------------------------------------------------- QQ

  Future<List<MusicCollectionInfo>> _txPlaylists(int page) async {
    final payload = {
      'comm': {'cv': 1602, 'ct': 20},
      'playlist': {
        'module': 'music.playlist.PlaylistSquare',
        'method': 'GetRecommendWhole',
        'param': {
          'IsReqFeed': true,
          'FeedReq': {'From': (page - 1) * _pageSize, 'Size': _pageSize},
        },
      },
    };
    final uri = Uri.https('u.y.qq.com', '/cgi-bin/musicu.fcg', {
      'loginUin': '0',
      'hostUin': '0',
      'format': 'json',
      'inCharset': 'utf-8',
      'outCharset': 'utf-8',
      'notice': '0',
      'platform': 'wk_v15.json',
      'needNewCode': '0',
      'data': jsonEncode(payload),
    });
    final json = _map(
      await _json(uri, headers: {'Referer': 'https://y.qq.com/'}),
    );
    if (_int(json?['code']) != 0) {
      throw MusicCatalogFailure('QQ 音乐歌单接口返回异常');
    }
    final feed = _map(_map(_map(json?['playlist'])?['data'])?['FeedRsp']);
    final rows = _maps(feed?['List']);
    final result = <MusicCollectionInfo>[];
    for (final row in rows) {
      final basic = _map(_map(row['Playlist'])?['basic']);
      if (basic == null) continue;
      final id = _text(basic['tid']);
      if (id.isEmpty) continue;
      final cover = _map(basic['cover']);
      result.add(
        MusicCollectionInfo(
          source: MusicPlatform.tx,
          id: id,
          name: _clean(basic['title']),
          kind: MusicCollectionKind.playlist,
          cover: _firstText([cover?['medium_url'], cover?['default_url']]),
          author: _clean(_map(basic['creator'])?['nick']),
          description: _clean(basic['desc']),
          trackCount: _int(basic['song_cnt']),
          playCount: formatMusicCount(basic['play_cnt']),
        ),
      );
    }
    return result;
  }

  Future<List<MusicCollectionInfo>> _txBoards() async {
    final uri = Uri.parse(
      'https://c.y.qq.com/v8/fcg-bin/fcg_myqq_toplist.fcg?g_tk=1928093487'
      '&inCharset=utf-8&outCharset=utf-8&notice=0&format=json&uin=0'
      '&needNewCode=1&platform=h5',
    );
    final json = _map(
      await _json(uri, headers: {'Referer': 'https://y.qq.com/'}),
    );
    final rows = _maps(_map(json?['data'])?['topList']);
    return [
      for (final row in rows)
        if (_text(row['id']).isNotEmpty)
          MusicCollectionInfo(
            source: MusicPlatform.tx,
            id: _text(row['id']),
            name: _qqBoardName(_text(row['topTitle'])),
            kind: MusicCollectionKind.board,
            cover: _text(row['picUrl']),
            trackCount: _int(
              row['songList'] is List ? (row['songList'] as List).length : 0,
            ),
            playCount: formatMusicCount(row['listenCount']),
            description: _qqBoardSongs(row['songList']),
          ),
    ];
  }

  String _qqBoardName(String title) {
    var name = title;
    if (name.startsWith('巅峰榜·')) name = name.substring(4);
    if (name.isNotEmpty && !name.endsWith('榜')) name = '$name榜';
    return _clean(name);
  }

  String _qqBoardSongs(Object? value) {
    final rows = _maps(value);
    return rows
        .take(3)
        .map((row) => '${_text(row['songname'])} · ${_text(row['singername'])}')
        .where((line) => line != ' · ')
        .join('\n');
  }

  Future<List<MusicSong>> _txPlaylistSongs(String id) async {
    final uri = Uri.https(
      'c.y.qq.com',
      '/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg',
      {
        'type': '1',
        'json': '1',
        'utf8': '1',
        'onlysong': '0',
        'new_format': '1',
        'disstid': id,
        'loginUin': '0',
        'hostUin': '0',
        'format': 'json',
        'inCharset': 'utf8',
        'outCharset': 'utf-8',
        'notice': '0',
        'platform': 'yqq.json',
        'needNewCode': '0',
      },
    );
    final json = _map(
      await _json(
        uri,
        headers: {
          'Origin': 'https://y.qq.com',
          'Referer': 'https://y.qq.com/n/yqq/playsquare/$id.html',
        },
      ),
    );
    final rows = _maps(_map(_maps(json?['cdlist']).firstOrNull)?['songlist']);
    return [
      for (final row in rows)
        if (_txSong(row) case final song?) song,
    ];
  }

  Future<List<MusicSong>> _txBoardSongs(String id) async {
    final payload = {
      'toplist': {
        'module': 'musicToplist.ToplistInfoServer',
        'method': 'GetDetail',
        'param': {'topid': int.tryParse(id) ?? id, 'num': 300, 'period': ''},
      },
      'comm': {'uin': 0, 'format': 'json', 'ct': 20, 'cv': 1859},
    };
    final uri = Uri.https('u.y.qq.com', '/cgi-bin/musicu.fcg');
    final json = _map(
      await _json(
        uri,
        method: 'POST',
        body: jsonEncode(payload),
        headers: {
          'Content-Type': 'application/json',
          'Origin': 'https://y.qq.com',
          'Referer': 'https://y.qq.com/',
        },
      ),
    );
    if (_int(json?['code']) != 0) {
      throw MusicCatalogFailure('QQ 音乐排行榜接口返回异常');
    }
    final rows = _maps(_map(_map(json?['toplist'])?['data'])?['songInfoList']);
    return [
      for (final row in rows)
        if (_txSong(row) case final song?) song,
    ];
  }

  MusicSong? _txSong(Map<String, dynamic> row) {
    final songmid = _text(row['mid']);
    if (songmid.isEmpty) return null;
    final name = _clean(row['title'] ?? row['name']);
    final artists = _joinArtists(row['singer']);
    final albumMap = _map(row['album']);
    final album = _clean(albumMap?['name']);
    final albumMid = _text(albumMap?['mid']);
    final albumId = _text(albumMap?['id']);
    final interval = _int(row['interval']);
    final file = _map(row['file']);
    final cover = album.isEmpty || album == '空'
        ? _txSingerCover(row['singer'])
        : albumMid.isEmpty
        ? ''
        : 'https://y.gtimg.cn/music/photo_new/T002R500x500M000$albumMid.jpg';
    final songId = _text(row['id']);
    final info = <String, dynamic>{
      'songmid': songmid,
      'songId': songId,
      'id': songId.isEmpty ? songmid : songId,
      'media_mid': _text(file?['media_mid']),
      'strMediaMid': _text(file?['media_mid']),
      'albumMid': albumMid,
      'name': name,
      'singer': artists,
      'albumName': album,
      'albumId': albumId,
      'interval': interval,
      'img': cover,
      'source': MusicPlatform.tx.id,
    };
    return MusicSong(
      platform: MusicPlatform.tx,
      songId: songmid,
      name: name.isEmpty ? songmid : name,
      artists: artists,
      album: album,
      cover: cover,
      durationMs: interval * 1000,
      musicInfo: info,
    );
  }

  String _txSingerCover(Object? singers) {
    final list = _maps(singers);
    if (list.isEmpty) return '';
    final mid = _text(list.first['mid']);
    return mid.isEmpty
        ? ''
        : 'https://y.gtimg.cn/music/photo_new/T001R500x500M000$mid.jpg';
  }

  // ------------------------------------------------------------------ 酷狗

  Future<List<MusicCollectionInfo>> _kgPlaylists(String sort, int page) async {
    const sortIds = {
      'recommend': '5',
      'hot': '6',
      'new': '7',
      'hot_collect': '3',
      'rise': '8',
    };
    final t = sortIds[sort] ?? '5';
    final uri = Uri.parse(
      'http://www2.kugou.kugou.com/yueku/v9/special/getSpecial'
      '?is_ajax=1&cdn=cdn&t=$t&c=&p=$page',
    );
    final json = _map(
      await _json(uri, headers: {'Referer': 'https://www.kugou.com/'}),
    );
    final rows = _maps(json?['special_db']);
    return [
      for (final row in rows)
        if (_text(row['specialid']).isNotEmpty)
          MusicCollectionInfo(
            source: MusicPlatform.kg,
            id: _text(row['specialid']),
            name: _clean(row['specialname']),
            kind: MusicCollectionKind.playlist,
            cover: _text(row['img'] ?? row['imgurl']),
            author: _text(row['nickname']),
            description: _clean(row['intro']),
            trackCount: _int(row['song_count']),
            playCount: formatMusicCount(row['total_play_count']),
            updateFrequency: _text(row['publish_time']),
          ),
    ];
  }

  Future<List<MusicCollectionInfo>> _kgBoards() async {
    final uri = Uri.parse(
      'http://mobilecdnbj.kugou.com/api/v5/rank/list?version=9108&plat=0'
      '&showtype=2&parentid=0&apiver=6&area_code=1&withsong=0',
    );
    final json = _map(
      await _json(uri, headers: {'Referer': 'https://www.kugou.com/'}),
    );
    final rows = _maps(_map(json?['data'])?['info']);
    return [
      for (final row in rows)
        if (_text(row['rankid']).isNotEmpty && _int(row['isvol']) == 1)
          MusicCollectionInfo(
            source: MusicPlatform.kg,
            id: _text(row['rankid']),
            name: _clean(row['rankname']),
            kind: MusicCollectionKind.board,
            cover: _text(row['imgurl']).replaceAll('{size}', '240'),
            description: _clean(row['intro']),
            updateFrequency: _text(row['update_frequency']),
            playCount: formatMusicCount(row['play_times']),
          ),
    ];
  }

  Future<List<MusicSong>> _kgPlaylistSongs(String id) async {
    final uri = Uri.parse(
      'http://www2.kugou.kugou.com/yueku/v9/special/single/'
      '$id-5-9999.html',
    );
    final text = await _httpText(
      uri,
      headers: {'Referer': 'https://www.kugou.com/'},
    );
    final match = RegExp(
      r'global\.data = (\[.+\]);',
      dotAll: true,
    ).firstMatch(text);
    if (match == null) {
      throw MusicCatalogFailure('酷狗歌单内容无法解析');
    }
    final decoded = jsonDecode(match.group(1)!);
    if (decoded is! List) throw MusicCatalogFailure('酷狗歌单内容无法解析');
    final rows = _maps(decoded);
    return [
      for (final row in rows)
        if (_kgSong(row, playlist: true) case final song?) song,
    ];
  }

  Future<List<MusicSong>> _kgBoardSongs(String id) async {
    final uri = Uri.parse(
      'http://mobilecdnbj.kugou.com/api/v3/rank/song?version=9108'
      '&ranktype=1&plat=0&pagesize=500&area_code=1&page=1&rankid=$id'
      '&with_res_tag=0&show_portrait_mv=1',
    );
    final json = _map(
      await _json(uri, headers: {'Referer': 'https://www.kugou.com/'}),
    );
    final rows = _maps(_map(json?['data'])?['info']);
    return [
      for (final row in rows)
        if (_kgSong(row) case final song?) song,
    ];
  }

  MusicSong? _kgSong(Map<String, dynamic> row, {bool playlist = false}) {
    var hash = _text(row['hash']);
    if (hash.isEmpty) hash = _text(row['FileHash']);
    final audioId = _firstText([
      row['audio_id'],
      row['audioId'],
      row['songmid'],
      row['MixSongID'],
      row['ID'],
    ]);
    if (hash.isEmpty && audioId.isEmpty) return null;
    final name = _clean(row['songname'] ?? row['SongName']);
    final artists = _firstText([
      _joinArtists(row['authors']),
      _joinArtists(row['singers']),
      _joinArtists(row['singer']),
      _joinArtists(row['singername']),
    ]);
    final album = _clean(
      row['album_name'] ?? row['remark'] ?? row['albumName'],
    );
    final albumId = _text(row['album_id'] ?? row['albumId']);
    final durationSeconds = playlist
        ? (_int(row['duration']) / 1000).round()
        : _int(row['duration']);
    final cover = _firstText([
      _map(row['trans_param'])?['union_cover'],
      row['img'],
      row['imgurl'],
    ]).replaceAll('{size}', '240');
    final info = <String, dynamic>{
      'songmid': audioId,
      'songId': audioId,
      'id': audioId,
      'hash': hash,
      'name': name,
      'singer': artists,
      'albumName': album,
      'albumId': albumId,
      'interval': durationSeconds,
      'img': cover,
      'source': MusicPlatform.kg.id,
    };
    return MusicSong(
      platform: MusicPlatform.kg,
      songId: audioId.isNotEmpty ? audioId : hash,
      name: name.isEmpty ? (audioId.isNotEmpty ? audioId : hash) : name,
      artists: artists,
      album: album,
      cover: cover,
      durationMs: durationSeconds * 1000,
      musicInfo: info,
    );
  }

  // ------------------------------------------------------------------ 咪咕

  Future<List<MusicCollectionInfo>> _mgPlaylists(int page) async {
    final uri = Uri.parse(
      'https://app.c.nf.migu.cn/pc/bmw/page-data/'
      'playlist-square-recommend/v1.0?templateVersion=2&pageNo=$page',
    );
    final json = _map(
      await _json(
        uri,
        headers: {'User-Agent': _miguUa, 'Referer': 'https://m.music.migu.cn/'},
      ),
    );
    final rows = <MusicCollectionInfo>[];
    final seen = <String>{};
    void walk(Object? value) {
      if (value is Map) {
        final node = _map(value);
        if (node != null) {
          final id = _text(node['resId']);
          if (_text(node['resType']) == '2021' &&
              id.isNotEmpty &&
              seen.add(id)) {
            rows.add(
              MusicCollectionInfo(
                source: MusicPlatform.mg,
                id: id,
                name: _clean(node['txt']),
                kind: MusicCollectionKind.playlist,
                cover: _text(node['img']),
                description: _clean(node['txt2']),
                author: _text(node['author'] ?? node['userName']),
              ),
            );
          }
          for (final child in node.values) {
            walk(child);
          }
        }
      } else if (value is List) {
        for (final child in value) {
          walk(child);
        }
      }
    }

    walk(json?['data']);
    return rows.take(_pageSize).toList();
  }

  Future<List<MusicCollectionInfo>> _mgBoards() async {
    final uri = Uri.parse(
      'https://app.c.nf.migu.cn/pc/bmw/rank/rank-index/v1.0',
    );
    final json = _map(
      await _json(
        uri,
        headers: {
          'User-Agent': _miguUa,
          'Referer': 'https://app.c.nf.migu.cn/',
        },
      ),
    );
    final rows = <MusicCollectionInfo>[];
    final seen = <String>{};
    void walk(Object? value) {
      if (value is Map) {
        final node = _map(value);
        if (node != null) {
          final id = _text(node['rankId']);
          if (id.isNotEmpty && seen.add(id)) {
            rows.add(
              MusicCollectionInfo(
                source: MusicPlatform.mg,
                id: id,
                name: _clean(node['rankName']),
                kind: MusicCollectionKind.board,
                cover: _text(node['imageUrl']),
              ),
            );
          }
          for (final child in node.values) {
            walk(child);
          }
        }
      } else if (value is List) {
        for (final child in value) {
          walk(child);
        }
      }
    }

    walk(json?['data']);
    return rows;
  }

  Future<List<MusicSong>> _mgPlaylistSongs(String id) async {
    final songs = <MusicSong>[];
    final seen = <String>{};
    var url = Uri.parse(
      'https://app.c.nf.migu.cn/MIGUM3.0/resource/playlist/song/v2.0'
      '?pageNo=1&pageSize=50&playlistId=$id',
    );
    final headers = {
      'User-Agent': _miguUa,
      'Referer': 'https://m.music.migu.cn/',
    };
    final first = _map(await _json(url, headers: headers));
    final data = _map(first?['data']);
    final total = _int(data?['totalCount']);
    var page = 2;
    var rows = _maps(data?['songList']);
    while (true) {
      for (final row in rows) {
        final song = _mgSong(row);
        if (song != null && seen.add(song.id)) songs.add(song);
      }
      if (rows.length < 50 || (total > 0 && songs.length >= total)) break;
      if (++page > 20) break;
      url = Uri.parse(
        'https://app.c.nf.migu.cn/MIGUM3.0/resource/playlist/song/v2.0'
        '?pageNo=$page&pageSize=50&playlistId=$id',
      );
      final next = _map(await _json(url, headers: headers));
      rows = _maps(_map(next?['data'])?['songList']);
      if (rows.isEmpty) break;
    }
    return songs;
  }

  Future<List<MusicSong>> _mgBoardSongs(String id) async {
    final uri = Uri.parse(
      'https://app.c.nf.migu.cn/MIGUM2.0/v1.0/content/'
      'querycontentbyId.do?columnId=$id&needAll=0',
    );
    final json = _map(
      await _json(
        uri,
        headers: {'User-Agent': _miguUa, 'Referer': 'https://m.music.migu.cn/'},
      ),
    );
    final rows = _maps(_map(json?['columnInfo'])?['contents']);
    final songs = <MusicSong>[];
    for (final row in rows) {
      final object = _map(row['objectInfo']);
      if (object == null) continue;
      final song = _mgBoardObject(object);
      if (song != null) songs.add(song);
    }
    return songs;
  }

  MusicSong? _mgSong(Map<String, dynamic> row) {
    final songId = _text(row['songId']);
    final copyrightId = _text(row['copyrightId']);
    final id = songId.isNotEmpty ? songId : copyrightId;
    if (id.isEmpty) return null;
    final name = _clean(_firstText([row['name'], row['songName']]));
    final artists = _joinArtists(row['singerList'] ?? row['artists']);
    final album = _clean(row['album']);
    final albumId = _text(row['albumId']);
    final duration = _int(row['duration']);
    var cover = _firstText([row['img3'], row['img2'], row['img1']]);
    if (cover.isNotEmpty && !cover.startsWith('http')) {
      cover = cover.startsWith('/')
          ? 'https://d.musicapp.migu.cn$cover'
          : 'https://d.musicapp.migu.cn/$cover';
    }
    final info = <String, dynamic>{
      'songmid': songId,
      'songId': songId,
      'copyrightId': copyrightId,
      'id': id,
      'name': name,
      'singer': artists,
      'albumName': album,
      'albumId': albumId,
      'interval': duration,
      'img': cover,
      'lrcUrl': _text(row['lrcUrl']),
      'mrcUrl': _text(row['mrcUrl']),
      'source': MusicPlatform.mg.id,
    };
    return MusicSong(
      platform: MusicPlatform.mg,
      songId: id,
      name: name.isEmpty ? id : name,
      artists: artists,
      album: album,
      cover: cover,
      durationMs: duration * 1000,
      musicInfo: info,
    );
  }

  MusicSong? _mgBoardObject(Map<String, dynamic> row) {
    final songId = _text(row['songId']);
    final copyrightId = _text(row['copyrightId']);
    final id = songId.isNotEmpty ? songId : copyrightId;
    if (id.isEmpty) return null;
    final name = _clean(_firstText([row['songName'], row['name']]));
    final artists = _joinArtists(row['artists'] ?? row['singerList']);
    final album = _clean(row['album']);
    final albumId = _text(row['albumId']);
    final images = _maps(row['albumImgs']);
    var cover = images.isEmpty
        ? ''
        : _text(images.first['img'] ?? images.first['webpImg']);
    final length = _text(row['length']);
    final duration = length.contains(':')
        ? _hmsSeconds(length)
        : _int(row['duration']);
    final info = <String, dynamic>{
      'songmid': songId,
      'songId': songId,
      'copyrightId': copyrightId,
      'id': id,
      'name': name,
      'singer': artists,
      'albumName': album,
      'albumId': albumId,
      'interval': duration,
      'img': cover,
      'lrcUrl': _text(row['lrcUrl']),
      'mrcUrl': _text(row['mrcUrl']),
      'source': MusicPlatform.mg.id,
    };
    return MusicSong(
      platform: MusicPlatform.mg,
      songId: id,
      name: name.isEmpty ? id : name,
      artists: artists,
      album: album,
      cover: cover,
      durationMs: duration * 1000,
      musicInfo: info,
    );
  }

  int _hmsSeconds(String text) {
    final parts = text
        .split(':')
        .map((part) => int.tryParse(part) ?? 0)
        .toList();
    if (parts.length == 3) return parts[0] * 3600 + parts[1] * 60 + parts[2];
    if (parts.length == 2) return parts[0] * 60 + parts[1];
    return parts.isEmpty ? 0 : parts.last;
  }

  // --------------------------------------------------------------- 网络与解析

  Future<Object?> _json(
    Uri uri, {
    Map<String, String> headers = const {},
    String method = 'GET',
    String? body,
  }) async {
    final text = await _httpText(
      uri,
      headers: headers,
      method: method,
      body: body,
    );
    try {
      return jsonDecode(text);
    } catch (_) {
      throw MusicCatalogFailure('${uri.host}返回的内容无法解析');
    }
  }

  Future<String> _httpText(
    Uri uri, {
    Map<String, String> headers = const {},
    String method = 'GET',
    String? body,
  }) async {
    final requestHeaders = <String, String>{'User-Agent': _ua, ...headers};
    final upper = method.toUpperCase();
    final response =
        await (upper == 'POST'
                ? _client.post(uri, headers: requestHeaders, body: body)
                : _client.get(uri, headers: requestHeaders))
            .timeout(const Duration(seconds: 20));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw MusicCatalogFailure('${uri.host}返回 HTTP ${response.statusCode}');
    }
    return utf8.decode(response.bodyBytes, allowMalformed: true);
  }

  Map<String, dynamic>? _map(Object? value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) {
      return value.map((key, item) => MapEntry('$key', item));
    }
    return null;
  }

  List<Map<String, dynamic>> _maps(Object? value) {
    if (value is! List) return const [];
    return [
      for (final item in value)
        if (_map(item) case final map?) map,
    ];
  }

  String _firstText(List<Object?> values) {
    for (final value in values) {
      final text = _text(value);
      if (text.isNotEmpty) return text;
    }
    return '';
  }

  String _joinArtists(Object? value) {
    if (value is! List) return _clean(value);
    final names = <String>[];
    for (final item in value) {
      if (item is Map) {
        final name = _clean(
          _firstText([
            item['name'],
            item['author_name'],
            item['author'],
            item['singerName'],
          ]),
        );
        if (name.isNotEmpty) names.add(name);
      } else {
        final name = _clean(item);
        if (name.isNotEmpty) names.add(name);
      }
    }
    return names.join(' / ');
  }

  String _clean(Object? value) {
    var text = '${value ?? ''}';
    text = text.replaceAll(RegExp(r'<[^>]+>'), '');
    const escaped = {
      '&amp;': '&',
      '&quot;': '"',
      '&#39;': "'",
      '&apos;': "'",
      '&lt;': '<',
      '&gt;': '>',
      '&nbsp;': ' ',
    };
    for (final entry in escaped.entries) {
      text = text.replaceAll(entry.key, entry.value);
    }
    return text.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  String _text(Object? value) => value == null ? '' : '$value'.trim();

  int _int(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse('$value') ?? 0;
  }
}
