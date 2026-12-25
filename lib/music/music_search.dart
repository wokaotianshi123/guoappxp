import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'music_models.dart';

class MusicSearchFailure implements Exception {
  MusicSearchFailure(this.message);
  final String message;

  @override
  String toString() => message;
}

/// 应用侧的平台搜索：落雪音源只负责播放地址 / 歌词 / 封面，歌名与歌手
/// 由酷我、酷狗、QQ 音乐、网易云、咪咕这几个公开搜索接口提供。
class MusicSearchService {
  MusicSearchService([http.Client? client])
    : _client = client ?? http.Client(),
      _ownsClient = client == null;

  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/135.0.0.0 Safari/537.36';

  final http.Client _client;
  final bool _ownsClient;

  void dispose() {
    if (_ownsClient) _client.close();
  }

  Future<List<MusicSong>> search(
    MusicPlatform platform,
    String query, {
    int limit = 20,
  }) async {
    final text = query.trim();
    if (text.isEmpty) return const [];
    final count = limit.clamp(1, 50);
    try {
      return switch (platform) {
        MusicPlatform.tx => await _qq(text, count),
        MusicPlatform.kg => await _kugou(text, count),
        MusicPlatform.kw => await _kuwo(text, count),
        MusicPlatform.wy => await _netease(text, count),
        MusicPlatform.mg => await _migu(text, count),
        MusicPlatform.local => const [],
      };
    } on MusicSearchFailure {
      rethrow;
    } catch (error) {
      throw MusicSearchFailure('搜索失败：$error');
    }
  }

  /// 所有平台一起搜歌曲。单个平台失败不影响其他平台；全部失败才抛错。
  Future<List<MusicSong>> searchAll(String query, {int limit = 20}) async {
    final text = query.trim();
    if (text.isEmpty) return const [];
    var failed = 0;
    final groups = await Future.wait(
      MusicPlatform.onlineValues.map((platform) async {
        try {
          return await search(platform, text, limit: limit);
        } catch (_) {
          failed++;
          return <MusicSong>[];
        }
      }),
    );
    if (failed == MusicPlatform.onlineValues.length) {
      throw MusicSearchFailure('所有平台搜索失败');
    }
    return _interleave(groups);
  }

  Future<List<MusicCollectionInfo>> searchPlaylists(
    MusicPlatform platform,
    String query, {
    int limit = 20,
  }) async {
    final text = query.trim();
    if (text.isEmpty) return const [];
    final count = limit.clamp(1, 50);
    try {
      return switch (platform) {
        MusicPlatform.tx => await _txPlaylists(text, count),
        MusicPlatform.kg => await _kgPlaylists(text, count),
        MusicPlatform.kw => await _kwPlaylists(text, count),
        MusicPlatform.wy => await _wyPlaylists(text, count),
        MusicPlatform.mg => await _mgPlaylists(text, count),
        MusicPlatform.local => const [],
      };
    } on MusicSearchFailure {
      rethrow;
    } catch (error) {
      throw MusicSearchFailure('歌单搜索失败：$error');
    }
  }

  Future<List<MusicCollectionInfo>> searchPlaylistsAll(
    String query, {
    int limit = 20,
  }) async {
    final text = query.trim();
    if (text.isEmpty) return const [];
    var failed = 0;
    final groups = await Future.wait(
      MusicPlatform.onlineValues.map((platform) async {
        try {
          return await searchPlaylists(platform, text, limit: limit);
        } catch (_) {
          failed++;
          return <MusicCollectionInfo>[];
        }
      }),
    );
    if (failed == MusicPlatform.onlineValues.length) {
      throw MusicSearchFailure('所有平台歌单搜索失败');
    }
    return _interleave(groups);
  }

  List<T> _interleave<T>(List<List<T>> groups) {
    final out = <T>[];
    var index = 0;
    while (true) {
      var added = false;
      for (final group in groups) {
        if (index >= group.length) continue;
        out.add(group[index]);
        added = true;
      }
      if (!added) break;
      index++;
    }
    return out;
  }

