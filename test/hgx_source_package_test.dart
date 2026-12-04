import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/js_source/hgx_source_package.dart';
import 'package:duanju_app/js_source/js_source_models.dart';
import 'package:flutter_test/flutter_test.dart';

/// HGhubX v1 源包的解析与转换。
///
/// 包本身是 JSON（`hg.json`），沙箱只认「一个脚本一个 .js」，所以导入时要把
/// 包写成带标记的脚本；这些用例保证写出去的脚本能被原样读回来，并且
/// `parseJsSourceMeta` 能认出 id/name（否则导入会失败）。
void main() {
  Map<String, dynamic> manifest({String id = 'com.example.demo', String name = '示例源'}) => {
    'id': id,
    'name': name,
    'version': '1.2.3',
    'author': 'tester',
    'description': '一个用来测试的源',
    'apiVersion': '1',
    'runtime': {'kind': 'quickjs', 'entry': 'inline'},
    'network': {
      'origins': ['https://api.example.com'],
      'mediaOrigins': ['https://cdn.example.com'],
    },
    'catalog': {
      'shortcuts': [
        {'id': 'newest', 'label': '最近上新'},
      ],
      'channels': [
        {'id': 'anime', 'label': '动漫'},
      ],
    },
  };

  String packageJson({Map<String, dynamic>? data}) => jsonEncode({
    'schemaVersion': 1,
    'manifest': data ?? manifest(),
    'code': 'module.exports = { home() { return { items: [] }; } };',
    'updateUrls': ['https://example.com/hg.json'],
  });

  group('解析', () {
    test('裸 JSON 能解析出 id/name/version', () {
      final package = HgxSourcePackage.tryParse(packageJson());
      expect(package, isNotNull);
      expect(package!.id, 'com.example.demo');
      expect(package.name, '示例源');
      expect(package.version, '1.2.3');
      expect(package.updateUrls, ['https://example.com/hg.json']);
    });

    test('带 BOM 的 JSON 也能解析', () {
      final package = HgxSourcePackage.tryParse('\uFEFF${packageJson()}');
      expect(package?.id, 'com.example.demo');
    });

    test('分享口令（gzip + Base64URL）能解析', () {
      final raw = gzip.encode(utf8.encode(packageJson()));
      final token =
          'hghubx-src://${base64Url.encode(raw).replaceAll('=', '')}';
      final package = HgxSourcePackage.tryParse(token);
      expect(package?.id, 'com.example.demo');
      expect(package?.code, contains('module.exports'));
    });

    test('普通订阅 JSON 不会被当成源包', () {
      expect(
        HgxSourcePackage.tryParse('{"sources":[{"name":"a","url":"./a.js"}]}'),
        isNull,
      );
      expect(HgxSourcePackage.tryParse('var meta = { id: "x", name: "y" };'), isNull);
    });

    test('id 不合规的包被拒绝', () {
      final text = packageJson(
        data: manifest(id: 'Bad_Id!', name: '坏 id'),
      );
      expect(HgxSourcePackage.tryParse(text), isNull);
    });

    test('缺 code 的包被拒绝', () {
      final text = jsonEncode({'schemaVersion': 1, 'manifest': manifest()});
      expect(HgxSourcePackage.tryParse(text), isNull);
    });
  });

  group('清单分类', () {
    test('shortcuts 与 channels 按声明顺序摊平，跳过图文频道', () {
      final package = HgxSourcePackage.tryParse(
        packageJson(
          data: {
            ...manifest(),
            'catalog': {
              'shortcuts': [
                {'id': 'newest', 'label': '最近上新'},
                {'id': 'recommend', 'label': '热门推荐'},
              ],
              'channels': [
                {'id': 'ai-duanju', 'label': 'AI成人短剧', 'kind': 'video'},
                {'id': 'remen-chigua', 'label': '吃瓜视频', 'kind': 'post'},
                {'id': 'newest', 'label': '重复项'},
              ],
            },
          },
        ),
      )!;
      expect(
        [for (final row in package.catalogCategories) '${row.id}=${row.name}'],
        ['newest=最近上新', 'recommend=热门推荐', 'ai-duanju=AI成人短剧'],
      );
    });

    test('没有 catalog 时返回空表（交给脚本自己的 home）', () {
      final data = manifest()..remove('catalog');
      final package = HgxSourcePackage.tryParse(packageJson(data: data))!;
      expect(package.catalogCategories, isEmpty);
    });

    test('真实 hg.json 的分类与 prelude 一致', () {
      final file = File('C:/Users/Administrator/Desktop/hg.json');
      if (!file.existsSync()) return;
      final package = HgxSourcePackage.tryParse(file.readAsStringSync())!;
      expect(
        [for (final row in package.catalogCategories) row.id],
        ['newest', 'recommend', 'ai-duanju', 'ai-manju', 'original'],
      );
    });
  });

  group('转换', () {
    test('toScript 写出的脚本能被 parseJsSourceMeta 认出', () {
      final package = HgxSourcePackage.tryParse(packageJson())!;
      final script = package.toScript();
      final meta = parseJsSourceMeta(script, 'com.example.demo.js');
      expect(meta, isNotNull);
      expect(meta!.id, 'com.example.demo');
      expect(meta.name, '示例源');
      expect(meta.version, '1.2.3');
      expect(meta.description, '一个用来测试的源');
      expect(meta.author, 'tester');
      expect(meta.features, contains('search'));
    });

    test('落盘脚本能原样读回包', () {
      final package = HgxSourcePackage.tryParse(packageJson())!;
      final roundTrip = HgxSourcePackage.fromScript(package.toScript());
      expect(roundTrip, isNotNull);
      expect(roundTrip!.code, package.code);
      expect(roundTrip.manifest['network'], package.manifest['network']);
      expect(roundTrip.updateUrls, package.updateUrls);
    });

    test('裸 hg.json 落盘（旧版/手工拷贝）也能读回包', () {
      final text = packageJson();
      final package = HgxSourcePackage.fromStoredScript(text);
      expect(package, isNotNull);
      expect(package!.id, 'com.example.demo');
      expect(
        HgxSourcePackage.fromStoredScript(
          'var meta = { id: "plain", name: "普通脚本" };',
        ),
        isNull,
      );
    });

    test('code 里带注释结束符也不影响读回', () {
      final text = jsonEncode({
        'schemaVersion': 1,
        'manifest': manifest(),
        'code': 'module.exports = { note: "/* 危险 */" };',
      });
      final package = HgxSourcePackage.tryParse(text)!;
      final roundTrip = HgxSourcePackage.fromScript(package.toScript());
      expect(roundTrip?.code, package.code);
    });

    test('导入 hg.json 这类真实包时 id 保持原样', () {
      final file = File('C:/Users/Administrator/Desktop/hg.json');
      if (!file.existsSync()) return;
      final package = HgxSourcePackage.tryParse(file.readAsStringSync());
      expect(package, isNotNull);
      expect(package!.id, 'com.hghubx.huangguo');
      expect(package.toScript(), contains('__hgxMeta'));
      expect(parseJsSourceMeta(package.toScript(), 'x.js')?.name, package.name);
    });
  });
}
