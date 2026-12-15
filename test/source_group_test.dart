import 'package:duanju_app/models.dart';
import 'package:duanju_app/source_modules.dart';
import 'package:flutter_test/flutter_test.dart';

SourceSite site(String id, {String category = '', String group = ''}) =>
    SourceSite.fromJson({
      'id': id,
      'name': id,
      'description': '',
      'available': true,
      'category': category,
      'group': group,
    });

void main() {
  group('SourceSite.classKey', () {
    test('按来源类型分组，清单类目不再决定分组', () {
      // 模块源与随包内置源（含网盘分享）都归小果模块。
      expect(site('hongguo').classKey, SourceClass.module);
      expect(
        site('huangdou', category: 'shortDrama').classKey,
        SourceClass.module,
      );
      expect(site('sorani', category: 'video').classKey, SourceClass.module);
      expect(site('missav', category: 'adult').classKey, SourceClass.module);
      expect(site('netdisk').classKey, SourceClass.module);
      expect(site('some-new-module').classKey, SourceClass.module);
    });

    test('脚本源、自定义源、订阅源各成一组', () {
      expect(site('js:hongguo').classKey, SourceClass.jsSandbox);
      expect(site('py:demo').classKey, SourceClass.pySandbox);
      expect(site('custom:3f2a').classKey, SourceClass.xbpq);
      expect(site('tvbox_fanty_1a2b3c4d').classKey, SourceClass.subscription);
    });
  });

  group('SourceGroup.byClass', () {
    test('按来源类型顺序分段，空分组不出现', () {
      final groups = SourceGroup.byClass([
        site('netdisk'),
        site('custom:1'),
        site('js:hongguo'),
        site('tvbox_demo_1a2b3c4d'),
        site('hongguo', category: 'shortDrama'),
        site('py:spider'),
      ]);
      expect(groups.map((group) => group.id), [
        SourceClass.module,
        SourceClass.xbpq,
        SourceClass.jsSandbox,
        SourceClass.pySandbox,
        SourceClass.subscription,
      ]);
      expect(groups.first.name, '小果模块');
      expect(groups.first.sources.map((source) => source.id), [
        'netdisk',
        'hongguo',
      ]);
      expect(groups.last.name, '订阅源');
      expect(groups.last.sources.single.id, 'tvbox_demo_1a2b3c4d');
    });

    test('没有脚本源时不出现对应分组', () {
      final groups = SourceGroup.byClass([site('hongguo'), site('sorani')]);
      expect(groups.map((group) => group.id), [SourceClass.module]);
      expect(groups.any((group) => group.id == SourceClass.jsSandbox), isFalse);
    });

    test('只有一个分组时仍返回一组，界面据此不画标题', () {
      final groups = SourceGroup.byClass([site('hongguo')]);
      expect(groups.length, 1);
      expect(groups.single.id, SourceClass.module);
    });
  });

  group('SourceModule 分组标签', () {
    test('模块恒归小果模块组', () {
      expect(
        SourceModule.fromJson({
          'id': 'yaguo',
          'name': '鸭果',
          'category': 'shortDrama',
        }).classLabel,
        '小果模块',
      );
      expect(
        SourceModule.fromJson({
          'id': '360zy',
          'name': '360',
          'category': 'video',
        }).classLabel,
        '小果模块',
      );
    });
  });
}