  Future<List<MusicCollectionInfo>> _wyPlaylists(
    String query,
    int limit,
  ) async {
    final json = _map(
      await _get(
        Uri.https('music.163.com', '/api/search/get/web', {
          's': query,
          'type': '1000',
          'offset': '0',
          'total': 'true',
          'limit': '$limit',
        }),
        {'Referer': 'https://music.163.com/'},
      ),
    );
    if (json == null || _integer(json['code']) != 200) {
      throw MusicSearchFailure('网易云歌单搜索失败');
    }
    final rows = _maps(_map(json['result'])?['playlists']);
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
            trackCount: _integer(row['trackCount']),
            playCount: formatMusicCount(row['playCount']),
          ),
    ];
  }

  Future<List<MusicCollectionInfo>> _kwPlaylists(
    String query,
    int limit,
  ) async {
    final uri = Uri.parse(
      'https://search.kuwo.cn/r.s?all=${Uri.encodeQueryComponent(query)}'
      '&pn=0&rn=$limit&rformat=json&encoding=utf8&ver=mbox'
      '&vipver=MUSIC_8.7.7.0_BCS37&plat=pc&devid=28156413&ft=playlist'
      '&pay=0&needliveshow=0',
    );
    final raw = await _getText(uri, {'Referer': 'https://www.kuwo.cn/'});
    Object? decoded;
    try {
      final text = raw
          .replaceAllMapped(
            RegExp(
              r"('(?=(,\s*')))|('(?=:))|((?<=([:,]\s*))')|((?<={)')|('(?=}))",
            ),
            (_) => '"',
          )
          .replaceAll(r"\'", "'");
      decoded = jsonDecode(text);
    } catch (_) {
      throw MusicSearchFailure('酷我歌单搜索结果无法解析');
    }
    final json = _map(decoded);
    if (json == null) throw MusicSearchFailure('酷我歌单搜索结果无法解析');
    final rows = _maps(json['abslist']);
    return [
      for (final row in rows)
        if (_text(row['playlistid'] ?? row['DC_TARGETID']).isNotEmpty)
          MusicCollectionInfo(
            source: MusicPlatform.kw,
            id: _text(row['playlistid'] ?? row['DC_TARGETID']),
            name: _clean(row['name']),
            kind: MusicCollectionKind.playlist,
            cover: _text(row['pic'] ?? row['hts_pic']),
            author: _clean(row['nickname']),
            description: _clean(row['intro']),
            trackCount: _integer(row['songnum']),
            playCount: formatMusicCount(row['playcnt']),
          ),
    ];
  }

  Future<List<MusicCollectionInfo>> _kgPlaylists(
    String query,
    int limit,
  ) async {
    final uri = Uri.parse(
      'http://msearchretry.kugou.com/api/v3/search/special'
      '?keyword=${Uri.encodeQueryComponent(query)}&page=1&pagesize=$limit'
      '&showtype=10&filter=0&version=7910&sver=2',
    );
    final json = _map(await _get(uri, {'Referer': 'https://www.kugou.com/'}));
    if (_integer(json?['errcode']) != 0) {
      throw MusicSearchFailure('酷狗歌单搜索失败');
    }
    final rows = _maps(_map(json?['data'])?['info']);
    return [
      for (final row in rows)
        if (_text(row['specialid']).isNotEmpty)
          MusicCollectionInfo(
            source: MusicPlatform.kg,
            id: _text(row['specialid']),
            name: _clean(row['specialname']),
            kind: MusicCollectionKind.playlist,
            cover: _text(row['imgurl'] ?? row['img']),
            author: _clean(row['nickname']),
            description: _clean(row['intro']),
            trackCount: _integer(row['songcount']),
            playCount: formatMusicCount(row['playcount']),
          ),
    ];
  }

  Future<List<MusicCollectionInfo>> _txPlaylists(
    String query,
    int limit,
  ) async {
    final uri = Uri.https(
      'c.y.qq.com',
      '/soso/fcgi-bin/client_music_search_songlist',
      {
        'page_no': '0',
        'num_per_page': '$limit',
        'format': 'json',
        'query': query,
        'remoteplace': 'txt.yqq.playlist',
        'inCharset': 'utf8',
        'outCharset': 'utf-8',
      },
    );
    final json = _map(
      await _get(uri, {
        'Referer': 'https://y.qq.com/portal/search.html',
        'User-Agent': 'Mozilla/5.0 (compatible; MSIE 9.0; Windows NT 6.1; WOW64; Trident/5.0)',
      }),
    );
    if (_integer(json?['code']) != 0) {
      throw MusicSearchFailure('QQ 音乐歌单搜索失败');
    }
    final rows = _maps(_map(json?['data'])?['list']);
    return [
      for (final row in rows)
        if (_text(row['dissid']).isNotEmpty)
          MusicCollectionInfo(
            source: MusicPlatform.tx,
            id: _text(row['dissid']),
            name: _clean(row['dissname']),
            kind: MusicCollectionKind.playlist,
            cover: _text(row['imgurl']),
            author: _clean(_map(row['creator'])?['name']),
            description: _clean(row['introduction']),
            trackCount: _integer(row['song_count']),
            playCount: formatMusicCount(row['listennum']),
          ),
    ];
  }

  Future<List<MusicCollectionInfo>> _mgPlaylists(
    String query,
    int limit,
  ) async {
    final time = DateTime.now().millisecondsSinceEpoch.toString();
    const deviceId = '963B7AA0D21511ED807EE5846EC87D20';
    const signatureMd5 = '6cdc72a439cef99a3418d2a78aa28c73';
    final sign = md5
        .convert(
          utf8.encode(
            '$query${signatureMd5}yyapp2d16148780a1dcc7408e06336b98cfd50'
            '$deviceId$time',
          ),
        )
        .toString();
    final uri = Uri.https(
      'jadeite.migu.cn',
      '/music_search/v3/search/searchAll',
      {
        'isCorrect': '1',
        'isCopyright': '1',
        'searchSwitch':
            '{"song":0,"album":0,"singer":0,"tagSong":0,"mvSong":0,'
            '"bestShow":0,"songlist":1,"lyricSong":0}',
        'pageSize': '$limit',
        'text': query,
        'pageNo': '1',
        'sort': '0',
        'sid': 'USS',
      },
    );
    final json = _map(
      await _get(uri, {
        'uiVersion': 'A_music_3.6.1',
        'deviceId': deviceId,
        'timestamp': time,
        'sign': sign,
        'channel': '0146921',
        'User-Agent':
            'Mozilla/5.0 (Linux; U; Android 11.0.0; zh-cn; MI 11 '
            'Build/OPR1.170623.032) AppleWebKit/534.30 (KHTML, like Gecko) '
            'Version/4.0 Mobile Safari/534.30',
      }),
    );
    if (json == null || '${json['code']}' != '000000') {
      throw MusicSearchFailure('咪咕歌单搜索失败');
    }
    final rows = _maps(_map(json['songListResultData'])?['result']);
    return [
      for (final row in rows)
        if (_text(row['id']).isNotEmpty &&
            (_text(row['resourceType']).isEmpty ||
                _text(row['resourceType']) == '2021'))
          MusicCollectionInfo(
            source: MusicPlatform.mg,
            id: _text(row['id']),
            name: _clean(row['name']),
            kind: MusicCollectionKind.playlist,
            cover: _text(row['musicListPicUrl']),
            author: _clean(row['userName']),
            description: _clean(row['intro']),
            trackCount: _integer(row['musicNum']),
            playCount: formatMusicCount(row['playNum']),
          ),
    ];
  }

  /// 平台热搜词。失败时返回空列表，搜索页只把它当输入建议，不影响搜索本身。
  Future<List<String>> hotSearches(MusicPlatform platform) async {
    try {
      return switch (platform) {
        MusicPlatform.wy => await _wyHot(),
        MusicPlatform.kw => await _kwHot(),
        MusicPlatform.kg => await _kgHot(),
        MusicPlatform.tx => await _txHot(),
        MusicPlatform.mg => await _mgHot(),
        MusicPlatform.local => const [],
      };
    } catch (_) {
      return const [];
    }
  }

  Future<List<String>> _wyHot() async {
    final json = _map(
      await _get(
        Uri.https('music.163.com', '/api/search/chart/detail', {
          'id': 'HOT_SEARCH_SONG',
        }),
        {'Referer': 'https://music.163.com/'},
      ),
    );
    return [
      for (final row in _maps(_map(json?['data'])?['itemList']))
        if (_text(row['searchWord']).isNotEmpty) _text(row['searchWord']),
    ].take(12).toList();
  }

  Future<List<String>> _kwHot() async {
    final json = _map(
      await _get(
        Uri.parse(
          'http://hotword.kuwo.cn/hotword.s?prod=kwplayer_ar_9.3.0.1'
          '&corp=kuwo&newver=2&vipver=9.3.0.1'
          '&source=kwplayer_ar_9.3.0.1_40.apk&p2p=1&notrace=0&uid=0'
          '&plat=kwplayer_ar&rformat=json&encoding=utf8&tabid=1',
        ),
        {'User-Agent': 'Dalvik/2.1.0 (Linux; U; Android 9;)'},
      ),
    );
    return [
      for (final row in _maps(json?['tagvalue']))
        if (_text(row['key']).isNotEmpty) _text(row['key']),
    ].take(12).toList();
  }

  Future<List<String>> _kgHot() async {
    final json = _map(
      await _get(
        Uri.parse(
          'http://gateway.kugou.com/api/v3/search/hot_tab'
          '?signature=ee44edb9d7155821412d220bcaf509dd'
          '&appid=1005&clientver=10026&plat=0',
        ),
        {
          'dfid': '1ssiv93oVqMp27cirf2CvoF1',
          'mid': '156798703528610303473757548878786007104',
          'clienttime': '1584257267',
          'x-router': 'msearch.kugou.com',
          'user-agent':
              'Android9-AndroidPhone-10020-130-0-searchrecommendprotocol-wifi',
          'kg-rc': '1',
        },
      ),
    );
    return [
      for (final group in _maps(_map(json?['data'])?['list']))
        for (final row in _maps(group['keywords']))
          if (_text(row['keyword']).isNotEmpty) _text(row['keyword']),
    ].take(12).toList();
  }

  Future<List<String>> _txHot() async {
    final payload = {
      'comm': {
        'ct': '19',
        'cv': '1803',
        'guid': '0',
        'patch': '118',
        'psrf_access_token_expiresAt': 0,
        'psrf_qqaccess_token': '',
        'psrf_qqopenid': '',
        'psrf_qqunionid': '',
        'tmeAppID': 'qqmusic',
        'tmeLoginType': 0,
        'uin': '0',
        'wid': '0',
      },
      'hotkey': {
        'method': 'GetHotkeyForQQMusicPC',
        'module': 'tencent_musicsoso_hotkey.HotkeyService',
        'param': {'search_id': '', 'uin': 0},
      },
    };
    final response = await _client
        .post(
          Uri.https('u.y.qq.com', '/cgi-bin/musicu.fcg'),
          headers: {
            'Content-Type': 'application/json',
            'Referer': 'https://y.qq.com/portal/player.html',
            'User-Agent': _ua,
          },
          body: jsonEncode(payload),
        )
        .timeout(const Duration(seconds: 15));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw MusicSearchFailure(
        '${response.request?.url.host}返回 HTTP ${response.statusCode}',
      );
    }
    final json = _map(
      jsonDecode(utf8.decode(response.bodyBytes, allowMalformed: true)),
    );
    final rows = _maps(_map(_map(json?['hotkey'])?['data'])?['vec_hotkey']);
    return [
      for (final row in rows)
        if (_text(row['query']).isNotEmpty) _text(row['query']),
    ].take(12).toList();
  }

  Future<List<String>> _mgHot() async {
    final json = _map(
      await _get(
        Uri.parse('http://jadeite.migu.cn:7090/music_search/v3/search/hotword'),
        {'Referer': 'https://m.music.migu.cn/'},
      ),
    );
    final groups = _maps(_map(json?['data'])?['hotwords']);
    final words = <String>[];
    for (final group in groups) {
      for (final row in _maps(group['hotwordList'])) {
        final word = _text(row['word']);
        final type = _text(row['resourceType']);
        if (word.isNotEmpty && (type.isEmpty || type == 'song')) {
          words.add(word);
        }
      }
    }
    return words.take(12).toList();
  }

  Future<List<MusicSong>> _qq(String query, int limit) async {
    try {
      return await _qqNew(query, limit);
    } catch (_) {
      return await _qqLegacy(query, limit);
    }
  }

  String _randomSearchId() {
    final random = Random();
    final buffer = StringBuffer();
    for (var i = 0; i < 32; i++) {
      buffer.write(random.nextInt(16).toRadixString(16).toUpperCase());
    }
    buffer.write((random.nextInt(100000)).toString().padLeft(5, '0'));
    return buffer.toString();
  }

  /// QQ 音乐 PC 客户端的搜索签名。对应 lx-music 的 zzcSign：
  /// SHA1(JSON) 取固定位置字符 + 20 组异或后 base64 片段。
  String _zzcSign(String text) {
    final hash = sha1.convert(utf8.encode(text)).toString();
    String pick(List<int> indexes) {
      final out = StringBuffer();
      for (final index in indexes) {
        if (index < hash.length) out.write(hash[index]);
      }
      return out.toString();
    }

    const part1Indexes = [23, 14, 6, 36, 16, 40, 7, 19];
    const part2Indexes = [16, 1, 32, 12, 19, 27, 8, 5];
    const scrambleValues = [
      89,
      39,
      179,
      150,
      218,
      82,
      58,
      252,
      177,
      52,
      186,
      123,
      120,
      64,
      242,
      133,
      143,
      161,
      121,
      179,
    ];
    final scrambled = <int>[];
    for (var index = 0; index < scrambleValues.length; index++) {
      final value = int.parse(
        hash.substring(index * 2, index * 2 + 2),
        radix: 16,
      );
      scrambled.add(value ^ scrambleValues[index]);
    }
    final encoded = base64
        .encode(scrambled)
        .replaceAll('/', '')
        .replaceAll('+', '')
        .replaceAll('=', '');
    return 'zzc${pick(part1Indexes)}$encoded${pick(part2Indexes)}'
        .toLowerCase();
  }

  Future<List<MusicSong>> _qqNew(String query, int limit) async {
    final payload = {
      'comm': {
        '_channelid': '0',
        '_os_version': '6.2.9200-2',
        'ct': '19',
        'cv': '2151',
        'guid': '1F70E520B2EAA7D25E11760783C53CA9',
        'patch': '118',
        'psrf_access_token_expiresAt': 0,
        'psrf_qqaccess_token': '',
        'psrf_qqopenid': '',
        'psrf_qqunionid': '',
        'tmeAppID': 'qqmusic',
        'tmeLoginType': 0,
        'uin': '0',
        'wid': '7223299733393904640',
      },
      'music.search.SearchCgiService': {
        'module': 'music.search.SearchCgiService',
        'method': 'DoSearchForQQMusicDesktop',
        'param': {
          'grp': 1,
          'num_per_page': limit,
          'page_num': 1,
          'query': query,
          'remoteplace': 'txt.newclient.top',
          'search_type': 0,
          'searchid': _randomSearchId(),
        },
      },
    };
    final body = jsonEncode(payload);
    final uri = Uri.https('u.y.qq.com', '/cgi-bin/musics.fcg', {
      'sign': _zzcSign(body),
    });
    final response = await _client
        .post(
          uri,
          headers: {
            'Content-Type': 'application/json',
            'User-Agent': 'QQMusic 14090508(android 12)',
            'Referer': 'https://y.qq.com/',
          },
          body: body,
        )
        .timeout(const Duration(seconds: 15));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw MusicSearchFailure('${uri.host}返回 HTTP ${response.statusCode}');
    }
    final json = _map(
      jsonDecode(utf8.decode(response.bodyBytes, allowMalformed: true)),
    );
    final service = _map(
      json?['music.search.SearchCgiService'] ?? json?['req'],
    );
    if (service == null) {
      throw MusicSearchFailure('QQ 音乐搜索返回异常');
    }
    final data = _map(service['data']);
    final rows = _maps(_map(_map(data?['body'])?['song'])?['list']);
    final songs = <MusicSong>[];
    for (final row in rows) {
      final songmid = _text(row['mid']);
      if (songmid.isEmpty) continue;
      final name = _clean(row['title'] ?? row['name']);
      final artists = _joinArtists(row['singer']);
      final albumMap = _map(row['album']);
      final album = _clean(albumMap?['name']);
      final albummid = _text(albumMap?['mid']);
      final albumId = _text(albumMap?['id']);
      final interval = _integer(row['interval']);
      final file = _map(row['file']);
      final songId = _text(row['id']);
      final cover = album.isEmpty || album == '空'
          ? _qqSingerCover(row['singer'])
          : albummid.isEmpty
          ? ''
          : 'https://y.gtimg.cn/music/photo_new/T002R500x500M000$albummid.jpg';
      final info = <String, dynamic>{
        'songmid': songmid,
        'songId': songId,
        'id': songId.isEmpty ? songmid : songId,
        'media_mid': _text(file?['media_mid']),
        'strMediaMid': _text(file?['media_mid']),
        'albumMid': albummid,
        'name': name,
        'singer': artists,
        'albumName': album,
        'albumId': albumId,
        'interval': interval,
        'img': cover,
        'source': MusicPlatform.tx.id,
      };
      songs.add(
        MusicSong(
          platform: MusicPlatform.tx,
          songId: songmid,
          name: name.isEmpty ? songmid : name,
          artists: artists,
          album: album,
          cover: cover,
          durationMs: interval * 1000,
          musicInfo: info,
        ),
      );
    }
    return songs;
  }

  String _qqSingerCover(Object? singers) {
    final list = _maps(singers);
    if (list.isEmpty) return '';
    final mid = _text(list.first['mid']);
    return mid.isEmpty
        ? ''
        : 'https://y.gtimg.cn/music/photo_new/T001R500x500M000$mid.jpg';
  }

  Future<List<MusicSong>> _qqLegacy(String query, int limit) async {
    final uri = Uri.https('c.y.qq.com', '/soso/fcgi-bin/client_search_cp', {
      'p': '1',
      'n': '$limit',
      'w': query,
      'format': 'json',
    });
    final json = _map(await _get(uri, {'Referer': 'https://y.qq.com/'}));
    final rows = _maps(_map(_map(json?['data'])?['song'])?['list']);
    final songs = <MusicSong>[];
    for (final row in rows) {
      final songmid = _text(row['songmid']);
      if (songmid.isEmpty) continue;
      final name = _clean(row['songname']);
      final artists = _joinArtists(row['singer']);
      final album = _clean(row['albumname']);
      final albummid = _text(row['albummid']);
      final albumId = _text(row['albumid']);
      final interval = _integer(row['interval']);
      final cover = albummid.isEmpty
          ? ''
          : 'https://y.gtimg.cn/music/photo_new/T002R500x500M000$albummid.jpg';
      final info = <String, dynamic>{
        'songmid': songmid,
        'songId': _text(row['songid']),
        'id': _text(row['songid']).isEmpty ? songmid : _text(row['songid']),
        'media_mid': _text(row['media_mid'] ?? row['strMediaMid']),
        'strMediaMid': _text(row['strMediaMid']),
        'albumMid': albummid,
        'name': name,
        'singer': artists,
        'albumName': album,
        'albumId': albumId,
        'interval': interval,
        'img': cover,
        'source': MusicPlatform.tx.id,
      };
      songs.add(
        MusicSong(
          platform: MusicPlatform.tx,
          songId: songmid,
          name: name.isEmpty ? songmid : name,
          artists: artists,
          album: album,
          cover: cover,
          durationMs: interval * 1000,
          musicInfo: info,
        ),
      );
    }
    return songs;
  }

  Future<List<MusicSong>> _kugou(String query, int limit) async {
    final uri = Uri.https('songsearch.kugou.com', '/song_search_v2', {
      'keyword': query,
      'page': '1',
      'pagesize': '$limit',
      'platform': 'WebFilter',
      'userid': '0',
      'clientver': '2000',
      'iscorrection': '1',
      'privilege_filter': '0',
      'filter': '10',
      'token': '',
      'appid': '1014',
    });
    final json = _map(await _get(uri, {'Referer': 'https://www.kugou.com/'}));
    final rows = _maps(_map(json?['data'])?['lists']);
    final songs = <MusicSong>[];
    for (final row in rows) {
      final hash = _firstText([
        row['FileHash'],
        row['HQFileHash'],
        row['SQFileHash'],
      ]);
      final mixed = _text(row['MixSongID'] ?? row['ID']);
      if (hash.isEmpty && mixed.isEmpty) continue;
      final name = _clean(row['SongName']);
      final artists = _clean(row['SingerName']);
      final album = _clean(row['AlbumName']);
      final albumId = _text(row['AlbumID']);
      final duration = _integer(row['Duration']);
      final cover = _text(row['Image']).replaceAll('{size}', '400');
      final info = <String, dynamic>{
        'songmid': mixed,
        'songId': mixed,
        'id': mixed,
        'hash': hash.isEmpty ? mixed : hash,
        'FileHash': hash,
        'HQFileHash': _text(row['HQFileHash']),
        'SQFileHash': _text(row['SQFileHash']),
        'name': name,
        'singer': artists,
        'albumName': album,
        'albumId': albumId,
        'interval': duration,
        'img': cover,
        'mixSongId': mixed,
        'EMixSongID': _text(row['EMixSongID']),
        'source': MusicPlatform.kg.id,
      };
      songs.add(
        MusicSong(
          platform: MusicPlatform.kg,
          songId: hash.isEmpty ? mixed : hash,
          name: name.isEmpty ? hash : name,
          artists: artists,
          album: album,
          cover: cover,
          durationMs: duration * 1000,
          musicInfo: info,
        ),
      );
    }
    return songs;
  }

  Future<List<MusicSong>> _kuwo(String query, int limit) async {
    final uri = Uri.https('search.kuwo.cn', '/r.s', {
      'client': 'kt',
      'all': query,
      'pn': '0',
      'rn': '$limit',
      'uid': '794762570',
      'ver': 'kwplayer_ar_9.2.2.1',
      'vipver': '1',
      'show_copyright_off': '1',
      'newver': '1',
      'ft': 'music',
      'cluster': '0',
      'strategy': '2012',
      'encoding': 'utf8',
      'rformat': 'json',
      'vermerge': '1',
      'mobi': '1',
      'issubtitle': '1',
    });
    final json = _map(await _get(uri, {'Referer': 'https://www.kuwo.cn/'}));
    final rows = _maps(json?['abslist']);
    final songs = <MusicSong>[];
    for (final row in rows) {
      final musicRid = _text(row['MUSICRID']);
      final rid = _text(
        row['DC_TARGETID'] ??
            musicRid.replaceFirst(RegExp(r'^MUSIC_', caseSensitive: false), ''),
      );
      if (rid.isEmpty) continue;
      final name = _clean(row['NAME']);
      final artists = _clean(row['ARTIST']);
      final album = _clean(row['ALBUM']);
      final albumId = _text(row['ALBUMID']);
      final duration = _integer(row['DURATION']);
      final short = _text(row['web_albumpic_short']);
      final cover = short.isEmpty
          ? ''
          : 'https://img1.kuwo.cn/star/albumcover/$short';
      final info = <String, dynamic>{
        'songmid': rid,
        'songId': rid,
        'rid': rid,
        'musicrid': musicRid.isEmpty ? 'MUSIC_$rid' : musicRid,
        'name': name,
        'singer': artists,
        'albumName': album,
        'albumId': albumId,
        'interval': duration,
        'img': cover,
        'source': MusicPlatform.kw.id,
      };
      songs.add(
        MusicSong(
          platform: MusicPlatform.kw,
          songId: rid,
          name: name.isEmpty ? rid : name,
          artists: artists,
          album: album,
          cover: cover,
          durationMs: duration * 1000,
          musicInfo: info,
        ),
      );
    }
    return songs;
  }

  Future<List<MusicSong>> _netease(String query, int limit) async {
    final uri = Uri.https('music.163.com', '/api/search/get/web', {
      'csrf_token': '',
      's': query,
      'type': '1',
      'offset': '0',
      'total': 'true',
      'limit': '$limit',
    });
    final json = _map(await _get(uri, {'Referer': 'https://music.163.com/'}));
    final rows = _maps(_map(json?['result'])?['songs']);
    final songs = <MusicSong>[];
    for (final row in rows) {
      final id = _text(row['id']);
      if (id.isEmpty) continue;
      final name = _clean(row['name']);
      final artists = _joinArtists(row['artists']);
      final albumMap = _map(row['album']);
      final album = _clean(albumMap?['name']);
      final albumId = _text(albumMap?['id']);
      final cover = _text(albumMap?['picUrl']);
      final durationMs = _integer(row['duration']);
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
      songs.add(
        MusicSong(
          platform: MusicPlatform.wy,
          songId: id,
          name: name.isEmpty ? id : name,
          artists: artists,
          album: album,
          cover: cover,
          durationMs: durationMs,
          musicInfo: info,
        ),
      );
    }
    return songs;
  }

  Future<List<MusicSong>> _migu(String query, int limit) async {
    final time = DateTime.now().millisecondsSinceEpoch.toString();
    const deviceId = '963B7AA0D21511ED807EE5846EC87D20';
    const signatureMd5 = '6cdc72a439cef99a3418d2a78aa28c73';
    final sign = md5
        .convert(
          utf8.encode(
            '$query${signatureMd5}yyapp2d16148780a1dcc7408e06336b98cfd50'
            '$deviceId$time',
          ),
        )
        .toString();
    final uri = Uri.https(
      'jadeite.migu.cn',
      '/music_search/v3/search/searchAll',
      {
        'isCorrect': '0',
        'isCopyright': '1',
        'searchSwitch':
            '{"song":1,"album":0,"singer":0,"tagSong":1,"mvSong":0,'
            '"bestShow":1,"songlist":0,"lyricSong":0}',
        'pageSize': '$limit',
        'text': query,
        'pageNo': '1',
        'sort': '0',
        'sid': 'USS',
      },
    );
    final json = _map(
      await _get(uri, {
        'uiVersion': 'A_music_3.6.1',
        'deviceId': deviceId,
        'timestamp': time,
        'sign': sign,
        'channel': '0146921',
        'User-Agent':
            'Mozilla/5.0 (Linux; U; Android 11.0.0; zh-cn; MI 11 '
            'Build/OPR1.170623.032) AppleWebKit/534.30 (KHTML, like Gecko) '
            'Version/4.0 Mobile Safari/534.30',
      }),
    );
    if (json == null || '${json['code']}' != '000000') {
      throw MusicSearchFailure('咪咕音乐搜索失败');
    }
    final groups = _map(json['songResultData'])?['resultList'];
    final songs = <MusicSong>[];
    final seen = <String>{};
    void addRow(Map<String, dynamic> row) {
      final songId = _text(row['songId']);
      final copyrightId = _text(row['copyrightId']);
      final id = songId.isNotEmpty ? songId : copyrightId;
      if (id.isEmpty || !seen.add(id)) return;
      final name = _clean(_firstText([row['name'], row['songName']]));
      final artists = _joinArtists(row['singerList']);
      final album = _clean(row['album']);
      final albumId = _text(row['albumId']);
      final duration = _integer(row['duration']);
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
        'source': MusicPlatform.mg.id,
      };
      songs.add(
        MusicSong(
          platform: MusicPlatform.mg,
          songId: id,
          name: name.isEmpty ? id : name,
          artists: artists,
          album: album,
          cover: cover,
          durationMs: duration * 1000,
          musicInfo: info,
        ),
      );
    }

    void walk(Object? value) {
      if (value is! List) return;
      for (final item in value) {
        if (item is Map) {
          final row = _map(item);
          if (row == null) continue;
          if (_text(row['songId']).isNotEmpty ||
              _text(row['copyrightId']).isNotEmpty) {
            addRow(row);
          } else {
            walk(row.values.toList());
          }
        } else if (item is List) {
          walk(item);
        }
      }
    }

    walk(groups);
    return songs.take(limit).toList();
  }

  Future<Object?> _get(Uri uri, Map<String, String> headers) async {
    final text = await _getText(uri, headers);
    try {
      return jsonDecode(text);
    } catch (_) {
      throw MusicSearchFailure('${_host(uri)}返回的内容无法解析');
    }
  }

  Future<String> _getText(Uri uri, Map<String, String> headers) async {
    final response = await _client
        .get(uri, headers: {'User-Agent': _ua, ...headers})
        .timeout(const Duration(seconds: 15));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw MusicSearchFailure('${_host(uri)}返回 HTTP ${response.statusCode}');
    }
    return utf8.decode(response.bodyBytes, allowMalformed: true);
  }

  String _host(Uri uri) => uri.host;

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

  String _joinArtists(Object? value) {
    if (value is! List) return '';
    final names = <String>[];
    for (final item in value) {
      final name = _clean(item is Map ? item['name'] : item);
      if (name.isNotEmpty) names.add(name);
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
    text = text.replaceAllMapped(RegExp(r'&#(x?[0-9A-Fa-f]+);'), (match) {
      final raw = match.group(1)!;
      final code = raw.startsWith('x') || raw.startsWith('X')
          ? int.tryParse(raw.substring(1), radix: 16)
          : int.tryParse(raw);
      return code == null ? match.group(0)! : String.fromCharCode(code);
    });
    return text.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  String _text(Object? value) => value == null ? '' : '$value'.trim();

  String _firstText(List<Object?> values) {
    for (final value in values) {
      final text = _text(value);
      if (text.isNotEmpty) return text;
    }
    return '';
  }

  int _integer(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse('$value') ?? 0;
  }
}
