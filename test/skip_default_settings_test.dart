import 'package:duanju_app/drama_skip_range.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/settings/settings_rows.dart';
import 'package:duanju_app/ui/settings/skip_default_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  testWidgets('电视模式跳过片头片尾使用可聚焦的离散选项而不是滑块', (tester) async {
    await tester.pumpWidget(
      AppScope(
        repository: FakeRepository(),
        formFactor: FormFactor.television,
        child: MaterialApp(
          home: Scaffold(
            body: SkipDefaultSettings(
              range: const DramaSkipRange(introSeconds: 30, outroSeconds: 60),
              onCommit: (_) async {},
            ),
          ),
        ),
      ),
    );
    expect(find.byType(Slider), findsNothing);
    expect(
      find.byWidgetPredicate((widget) => widget is ValueTile<int>),
      findsNWidgets(2),
    );
    expect(find.text('片头'), findsOneWidget);
    expect(find.text('片尾'), findsOneWidget);
  });
}
