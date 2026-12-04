import 'dart:convert';

import 'package:duanju_app/js_source/hgx_source_package.dart';
import 'package:duanju_app/js_source/js_source_gateway.dart';
import 'package:duanju_app/js_source/js_source_models.dart';
import 'package:duanju_app/js_source/js_source_service.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/source_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

/// Android 上首次装载脚本运行时可能很慢甚至被取消，分类条不该因此只剩「全部」。
/// HGhubX 的分类本来就是 manifest 的静态声明，这里验证网关能直接从源包拿到。
class _ScriptOnlyService extends JsSourceService {
  _ScriptOnlyService(this.scripts);

  final Map<String, String> scripts;

  @override
  Future<void> initialize() async {}

  @override
  String? scriptOf(String id) => scripts[id];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('HGhubX 源包分类不依赖 QuickJS 运行时', () async {
    final package = HgxSourcePackage(
      manifest: {
        'id': 'hg.test',
        'name': '测试源',
        'catalog': {
          'shortcuts': [
            {'id': 'newest', 'label': '最近上新'},
          ],
          'channels': [
            {'id': 'ai-duanju', 'label': 'AI成人短剧', 'kind': 'video'},
            {'id': 'ai-manju', 'label': 'AI成人漫剧', 'kind': 'video'},
            {'id': 'original', 'label': '原创', 'kind': 'video'},
            {'id': 'remen-chigua', 'label': '吃瓜视频', 'kind': 'post'},
          ],
        },
      },
      code: 'module.exports = {};',
    );
    final script = package.toScript();
    await JsSourceGateway.instance
        .attach(_ScriptOnlyService({'hg.test': script}));

    final rows = await JsSourceGateway.instance.categories(jsSourceIdOf('hg.test'));
    expect(
      [for (final row in rows) row.id],
      ['newest', 'ai-duanju', 'ai-manju', 'original'],
    );
    expect(
      [for (final row in rows) row.name],
      ['最近上新', 'AI成人短剧', 'AI成人漫剧', '原创'],
    );
  });

  test('普通脚本仍走原来的网关分类链路', () async {
    await JsSourceGateway.instance.attach(
      _ScriptOnlyService({
        'plain': 'var meta = { id: "plain", name: "普通" };',
      }),
    );
    // 没有源包可兜底、运行时也没初始化，应当明确报错而不是静默给出空分类。
    expect(
      JsSourceGateway.instance.categories(jsSourceIdOf('plain')),
      throwsA(isA<Exception>()),
    );
  });

  test('旧版直接落盘的裸 hg.json 也能拿到分类', () async {
    final raw = jsonEncode({
      'schemaVersion': 1,
      'manifest': {
        'id': 'hg.raw',
        'name': '裸包源',
        'catalog': {
          'shortcuts': [
            {'id': 'newest', 'label': '最近上新'},
          ],
          'channels': [
            {'id': 'original', 'label': '原创', 'kind': 'video'},
            {'id': 'remen-chigua', 'label': '吃瓜视频', 'kind': 'post'},
          ],
        },
      },
      'code': 'module.exports = {};',
    });
    await JsSourceGateway.instance.attach(_ScriptOnlyService({'hg.raw': raw}));
    final rows = await JsSourceGateway.instance.categories(
      jsSourceIdOf('hg.raw'),
    );
    expect([for (final row in rows) row.id], ['newest', 'original']);
  });

  test('源包分类经过分类条组装后页签齐全', () async {
    final package = HgxSourcePackage(
      manifest: {
        'id': 'hg.tabs',
        'name': '页签源',
        'catalog': {
          'shortcuts': [
            {'id': 'newest', 'label': '最近上新'},
            {'id': 'recommend', 'label': '热门推荐'},
          ],
          'channels': [
            {'id': 'ai-duanju', 'label': 'AI成人短剧', 'kind': 'video'},
            {'id': 'ai-manju', 'label': 'AI成人漫剧', 'kind': 'video'},
            {'id': 'original', 'label': '原创', 'kind': 'video'},
          ],
        },
      },
      code: 'module.exports = {};',
    );
    await JsSourceGateway.instance.attach(
      _ScriptOnlyService({'hg.tabs': package.toScript()}),
    );
    final rows = await JsSourceGateway.instance.categories(
      jsSourceIdOf('hg.tabs'),
    );
    // 分类条是「网关返回的分类 + 预置全部」，同时套用显示名归一化。
    final catalog = SourceCatalog(
      FakeRepository()..categoryList = [CatalogCategory.all, ...rows],
      const SourceSite('js:hg.tabs', '页签源', '', available: true),
    );
    await catalog.loadCategories();
    expect(
      [for (final row in catalog.categories) row.id],
      ['', 'newest', 'recommend', 'ai-duanju', 'ai-manju', 'original'],
    );
    expect(
      [for (final row in catalog.categories) row.name],
      ['全部', '最近上新', '热门推荐', 'AI 短剧', 'AI 漫剧', '原创'],
    );
  });

  test('源包分类与 prelude 的 home 声明同源（JSON 不写死）', () {
    final json = jsonEncode({
      'manifest': {
        'id': 'hg.demo',
        'name': '示例',
        'catalog': {
          'shortcuts': [
            {'id': 'a', 'label': '甲'},
          ],
        },
      },
      'code': 'module.exports = {};',
    });
    final package = HgxSourcePackage.tryParse(json)!;
    expect(package.catalogCategories.map((row) => row.id), ['a']);
  });
}
