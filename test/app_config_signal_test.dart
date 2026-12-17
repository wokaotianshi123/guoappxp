import 'package:duanju_app/local_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

/// 状态重建隔离：应用配置用一条窄通道，高频状态用整店通道。
///
/// 顶层 `app.dart` 只监听 `store.appConfig`，所以保存进度 / 追剧更新这类
/// 高频回调不该触发它——否则每几秒就整棵 MaterialApp 重建一次。
void main() {
  late LocalStore store;

  setUp(() async {
    store = await openStore();
  });

  test('配置变化会触发 appConfig', () async {
    var configFired = 0;
    store.appConfig.addListener(() => configFired++);

    await store.setDisplayMode('television');
    expect(store.displayMode, 'television');
    expect(configFired, greaterThan(0));
  });

  test('主题变化会触发 appConfig', () async {
    var configFired = 0;
    store.appConfig.addListener(() => configFired++);

    await store.setThemeMode('dark');
    expect(configFired, greaterThan(0));
  });

  test('关闭玻璃底栏会触发 appConfig 以应用轻量动效', () async {
    var configFired = 0;
    store.appConfig.addListener(() => configFired++);

    await store.setGlassDock(false);
    expect(store.glassDock, isFalse);
    expect(configFired, greaterThan(0));
  });

  test('保存观看进度不触发 appConfig', () async {
    var configFired = 0;
    var storeFired = 0;
    store.appConfig.addListener(() => configFired++);
    store.addListener(() => storeFired++);

    await store.saveWatch(watching(drama('p1'), position: 30));

    // 整店通道照常通知（页面靠它刷新进度）。
    expect(storeFired, greaterThan(0));
    // 但配置窄通道不该被惊动——否则顶栏、主题、外壳全白重建一遍。
    expect(configFired, 0, reason: '保存进度不应触发配置重建');
  });

  test('追剧更新不触发 appConfig', () async {
    var configFired = 0;
    store.appConfig.addListener(() => configFired++);

    await store.toggleFavorite(drama('f1'));

    expect(configFired, 0, reason: '增删追剧不应触发配置重建');
  });

  test('相同配置重复设置不重复触发', () async {
    await store.setThemeMode('dark');
    var configFired = 0;
    store.appConfig.addListener(() => configFired++);

    // 值没变，签名一样，不该发。
    await store.setThemeMode('dark');
    expect(configFired, 0);
  });
}
