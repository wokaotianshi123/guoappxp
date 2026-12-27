import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:duanju_app/app_update.dart';
import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/js_source/js_source_gateway.dart';
import 'package:duanju_app/js_source/js_source_models.dart';
import 'package:duanju_app/js_source/js_source_service.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/py_source/py_source_gateway.dart';
import 'package:duanju_app/py_source/py_source_models.dart';
import 'package:duanju_app/py_source/py_source_service.dart';
import 'package:duanju_app/source_hub.dart';
import 'package:duanju_app/source_modules.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

class _HubFakeRepository extends FakeRepository {
  final List<String> preparedPaths = [];
  final List<String> customContents = [];
  final List<String> tvboxUrls = [];
  Map<String, dynamic> customResult = const {
    'added': [],
    'updated': [],
    'failed': [],
  };
  Object? customError;
  Map<String, dynamic> tvboxResult = const {'supportedCount': 0};
  List<CustomSourceSite> customSites = const [];

  @override
  Future<List<PreparedModule>> prepareModules({
    List<String> files = const [],
    List<String> urls = const [],
  }) async {
    preparedPaths.addAll(files);
    return [
      for (var i = 0; i < files.length; i++)
        PreparedModule(
          name: 'm$i',
          module: SourceModule(
            id: 'mod$i',
            name: '模块$i',
            installed: true,
            token: 'token$i',
          ),
        ),
    ];
  }

  @override
  Future<String> installModule(String token) async => 'mod_${token}_installed';

  @override
  Future<Map<String, dynamic>> importCustomSources(String content) async {
    customContents.add(content);
    if (customError != null) throw customError!;
    return customResult;
  }

  @override
  Future<List<CustomSourceSite>> customSources() async => customSites;

  @override
  Future<Map<String, dynamic>> tvboxSubscribe(String url) async {
    tvboxUrls.add(url);
    return tvboxResult;
  }
}

Uint8List _zip(List<({String name, String body})> files) {
  final archive = Archive();
  for (final file in files) {
    final bytes = utf8.encode(file.body);
    archive.add(ArchiveFile(file.name, bytes.length, bytes));
  }
  return Uint8List.fromList(ZipEncoder().encodeBytes(archive));
}

Uint8List _moduleZip() => _zip([
  (
    name: 'manifest.json',
    body: jsonEncode({'id': 'demo', 'name': '示例模块', 'version': '1.0.0'}),
  ),
  (name: 'main.js', body: 'exports.catalog = () => [];'),
]);

Future<LocalStore> _openStore() async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  return LocalStore.open(prefs, temporaryFiles());
}

class _FakePyService extends PySourceService {
  final List<PySourceMeta> _items = [];
  final List<String> importedFiles = [];

  @override
  List<PySourceMeta> get sources => List.unmodifiable(_items);

  @override
  Future<void> initialize() async {}

  @override
  Future<PyImportResult> import(String script, String fileName) async {
    if (!script.contains('class Spider')) {
      return const PyImportResult.failed('未找到 class Spider，不是 TVBox py 蜘蛛');
    }
    final meta = PySourceMeta(
      id: 'fakepy_${_items.length}',
      name: '测试PY源${_items.length}',
      fileName: fileName,
    );
    _items.add(meta);
    importedFiles.add(fileName);
    return PyImportResult.ok(meta);
  }

  @override
  Future<PyZipImportResult> importZip(Uint8List bytes) async {
    final result = await import('class Spider: pass', 'from_zip.py');
    return PyZipImportResult(imported: [result.meta!]);
  }

  @override
  Future<PySubscriptionResult> importLocalSubscription(
    String text, {
    String? configPath,
  }) async {
    final result = await import('class Spider: pass', 'from_json.py');
    return PySubscriptionResult(imported: [result.meta!]);
  }
}

class _FakeJsService extends JsSourceService {
  final List<JsSourceMeta> _items = [];
  final List<String> importedFiles = [];

  @override
  List<JsSourceMeta> get sources => List.unmodifiable(_items);

  @override
  Future<void> initialize() async {}

