import 'package:duanju_app/danmaku_models.dart';
import 'package:duanju_app/ui/player/danmaku_overlay.dart';
import 'package:flutter_test/flutter_test.dart';

/// 单层预烘焙弹幕引擎的几何逻辑回归。
///
/// 渲染层本身需要真实 GPU（`toImageSync`）才能跑，这里锁住排布算法：
/// 从「每条一个 Widget」改成「单层画布」之后，位置计算必须和原来一致。
void main() {
  double measure(String text) => text.runes.length * 20.0;

  test('弹幕按时间排序后分配到不同轨道', () {
    final items = [
      DanmakuItem(id: 'a', text: '第一条', timeMs: 0),
      DanmakuItem(id: 'b', text: '第二条', timeMs: 100),
      DanmakuItem(id: 'c', text: '第三条', timeMs: 200),
    ];
    final flights = planDanmaku(
      items,
      width: 800,
      rows: 4,
      measure: measure,
      lifetimeMs: 8000,
    );
    expect(flights, hasLength(3));
    // 时间都挨得很近，应该被分到不同轨道避免重叠。
    expect(flights.map((flight) => flight.lane).toSet(), hasLength(3));
  });

  test('同一条弹幕重复出现只保留一条', () {
    final items = [
      DanmakuItem(id: 'dup', text: '重复', timeMs: 0),
      DanmakuItem(id: 'dup', text: '重复', timeMs: 10),
    ];
    final flights = planDanmaku(
      items,
      width: 800,
      rows: 4,
      measure: measure,
      lifetimeMs: 8000,
    );
    expect(flights, hasLength(1));
  });

  test('空白弹幕被丢弃', () {
    final items = [
      DanmakuItem(id: 'blank', text: '   ', timeMs: 0),
      DanmakuItem(id: '', text: '无 id', timeMs: 10),
    ];
    final flights = planDanmaku(
      items,
      width: 800,
      rows: 4,
      measure: measure,
      lifetimeMs: 8000,
    );
    expect(flights, isEmpty);
  });

  test('超长文本截断到 100 字符', () {
    final long = 'a' * 300;
    final items = [DanmakuItem(id: 'long', text: long, timeMs: 0)];
    final flights = planDanmaku(
      items,
      width: 800,
      rows: 4,
      measure: measure,
      lifetimeMs: 8000,
    );
    expect(flights.single.text.runes.length, lessThanOrEqualTo(101));
    expect(flights.single.text.endsWith('…'), isTrue);
  });

  test('宽度非法时返回空列表，不崩', () {
    for (final width in [0.0, -1.0, double.nan, double.infinity]) {
      final flights = planDanmaku(
        [DanmakuItem(id: 'x', text: 'x', timeMs: 0)],
        width: width,
        rows: 4,
        measure: measure,
      );
      expect(flights, isEmpty, reason: 'width=$width');
    }
  });

  test('轨道满时丢弃挤不下的弹幕', () {
    final items = [
      for (var i = 0; i < 10; i++)
        DanmakuItem(id: 'i$i', text: '同时出现', timeMs: i),
    ];
    final flights = planDanmaku(
      items,
      width: 800,
      rows: 2,
      measure: measure,
      lifetimeMs: 8000,
    );
    // 只有两条轨道，同一时刻挤不下更多。
    expect(flights.length, lessThanOrEqualTo(2));
  });

  test('飞行宽度包含文字宽度与两侧留白', () {
    final items = [DanmakuItem(id: 'w', text: '三个字', timeMs: 0)];
    final flights = planDanmaku(
      items,
      width: 800,
      rows: 4,
      measure: measure,
      lifetimeMs: 8000,
    );
    // measure 返回 3 * 20 = 60，加 8 像素留白。
    expect(flights.single.width, 68);
  });

  test('渲染层不暴露逐条 Widget（单层画布契约）', () {
    // 预烘焙引擎把 N 条弹幕收进一个 RenderBox。
    // 这里只能从公开 API 侧确认计划结构没变——真正的渲染在 golden 测试里看。
    final flights = planDanmaku(
      [
        for (var i = 0; i < 5; i++)
          DanmakuItem(id: 'p$i', text: '弹幕$i', timeMs: i * 500),
      ],
      width: 800,
      rows: 8,
      measure: measure,
      lifetimeMs: 8000,
    );
    expect(flights, hasLength(5));
    for (final flight in flights) {
      expect(flight.width, greaterThan(0));
      expect(flight.lane, greaterThanOrEqualTo(0));
      expect(flight.text, isNotEmpty);
    }
  });
}
