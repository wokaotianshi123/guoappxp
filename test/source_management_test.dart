import 'package:duanju_app/models.dart';
import 'package:duanju_app/source_management.dart';
import 'package:flutter_test/flutter_test.dart';

SourceSite _site(
  String id, {
  String name = '',
  String category = '',
  bool module = false,
}) => SourceSite(
  id,
  name.isEmpty ? id : name,
  '',
  category: category,
  available: true,
  module: module,
);

void main() {
  test('默认分组按来源类型排序，脚本源和自定义源各成一组', () {
    final sources = [
      _site('js:demo'),
      _site('short-one', category: 'shortDrama'),
      _site('custom:0123456789abcdef'),
      _site('tvbox_demo_1a2b3c4d'),
      _site('py:spider'),
    ];
    final groups = SourceLayout.empty.groups(sources);
    expect(
      [for (final group in groups) group.key],
      [
        SourceClass.module,
        SourceClass.xbpq,
        SourceClass.jsSandbox,
        SourceClass.pySandbox,
        SourceClass.subscription,
      ],
    );
    expect(groups.first.name, '小果模块');
    expect(groups.last.name, '订阅源');
    expect([for (final site in groups.first.sources) site.id], ['short-one']);
  });

  test('把站源改到自定义分组后按新分组归类，并可用自定义名', () {
    final site = _site('short-one', category: 'shortDrama');
    final layout = SourceLayout.empty
        .withName('group:1', '常用短剧')
        .withAssignment(site.id, 'group:1');
    final groups = layout.groups([site]);
    expect(groups, hasLength(1));
    expect(groups.single.key, 'group:1');
    expect(groups.single.name, '常用短剧');
    expect(layout.keyOf(site), 'group:1');

    final restored = layout.withoutAssignment(site.id);
    expect(restored.keyOf(site), SourceClass.module);
    expect(restored.groups([site]).single.name, '小果模块');
  });

  test('分组改名、排序、折叠可以 JSON 往返', () {
    final layout = SourceLayout.empty
        .withName(SourceClass.jsSandbox, '影视')
        .withName('group:2', '备用')
        .withGroupOrder(['group:2', SourceClass.jsSandbox])
        .withCollapsed(SourceClass.jsSandbox, true);
    final restored = SourceLayout.fromJson(layout.toJson());
    expect(restored.nameOf(SourceClass.jsSandbox), '影视');
    expect(restored.nameOf('group:2'), '备用');
    expect(restored.isCollapsed(SourceClass.jsSandbox), isTrue);
    expect(
      restored.arrangeKeys([
        SourceClass.module,
        SourceClass.jsSandbox,
        'group:2',
      ]),
      ['group:2', SourceClass.module, SourceClass.jsSandbox],
    );
  });

  test('删除自定义分组后组内站源回到默认分组', () {
    final site = _site('video-one', category: 'video');
    final layout = SourceLayout.empty
        .withName('group:3', '临时')
        .withAssignment(site.id, 'group:3')
        .withCollapsed('group:3', true);
    final cleaned = layout.withoutGroup('group:3');
    expect(cleaned.keyOf(site), SourceClass.module);
    expect(cleaned.nameOf('group:3'), 'group:3');
    expect(cleaned.isCollapsed('group:3'), isFalse);
    expect(cleaned.toJson(), isEmpty);
  });

  test('失效源归到「已失效」分组，显式新建的空分组可单独列出', () {
    final site = _site('js:demo');
    final layout = SourceLayout.empty
        .withName('group:empty', '备用')
        .withAssignment(site.id, SourceClass.expired);
    final groups = layout.groups([site]);
    expect(groups.single.key, SourceClass.expired);
    expect(groups.single.name, '已失效');
    // 空分组默认不占位置，但分组管理 / 修改分组需要能看到它。
    expect(
      layout.groups([site], includeEmpty: true).map((group) => group.name),
      containsAll(['已失效', '备用']),
    );
    expect(
      layout.groups([site], includeEmpty: true).any(
        (group) => group.key == 'group:empty' && group.sources.isEmpty,
      ),
      isTrue,
    );
  });

  test('损坏或旧格式的分组配置按空配置处理', () {
    expect(SourceLayout.fromJson(null).toJson(), isEmpty);
    expect(SourceLayout.fromJson('oops').toJson(), isEmpty);
    final layout = SourceLayout.fromJson({
      'names': {'video': '  ', 12: 'x'},
      'assignments': {'source-a': '', 'source-b': 'group:9'},
      'order': ['a', 'a', 1],
      'collapsed': ['a', 'a', 2],
    });
    expect(layout.names, isEmpty);
    expect(layout.assignments, {'source-b': 'group:9'});
    expect(layout.order, ['a']);
    expect(layout.collapsed, {'a'});
  });
}