  @override
  Future<JsImportResult> import(String script, String fileName) async {
    final meta = JsSourceMeta(
      id: 'fakejs_${_items.length}',
      name: '测试JS源${_items.length}',
      fileName: fileName,
    );
    _items.add(meta);
    importedFiles.add(fileName);
    return JsImportResult.ok(meta);
  }

  @override
  Future<JsZipImportResult> importZip(Uint8List bytes) async {
    final result = await import('var spider = {};', 'from_zip.js');
    return JsZipImportResult(imported: [result.meta!]);
  }

  @override
  Future<JsSubscriptionResult> importLocalSubscription(
    String text, {
    String? configPath,
  }) async {
    final result = await import('var spider = {};', 'from_json.js');
    return JsSubscriptionResult(imported: [result.meta!]);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory globalTemp;

  setUpAll(() async {
    globalTemp = await Directory.systemTemp.createTemp(
      'source-hub-test-cache-',
    );
    addTearDown(() => globalTemp.delete(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => globalTemp.path,
        );
  });

  group('classifyLocalSourceEntry', () {
    test('识别 module / js / py / xbpq 目录内的源文件', () {
      expect(
        classifyLocalSourceEntry('a.zip', 'module')?.kind,
        SourceHubKind.module,
      );
      expect(
        classifyLocalSourceEntry('a.idjplugin', 'module')?.folder,
        'module',
      );
      expect(
        classifyLocalSourceEntry('a.js', 'js/sub')?.kind,
        SourceHubKind.js,
      );
      expect(classifyLocalSourceEntry('a.py', 'py')?.kind, SourceHubKind.py);
      expect(
        classifyLocalSourceEntry('a.json', 'xbpq')?.kind,
        SourceHubKind.xbpq,
      );
      expect(classifyLocalSourceEntry('bundle.zip', '')?.folder, '');
      expect(classifyLocalSourceEntry('readme.txt', 'module'), isNull);
      expect(classifyLocalSourceEntry('._a.zip', 'module'), isNull);
    });
  });

  test('scanLocalSourceFiles 识别 module / js / py 目录且根目录扫描不重复', () async {
    final tempDir = await Directory.systemTemp.createTemp('hub-scan-');
    addTearDown(() => tempDir.delete(recursive: true));

    final root = '${tempDir.path}/xiaoguo';
    for (final folder in ['module', 'js', 'py']) {
      await Directory('$root/$folder').create(recursive: true);
    }
    await File('$root/module/a.zip').writeAsBytes([1, 2]);
    await Directory('$root/module/sub').create();
    await File('$root/module/sub/b.idjplugin').writeAsBytes([1]);
    await File('$root/js/c.js').writeAsString('x=1');
    await File('$root/py/d.py').writeAsString('x=1');
    await File('$root/root-pack.zip').writeAsBytes([1]);

    final files = await scanLocalSourceFiles(rootOverride: root);
    final names = files.map((f) => f.name).toList()..sort();
    expect(names, ['a.zip', 'b.idjplugin', 'c.js', 'd.py', 'root-pack.zip']);
    expect(files.where((f) => f.folder == 'module'), hasLength(2));
    expect(files.where((f) => f.folder == 'js'), hasLength(1));
    expect(files.where((f) => f.folder == 'py'), hasLength(1));
  });

  group('classifyLocalZipRoute', () {
    test('单模块包与文件夹布局合集都走模块导入，不误判成合集', () {
      expect(
        classifyLocalZipRoute(
          ZipDecoder().decodeBytes(_moduleZip()),
          SourceHubKind.module,
        ),
        LocalZipRoute.module,
      );
      final folderBundle = _zip([
        (name: 'foo/manifest.json', body: '{"id":"foo","name":"Foo"}'),
        (name: 'foo/main.js', body: 'x=1'),
        (name: 'bar/manifest.json', body: '{"id":"bar","name":"Bar"}'),
        (name: 'bar/main.js', body: 'x=2'),
      ]);
      expect(
        classifyLocalZipRoute(
          ZipDecoder().decodeBytes(folderBundle),
          SourceHubKind.module,
        ),
        LocalZipRoute.module,
      );
      final nestedBundle = _zip([(name: 'foo.zip', body: 'dummy')]);
      expect(
        classifyLocalZipRoute(
          ZipDecoder().decodeBytes(nestedBundle),
          SourceHubKind.module,
        ),
        LocalZipRoute.module,
      );
    });

    test('按目录组织的混合包与纯 JS / PY 压缩包正确分流', () {
      final collection = _zip([
        (name: 'xiaoguo/module/a.zip', body: 'x'),
        (name: 'xiaoguo/js/b.js', body: 'x'),
      ]);
      expect(
        classifyLocalZipRoute(
          ZipDecoder().decodeBytes(collection),
          SourceHubKind.module,
        ),
        LocalZipRoute.collection,
      );

      final jsZip = _zip([
        (name: 'a.js', body: 'x=1'),
        (
          name: 'xiaoguo.json',
          body: '{"sources":[{"name":"a","url":".\\\\a.js"}]}',
        ),
      ]);
      expect(
        classifyLocalZipRoute(
          ZipDecoder().decodeBytes(jsZip),
          SourceHubKind.js,
        ),
        LocalZipRoute.jsZip,
      );
      expect(
        classifyLocalZipRoute(
          ZipDecoder().decodeBytes(jsZip),
          SourceHubKind.module,
        ),
        LocalZipRoute.jsZip,
      );

      final pyZip = _zip([(name: 'spider.py', body: 'class Spider: pass')]);
      expect(
        classifyLocalZipRoute(
          ZipDecoder().decodeBytes(pyZip),
          SourceHubKind.py,
        ),
        LocalZipRoute.pyZip,
      );
    });
  });

  group('importLocalSourceData', () {
    test('单模块 zip 交给 prepareModules 安装，不丢模块', () async {
      final repo = _HubFakeRepository();
      final store = await _openStore();
      final report = await importLocalSourceData(
        'demo.zip',
        _moduleZip(),
        hint: SourceHubKind.module,
        repository: repo,
        store: store,
      );
      expect(repo.preparedPaths, hasLength(1));
      expect(report.modules, 1);
      expect(report.js, 0);
      expect(report.failures, isEmpty);
    });

    test('.idjplugin 与文件夹布局模块包也能安装', () async {
      final repo = _HubFakeRepository();
      final store = await _openStore();
      final plugin = await importLocalSourceData(
        'demo.idjplugin',
        _moduleZip(),
        hint: SourceHubKind.module,
        repository: repo,
        store: store,
      );
      expect(plugin.modules, 1);

      final folderZip = _zip([
        (name: 'demo/manifest.json', body: '{"id":"demo","name":"Demo"}'),
        (name: 'demo/main.js', body: 'x=1'),
      ]);
      final folderReport = await importLocalSourceData(
        'folder.zip',
        folderZip,
        hint: SourceHubKind.module,
        repository: repo,
        store: store,
      );
      expect(folderReport.modules, 1);
    });

    test('本地 XBPQ JSON 按核心返回的源数量汇总', () async {
      final repo = _HubFakeRepository()
        ..customResult = {
          'added': [
            {'id': 'custom:1'},
            {'id': 'custom:2'},
          ],
          'updated': [],
        }
        ..customSites = const [
          CustomSourceSite(
            id: 'custom:1',
            name: '一',
            base: 'https://a.example',
          ),
          CustomSourceSite(
            id: 'custom:2',
            name: '二',
            base: 'https://b.example',
          ),
        ];
      final store = await _openStore();
      final report = await importLocalSourceData(
        'xbpq.json',
        Uint8List.fromList(utf8.encode('{"sites":[]}')),
        hint: SourceHubKind.xbpq,
        repository: repo,
        store: store,
      );
      expect(report.xbpq, 2);
      expect(store.customSources.map((s) => s.id), ['custom:1', 'custom:2']);
    });
  });

  group('importXbpqHubSubscription', () {
    const url = 'https://raw.githubusercontent.com/x/y/main/hongguo.json';

    test('自定义 XBPQ 订阅走 importCustomSources 并同步站源表', () async {
      final repo = _HubFakeRepository()
        ..customResult = {
          'added': List.generate(36, (i) => {'id': 'custom:$i'}),
          'updated': [],
        }
        ..customSites = [
          for (var i = 0; i < 36; i++)
            CustomSourceSite(
              id: 'custom:$i',
              name: '源$i',
              base: 'https://s$i.example',
            ),
        ];
      final store = await _openStore();
      final message = await importXbpqHubSubscription(
        url,
        repository: repo,
        store: store,
      );
      expect(message, contains('36'));
      expect(repo.customContents, [url]);
      expect(repo.tvboxUrls, isEmpty);
      expect(store.customSources, hasLength(36));
    });

    test('自定义解析不支持时回退 TVBox 订阅', () async {
      final repo = _HubFakeRepository()
        ..customError = StateError('未能从文件中识别出任何站点')
        ..tvboxResult = {'supportedCount': 12};
      final store = await _openStore();
      final message = await importXbpqHubSubscription(
        url,
        repository: repo,
        store: store,
      );
      expect(message, contains('12'));
      expect(repo.tvboxUrls, [url]);
    });

    test('两种格式都没有可导入站点时明确报错', () async {
      final repo = _HubFakeRepository()
        ..customResult = {
          'added': [],
          'updated': [],
          'skipped': ['文件结构无法识别'],
        };
      final store = await _openStore();
      await expectLater(
        importXbpqHubSubscription(url, repository: repo, store: store),
        throwsA(isA<AppFailure>()),
      );
    });
  });

  group('本地导入同步站源注册表与真实计数', () {
    tearDown(() {
      SourceSite.installPy(const []);
      SourceSite.installJs(const []);
    });

    test('单个 .py（SAF 字节导入同路径）立即出现在 SourceSite 与已安装列表', () async {
      final py = _FakePyService();
      await PySourceGateway.instance.attach(py);
      final repo = _HubFakeRepository();
      final store = await _openStore();
      var notified = 0;
      store.addListener(() => notified++);

      final report = await importLocalSourceData(
        'demo.py',
        Uint8List.fromList(utf8.encode('class Spider:\n    pass\n')),
        hint: SourceHubKind.py,
        repository: repo,
        store: store,
        py: py,
      );

      expect(report.py, 1);
      expect(report.failures, isEmpty);
      expect(report.addedSiteIds, [py.sources.single.sourceId]);
      expect(SourceSite.pyValues.map((s) => s.id), [
        py.sources.single.sourceId,
      ]);
      expect(
        store.permittedSources.map((s) => s.id),
        contains(py.sources.single.sourceId),
      );
      expect(notified, greaterThan(0));
    });

    test('纯 PY zip 路由同样刷新网关并返回新增站源 ID', () async {
      final py = _FakePyService();
      await PySourceGateway.instance.attach(py);
      final repo = _HubFakeRepository();
      final store = await _openStore();

      final report = await importLocalSourceData(
        'py-pack.zip',
        _zip([(name: 'a.py', body: 'class Spider: pass')]),
        hint: SourceHubKind.py,
        repository: repo,
        store: store,
        py: py,
      );

      expect(report.py, 1);
      expect(py.importedFiles, ['from_zip.py']);
      expect(SourceSite.pyValues, hasLength(1));
      expect(report.addedSiteIds, [py.sources.single.sourceId]);
    });

    test('JS 单文件与 zip 导入后立即进入 SourceSite.jsValues', () async {
      final js = _FakeJsService();
      await JsSourceGateway.instance.attach(js);
      final repo = _HubFakeRepository();
      final store = await _openStore();

      final single = await importLocalSourceData(
        'a.js',
        Uint8List.fromList(utf8.encode('var spider = {};')),
        hint: SourceHubKind.js,
        repository: repo,
        store: store,
        js: js,
      );
      final zipped = await importLocalSourceData(
        'js-pack.zip',
        _zip([(name: 'b.js', body: 'var spider = {};')]),
        hint: SourceHubKind.js,
        repository: repo,
        store: store,
        js: js,
      );

      expect(single.js, 1);
      expect(zipped.js, 1);
      expect(js.importedFiles, ['a.js', 'from_zip.js']);
      expect(SourceSite.jsValues, hasLength(2));
      expect(zipped.addedSiteIds.length, 1);
      expect(
        store.permittedSources.where((s) => s.id.startsWith('js:')),
        hasLength(2),
      );
    });

    test('XBPQ 一个源都没导入时不虚报 1，且给出原因', () async {
      final repo = _HubFakeRepository()
        ..customResult = {
          'added': const [],
          'updated': const [],
          'failed': const [],
          'skipped': ['规则缺少 url'],
        };
      final store = await _openStore();

      final report = await importLocalSourceData(
        'bad.json',
        Uint8List.fromList(utf8.encode('{"sites":[{"name":"坏"}]}')),
        hint: SourceHubKind.xbpq,
        repository: repo,
        store: store,
      );

      expect(report.xbpq, 0);
      expect(report.total, 0);
      expect(report.summary, isNot(contains('已导入 XBPQ')));
      expect(report.failures.join(' '), contains('规则缺少 url'));
    });

    test('带 js/py 子目录的模块包仍按模块导入，不误拆成合集', () async {
      final repo = _HubFakeRepository();
      final store = await _openStore();
      final zip = _zip([
        (name: 'manifest.json', body: '{"id":"modx","name":"ModX"}'),
        (name: 'main.js', body: 'module.exports = {};'),
        (name: 'py/helper.py', body: 'x = 1'),
      ]);
      expect(
        classifyLocalZipRoute(
          ZipDecoder().decodeBytes(zip),
          SourceHubKind.module,
        ),
        LocalZipRoute.module,
      );

      final report = await importLocalSourceData(
        'with-assets.zip',
        zip,
        hint: SourceHubKind.module,
        repository: repo,
        store: store,
      );
      expect(repo.preparedPaths, hasLength(1));
      expect(report.modules, 1);
      expect(report.js, 0);
      expect(report.py, 0);
    });

    test('JS/PY 订阅 xiaoguo.json 不误判为 XBPQ，按沙箱订阅导入', () async {
      final py = _FakePyService();
      await PySourceGateway.instance.attach(py);
      final repo = _HubFakeRepository();
      final store = await _openStore();

      final report = await importLocalSourceData(
        'xiaoguo.json',
        Uint8List.fromList(
          utf8.encode(
            '{"sources":[{"name":"a","url":"https://example.com/a.py"}]}',
          ),
        ),
        hint: SourceHubKind.py,
        repository: repo,
        store: store,
        py: py,
      );

      expect(repo.customContents, isEmpty);
      expect(report.py, 1);
      expect(py.importedFiles, ['from_json.py']);
      expect(SourceSite.pyValues, hasLength(1));
    });
  });

  group('openUpdateAssetInBrowser', () {
    final messenger = TestDefaultBinaryMessengerBinding.instance;
    const channel = MethodChannel('plugins.flutter.io/url_launcher');

    tearDown(() {
      messenger.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    });

    test('把当前安装包地址交给外部浏览器打开', () async {
      final launched = <String>[];
      messenger.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method == 'launch') {
          launched.add((call.arguments as Map)['url'] as String);
          return true;
        }
        return false;
      });
      const asset = UpdateAsset(
        name: 'app-release.apk',
        url:
            'https://github.com/wokaotianshi123/guoappxp/releases/download/app-v2.1.72-203/app-release.apk',
      );
      await openUpdateAssetInBrowser(asset);
      expect(launched, [asset.url]);
    });

    test('非法地址不调用浏览器直接报错', () async {
      var called = false;
      messenger.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        called = true;
        return true;
      });
      await expectLater(
        openUpdateAssetInBrowser(const UpdateAsset(name: 'x.apk', url: 'bad')),
        throwsA(isA<UpdateFailure>()),
      );
      expect(called, isFalse);
    });
  });
}
