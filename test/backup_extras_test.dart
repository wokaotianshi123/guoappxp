import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:duanju_app/backup_extras.dart';
import 'package:duanju_app/js_source/js_source_service.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/py_source/py_source_service.dart';
import 'package:duanju_app/source_modules.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

/// 只实现备份用得着的几项：自定义XBPQ 与模块包。
class _ExtrasRepository extends FakeRepository {
  String custom = '';
  final installed = <String>[];
  bool brokenModules = false;

  @override
  Future<String> exportCustomSources() async => custom;

  @override
  Future<Map<String, dynamic>> importCustomSources(String content) async {
    final decoded = jsonDecode(content);
    if (decoded is! Map || decoded['sites'] is! List) {
      throw const FormatException('自定义源格式不正确');
    }
    custom = content;
    return const {};
  }

  @override
  Future<int> resetCustomSources() async {
    custom = '';
    return 0;
  }

  @override
  Future<List<CustomSourceSite>> customSources() async => custom.isEmpty
      ? const []
      : const [
          CustomSourceSite(id: 'xbpq1', name: '站一', base: 'https://a.example'),
        ];

  @override
  Future<ModuleExport> exportModules({List<String> ids = const []}) async =>
      ModuleExport(
        bytes: Uint8List.fromList([1, 2, 3]),
        names: const ['好模块'],
        count: 1,
      );

  @override
  Future<List<PreparedModule>> prepareModules({
    List<String> files = const [],
    List<String> urls = const [],
  }) async => brokenModules
      ? const [PreparedModule(name: '坏模块', error: '清单无效')]
      : const [
          PreparedModule(
            name: '好模块',
            module: SourceModule(id: 'm1', name: '好模块', token: 't1'),
          ),
        ];

  @override
  Future<String> installModule(String token) async {
    installed.add(token);
    return 'm1';
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // 这些测试验证「没有沙箱」时的分支，先把全局实例清掉，跑完再清一次。
  setUp(() {
    JsSourceService.current = null;
    PySourceService.current = null;
  });
  tearDown(() {
    JsSourceService.current = null;
    PySourceService.current = null;
  });

  test('collect keeps custom sources and the module archive', () async {
    final repository = _ExtrasRepository()
      ..custom = jsonEncode({
        'version': 1,
        'sites': [
          {'id': 'xbpq1', 'name': '站一', 'base': 'https://a.example'},
        ],
      });
    final extras = await collectBackupExtras(repository);

    expect(extras['customSources'], repository.custom);
    expect(base64Decode(extras['moduleArchive'] as String), [1, 2, 3]);
    expect(extras.containsKey('jsSources'), isFalse);
    expect(extras.containsKey('pySources'), isFalse);
  });

  test('apply rebuilds custom sources and installs modules', () async {
    final repository = _ExtrasRepository();
    final store = await openStore();
    final cache = Directory.systemTemp.createTempSync('backup-extras-');
    addTearDown(() => cache.delete(recursive: true));

    final report = await applyBackupExtras(repository, store, {
      'customSources': jsonEncode({
        'version': 1,
        'sites': [
          {'id': 'xbpq1', 'name': '站一', 'base': 'https://a.example'},
        ],
      }),
      'moduleArchive': base64Encode([9, 8, 7]),
    }, cache: cache);

    expect(report.ok, isTrue);
    expect(report.customSources, 1);
    expect(report.modules, 1);
    expect(repository.installed, ['t1']);
    expect(store.customSources.map((site) => site.id), ['xbpq1']);
  });

  test('apply reports missing sandboxes and broken modules', () async {
    final repository = _ExtrasRepository()..brokenModules = true;
    final store = await openStore();
    final cache = Directory.systemTemp.createTempSync('backup-extras-');
    addTearDown(() => cache.delete(recursive: true));

    final report = await applyBackupExtras(repository, store, {
      'jsSources': {
        'active': 'a',
        'archive': base64Encode([1]),
      },
      'moduleArchive': base64Encode([2]),
    }, cache: cache);

    expect(report.ok, isFalse);
    expect(report.modules, 0);
    expect(repository.installed, isEmpty);
    expect(
      report.failures,
      containsAll(['JS 沙箱未启动，JS 脚本没有恢复', contains('坏模块')]),
    );
  });

  test('unreadable custom sources leave the local ones alone', () async {
    final repository = _ExtrasRepository()
      ..custom = jsonEncode({
        'version': 1,
        'sites': [
          {'id': 'local', 'name': '本机源', 'base': 'https://local.example'},
        ],
      });
    final store = await openStore();

    final report = await applyBackupExtras(repository, store, {
      'customSources': '{broken',
    });

    expect(report.ok, isFalse);
    expect(report.customSources, 0);
    expect(repository.custom, contains('本机源'));
  });
}
