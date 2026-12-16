import 'package:duanju_app/drama_skip_range.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('没有单独设置过的剧沿用全局默认区间', () async {
    final store = await openStore();
    await store.setDramaSkipDefault(
      const DramaSkipRange(introSeconds: 90, outroSeconds: 45),
    );
    expect(store.dramaSkipDefault.introSeconds, 90);
    expect(store.dramaSkip('drama-1').introSeconds, 90);
    expect(store.dramaSkip('drama-1').outroSeconds, 45);
  });

  test('单剧设置压过全局默认', () async {
    final store = await openStore();
    await store.setDramaSkipDefault(const DramaSkipRange(introSeconds: 90));
    await store.setDramaSkip(
      'drama-1',
      const DramaSkipRange(introSeconds: 20, outroSeconds: 30),
    );
    expect(store.dramaSkip('drama-1').introSeconds, 20);
    expect(store.dramaSkip('drama-1').outroSeconds, 30);
    expect(store.dramaSkip('drama-2').introSeconds, 90);
  });

  test('单剧清除后不再跟随全局默认（显式关闭）', () async {
    final store = await openStore();
    await store.setDramaSkipDefault(const DramaSkipRange(introSeconds: 90));
    await store.setDramaSkip('drama-1', DramaSkipRange.none);
    expect(store.dramaSkip('drama-1').isEmpty, isTrue);
    // 别的剧照旧继承默认。
    expect(store.dramaSkip('drama-2').introSeconds, 90);
  });

  test('默认值随备份往返', () async {
    final store = await openStore();
    await store.setDramaSkipDefault(
      const DramaSkipRange(introSeconds: 75, outroSeconds: 15),
    );
    final backup = await store.exportBackup();
    final restored = await openStore();
    await restored.importBackup(backup);
    expect(restored.dramaSkipDefault.introSeconds, 75);
    expect(restored.dramaSkipDefault.outroSeconds, 15);
  });
}
