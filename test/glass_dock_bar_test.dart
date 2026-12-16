import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/shell/app_shell.dart';
import 'package:duanju_app/ui/shell/glass_dock_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

Future<void> pumpShell(WidgetTester tester, {FormFactor? formFactor}) async {
  final store = await openStore();
  await tester.pumpWidget(
    MaterialApp(
      home: AppScope(
        repository: FakeRepository(),
        formFactor: formFactor ?? FormFactor.phone,
        child: ListenableBuilder(
          listenable: store,
          builder: (context, _) => AppShell(store: store),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  testWidgets('手机端底栏用玻璃底栏，标签都还在', (tester) async {
    await pumpShell(tester);

    expect(find.byType(GlassDockBar), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    for (final tab in AppTab.values) {
      expect(
        find.byKey(ValueKey('nav-${tab.name}')),
        findsOneWidget,
        reason: '玻璃底栏也要保留 nav-${tab.name}，测试与自动化按它定位',
      );
    }
  });

  testWidgets('点玻璃底栏能切标签', (tester) async {
    await pumpShell(tester);

    await tester.tap(find.byKey(const ValueKey('nav-mine')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final dock = tester.widget<GlassDockBar>(find.byType(GlassDockBar));
    expect(dock.selected, AppTab.mine.index);
  });

  testWidgets('关掉玻璃底栏后退回 Material 导航栏', (tester) async {
    final store = await openStore();
    await tester.pumpWidget(
      MaterialApp(
        home: AppScope(
          repository: FakeRepository(),
          formFactor: FormFactor.phone,
          child: ListenableBuilder(
            listenable: store,
            builder: (context, _) => AppShell(store: store),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(GlassDockBar), findsOneWidget);

    await store.setGlassDock(false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byType(GlassDockBar), findsNothing);
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byKey(const ValueKey('nav-mine')), findsOneWidget);
  });

  testWidgets('电视端不用玻璃底栏', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await pumpShell(tester, formFactor: FormFactor.television);

    expect(find.byType(GlassDockBar), findsNothing);
  });

  testWidgets('玻璃底栏按钮和普通底栏垂直对齐，且让出底部手势条', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    tester.view.padding = const FakeViewPadding(bottom: 34);
    tester.view.viewPadding = const FakeViewPadding(bottom: 34);
    addTearDown(tester.view.reset);

    await pumpShell(tester);
    expect(find.byType(GlassDockBar), findsOneWidget);
    final glassCenter = tester.getCenter(
      find.byKey(const ValueKey('nav-mine')),
    );
    final glassBar = tester.getRect(find.byType(GlassDockBar));
    expect(
      glassBar.bottom,
      moreOrLessEquals(800 - 34),
      reason: '玻璃底栏要包 SafeArea，底边停在系统手势条上方',
    );
    // 内容中心距底 36，与高度 72 的 Material NavigationBar 一致。
    expect(glassCenter.dy, moreOrLessEquals(800 - 34 - 36));

    final store = await openStore();
    await tester.pumpWidget(
      MaterialApp(
        home: AppScope(
          repository: FakeRepository(),
          formFactor: FormFactor.phone,
          child: ListenableBuilder(
            listenable: store,
            builder: (context, _) => AppShell(store: store),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await store.setGlassDock(false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(NavigationBar), findsOneWidget);

    final plainCenter = tester.getCenter(
      find.byKey(const ValueKey('nav-mine')),
    );
    expect(
      glassCenter.dy,
      moreOrLessEquals(plainCenter.dy),
      reason: '开关玻璃底栏时按钮垂直位置不能跳',
    );
  });

  test('玻璃底栏支持平台判定', () {
    expect(glassDockSupported(television: true), isFalse);
  });
}
