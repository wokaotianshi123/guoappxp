import 'package:duanju_app/live/live_http.dart';
import 'package:duanju_app/live/live_repository.dart';
import 'package:duanju_app/live/live_sources.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeLiveHttp extends LiveHttp {
  _FakeLiveHttp(this.body);
  final String body;

  @override
  Future<String> get(
    String url, {
    Map<String, String> headers = const {},
  }) async => body;

  @override
  void close() {}
}

void main() {
  test('直播搜索可匹配列表频道标题', () async {
    const playlist = '#EXTM3U\n'
        '#EXTINF:-1 tvg-id="cctv1" group-title="卫视",CCTV-1\n'
        'http://example.com/1.m3u8\n';
    const source = LiveSource(
      id: 'test-list',
      name: '测试列表',
      description: '',
      protocol: LiveProtocol.list,
      endpoints: ['https://example.com/list.m3u'],
    );
    final repository = LiveRepository(http: _FakeLiveHttp(playlist));
    addTearDown(repository.dispose);
    final hits = await repository.search(source, 'cctv');
    expect(hits.map((channel) => channel.name), ['CCTV-1']);
  });

  test('直播搜索输入房间号可直接生成房间结果', () async {
    const source = LiveSource(
      id: 'douyu',
      name: '斗鱼',
      description: '',
      protocol: LiveProtocol.room,
      endpoints: ['https://www.douyu.com'],
    );
    final repository = LiveRepository(http: _FakeLiveHttp('{}'));
    addTearDown(repository.dispose);
    final hits = await repository.search(source, '123456');
    expect(hits, hasLength(1));
    expect(hits.single.token, '123456');
    expect(hits.single.number, '123456');
    expect(hits.single.name, '房间 123456');
  });
}
