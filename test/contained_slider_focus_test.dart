import 'package:duanju_app/ui/widgets/contained_slider.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('ContainedSlider 统一使用方向导航，上下键可继续移动焦点', (tester) async {
    final values = <double>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ContainedSlider(
              slider: Slider(value: 5, max: 10, onChanged: values.add),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final nodes = find
        .descendant(of: find.byType(Slider), matching: find.byType(Focus))
        .evaluate()
        .map((element) => (element.widget as Focus).focusNode)
        .whereType<FocusNode>()
        .where((node) => node.canRequestFocus)
        .toList();
    expect(nodes, hasLength(1));
    nodes.single.requestFocus();
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(values, isNotEmpty);

    final before = values.length;
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(values.length, before);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(values.length, before);
  });
}
