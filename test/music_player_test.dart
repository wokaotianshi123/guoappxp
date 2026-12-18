import 'package:duanju_app/music/music_player.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('LRC 时间标签解析并按时间排序', () {
    final lines = parseLrc(
      '[ti:测试]\n'
      '[00:05.50]第二句\n'
      '[00:01.00][00:03.00]第一句\n',
    );
    expect(lines.map((line) => line.text), ['第一句', '第一句', '第二句']);
    expect(lines[0].time, const Duration(seconds: 1));
    expect(lines[1].time, const Duration(seconds: 3));
    expect(lines[2].time, const Duration(seconds: 5, milliseconds: 500));
  });

  test('没有时间标签的歌词也能保留原文', () {
    final lines = parseLrc('第一句\n第二句');
    expect(lines, hasLength(1));
    expect(lines.single.text, contains('第一句'));
    expect(lines.single.time, Duration.zero);
  });
}
