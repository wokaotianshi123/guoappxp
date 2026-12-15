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
  test('默认分组按站源类目排序，自定义源和脚本源各成一组', () {
    final sources = [
      _site('video-one', category: SourceClass.video),
      _site('short-one', category: SourceClass.shortDrama),
      _site('custom:0123456789abcdef'),
      _site('js:demo'),
    ];
    final groups = SourceLayout.empty.groups(sources);
    expect(
      [for (final group in groups) group.key],
      [
        SourceClass.shortDrama,
        SourceClass.video,
        SourceClass.xbpq,
        SourceClass.jsSandbox,
      ],
    );
    expect(groups.first.name, '短剧类');
    expect(groups.last.name, 'JS 沙箱');
    expect([for (final site in groups.first.sources) site.id], ['short-one']);
  });

  test('把站源改到自定义分组后按新分组归类，并可用自定义名', () {
    final site = _site('short-one', category: SourceClass.shortDrama);
    final layout = SourceLayout.empty
        .withName('group:1', '常用短剧')
        .withAssignment(site.id, 'group:1');
    final groups = layout.groups([site]);
    expect(groups, hasLength(1));
    expect(groups.single.key, 'group:1');
    expect(groups.single.name, '常用短剧');
    expect(layout.keyOf(site), 'group:1');

    final restored = layout.withoutAssignment(site.id);
    expect(restored.keyOf(site), SourceClass.shortDrama);
    expect(restored.groups([site]).single.name, '短剧类');
  });

  test('分组改名、排序、折叠可以 JSON 往返', () {
    final layout = SourceLayout.empty
        .withName(SourceClass.video, '影视')
        .withName('group:2', '备用')
        .withGroupOrder(['group:2', SourceClass.video])
        .withCollapsed(SourceClass.video, true);
    final restored = SourceLayout.fromJson(layout.toJson());
    expect(restored.nameOf(SourceClass.video), '影视');
    expect(restored.nameOf('group:2'), '备用');
    expect(restored.isCollapsed(SourceClass.video), isTrue);
    expect(
      restored.arrangeKeys([
        SourceClass.shortDrama,
        SourceClass.video,
        'group:2',
      ]),
      ['group:2', SourceClass.video, SourceClass.shortDrama],
    );
  });

  test('删除自定义分组后组内站源回到默认分组', () {
    final site = _site('video-one', category: SourceClass.video);
    final layout = SourceLayout.empty
        .withName('group:3', '临时')
        .withAssignment(site.id, 'group:3')
        .withCollapsed('group:3', true);
    final cleaned = layout.withoutGroup('group:3');
    expect(cleaned.keyOf(site), SourceClass.video);
    expect(cleaned.nameOf('group:3'), 'group:3');
    expect(cleaned.isCollapsed('group:3'), isFalse);
    expect(cleaned.toJson(), isEmpty);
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
