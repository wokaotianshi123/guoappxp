import 'package:duanju_app/source_hub.dart';
import 'package:flutter_test/flutter_test.dart';

HubSourceItem _item(String id, SourceHubKind kind) =>
    HubSourceItem(id: id, name: id, kind: kind);

void main() {
  test('PY 导出文件名去掉 py: 前缀，不含 Windows 禁用字符', () {
    final name = hubExportFileName(
      _item('py:maimeng', SourceHubKind.py),
      '2026-12-30',
    );
    expect(name, 'maimeng-2026-12-30.zip');
    expect(RegExp(r'[<>:"/\\|?*]').hasMatch(name), isFalse);
  });

  test('JS 导出文件名去掉 js: 前缀', () {
    expect(
      hubExportFileName(_item('js:dongli', SourceHubKind.js), '2026-12-30'),
      'dongli-2026-12-30.zip',
    );
  });

  test('XBPQ 与模块导出保持原有命名规则', () {
    expect(
      hubExportFileName(_item('custom:ab12', SourceHubKind.xbpq), '2026-12-30'),
      'xbpq-custom-2026-12-30.json',
    );
    expect(
      hubExportFileName(_item('hongguo', SourceHubKind.module), '2026-12-30'),
      'hongguo-2026-12-30.zip',
    );
  });

  test('文件名中的保留字符与设备名会被替换', () {
    expect(
      hubExportFileName(_item('py:a/b:c', SourceHubKind.py), '2026-12-30'),
      'a_b_c-2026-12-30.zip',
    );
    expect(
      hubExportFileName(_item('py:CON', SourceHubKind.py), '2026-12-30'),
      '_CON-2026-12-30.zip',
    );
  });
}
