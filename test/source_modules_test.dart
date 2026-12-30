import 'dart:typed_data';

import 'package:duanju_app/source_modules.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('PreparedModule', () {
    test('成功项解析出 token 与名称', () {
      final item = PreparedModule.fromJson({
        'name': '鬼片',
        'info': {
          'id': 'guipian',
          'name': '鬼片',
          'version': '1.0.1',
          'adult': false,
          'token': 'a' * 32,
        },
      });
      expect(item.ok, isTrue);
      expect(item.displayName, '鬼片');
      expect(item.module!.id, 'guipian');
      expect(item.module!.token, 'a' * 32);
    });

    test('失败项带原因且不算成功', () {
      final item = PreparedModule.fromJson({
        'name': 'bundle.zip',
        'error': '安装包不是有效的 zip 文件',
      });
      expect(item.ok, isFalse);
      expect(item.displayName, 'bundle.zip');
      expect(item.error, contains('zip'));
    });

    test('token 为空时不算成功', () {
      final item = PreparedModule.fromJson({
        'name': 'x',
        'info': {'id': 'x', 'name': 'X', 'token': ''},
      });
      expect(item.ok, isFalse);
    });
  });

  group('DynamicHostPolicy', () {
    test('解析脚本自注册策略', () {
      final module = SourceModule.fromJson({
        'id': 'dyn',
        'name': '动态站',
        'api': 2,
        'hosts': ['nav.example.com'],
        'dynamicHosts': {
          'mode': 'script',
          'max': 2,
          'httpsOnly': false,
          'includeSubdomains': true,
          'active': ['a.example.xyz', 'b.example.xyz'],
        },
      });
      final policy = module.dynamicHosts!;
      expect(module.api, 2);
      expect(policy.isScript, isTrue);
      expect(policy.isDiscovered, isFalse);
      expect(policy.max, 2);
      expect(policy.httpsOnly, isFalse);
      expect(policy.includeSubdomains, isTrue);
      expect(policy.active, ['a.example.xyz', 'b.example.xyz']);
      // 脚本自注册 + 明文 HTTP 都要标红提示。
      expect(isDynamicHostWarning(module), isTrue);
      expect(describeDynamicHostPolicy(module), contains('HTTP / HTTPS'));
      expect(describeDynamicHostPolicy(module), contains('子域名'));
    });

    test('解析导航页发现策略', () {
      final module = SourceModule.fromJson({
        'id': 'nav',
        'name': '导航站',
        'api': 2,
        'dynamicHosts': {
          'mode': 'discovered',
          'sources': ['https://nav.example.com/feed/nav.json'],
        },
      });
      final policy = module.dynamicHosts!;
      expect(policy.isDiscovered, isTrue);
      // 后端没写 max 时按 4 兜底；httpsOnly 缺省为 true。
      expect(policy.max, 4);
      expect(policy.httpsOnly, isTrue);
      expect(policy.active, isEmpty);
      expect(isDynamicHostWarning(module), isFalse);
      expect(
        describeDynamicHostPolicy(module),
        contains('https://nav.example.com/feed/nav.json'),
      );
    });

    test('老模块没有动态域名策略', () {
      final module = SourceModule.fromJson({'id': 'old', 'name': '老站'});
      expect(module.dynamicHosts, isNull);
      expect(describeDynamicHostPolicy(module), isEmpty);
      expect(isDynamicHostWarning(module), isFalse);
    });

    test('带账号能力的模块追加凭证提示', () {
      final module = SourceModule.fromJson({
        'id': 'acc',
        'name': '账号站',
        'api': 2,
        'capabilities': ['account'],
        'dynamicHosts': {
          'mode': 'discovered',
          'sources': ['https://nav.example.com/'],
        },
      });
      expect(describeDynamicHostPolicy(module), contains('账号凭证'));
      expect(isDynamicHostWarning(module), isTrue);
    });
  });

  group('ModuleExport', () {
    test('保留模块名与数量', () {
      final export = ModuleExport(
        bytes: Uint8List.fromList([1, 2, 3]),
        names: const ['guipian', 'hongguo'],
        count: 2,
      );
      expect(export.count, 2);
      expect(export.names, ['guipian', 'hongguo']);
      expect(export.bytes.length, 3);
    });
  });

  group('latestModuleIndexEntries', () {
    const bundledOld = ModuleIndexEntry(
      id: 'hongguo',
      name: '红果',
      version: '1.0.0',
      bundled: true,
    );
    const remoteNew = ModuleIndexEntry(
      id: 'hongguo',
      name: '红果',
      version: '1.2.0',
    );

    test('内置旧条目在前时优先取远程新版本条目', () {
      final latest = latestModuleIndexEntries([bundledOld, remoteNew]);
      expect(latest['hongguo']!.version, '1.2.0');
      expect(latest['hongguo']!.bundled, isFalse);
    });

    test('远程新条目在前时不会被后面的内置旧条目覆盖', () {
      final latest = latestModuleIndexEntries([remoteNew, bundledOld]);
      expect(latest['hongguo']!.version, '1.2.0');
      expect(latest['hongguo']!.bundled, isFalse);
    });

    test('版本相同时优先取非内置条目以便从仓库拉取', () {
      final latest = latestModuleIndexEntries([
        const ModuleIndexEntry(
          id: 'hongguo',
          name: '红果',
          version: '1.2.0',
          bundled: true,
        ),
        remoteNew,
      ]);
      expect(latest['hongguo']!.bundled, isFalse);
    });

    test('保留其它模块并忽略空标识', () {
      final latest = latestModuleIndexEntries([
        bundledOld,
        remoteNew,
        const ModuleIndexEntry(id: '', name: '空', version: '9.0.0'),
        const ModuleIndexEntry(id: 'other', name: '其它', version: '0.1.0'),
      ]);
      expect(latest.keys.toSet(), {'hongguo', 'other'});
    });
  });
}
