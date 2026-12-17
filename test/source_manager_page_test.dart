import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/source_management.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/settings/source_manager_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/source_fixture.dart';

Future<void> _pump(
  WidgetTester tester, {
  required LocalStore store,
  required FakeRepository repository,
}) async {
  tester.view.physicalSize = const Size(1080, 4200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: AppScope(
        repository: repository,
        formFactor: FormFactor.phone,
        child: SourceManagerPage(store: store),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(installSourceFixture);

  testWidgets('分组标题可以折叠，组开关可以整组隐藏站源', (tester) async {
    final store = await openStore();
    final repository = FakeRepository();
    await store.saveSourceLayout(
      SourceLayout.empty.withCollapsed(SourceClass.module, true),
    );

    await _pump(tester, store: store, repository: repository);
    // 折叠后组里的源不再占列表位置。
    expect(find.text('小果模块'), findsOneWidget);
    expect(find.text('红果'), findsNothing);

    await tester.tap(find.text('小果模块'));
    await tester.pumpAndSettle();
    expect(store.sourceLayout.isCollapsed(SourceClass.module), isFalse);
    expect(find.text('红果'), findsOneWidget);

    // 标题行右侧的开关是整组开关；关掉后组内源全部按单个开关记录隐藏。
    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();
    expect(store.sourceEnabled('hongguo'), isFalse);
    expect(store.sourceEnabled('dsd'), isFalse);
    expect(find.text('整组已隐藏'), findsOneWidget);
  });

  testWidgets('校验后无法访问的站源单独归到「无效站源」', (tester) async {
    final store = await openStore();
    final repository = FakeRepository()..failure = '站点无法访问';
    await _pump(tester, store: store, repository: repository);

    await tester.tap(find.byTooltip('校验站源'));
    await tester.pumpAndSettle();

    expect(repository.catalogRequests, isNotEmpty);
    expect(find.text('无效站源'), findsOneWidget);
    expect(find.textContaining('校验失败'), findsWidgets);
  });

  testWidgets('校验失败后可以一键移入「已失效」分组', (tester) async {
    final store = await openStore();
    final repository = FakeRepository()..failure = '站点无法访问';
    await _pump(tester, store: store, repository: repository);

    await tester.tap(find.byTooltip('校验站源'));
    await tester.pumpAndSettle();
    expect(find.text('一键移动到失效源'), findsOneWidget);

    await tester.tap(find.text('一键移动到失效源'));
    await tester.pumpAndSettle();

    expect(
      store.sourceLayout.keyOf(SourceSite.byId('hongguo')),
      SourceClass.expired,
    );
    expect(find.text('已失效'), findsOneWidget);
    // 全部失效源都已移走，临时「无效站源」区不再重复展示。
    expect(find.text('无效站源'), findsNothing);
  });
}
