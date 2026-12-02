import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:duanju_app/js_source/hpp_adapter.dart';
import 'package:duanju_app/js_source/js_source_models.dart';
import 'package:duanju_app/js_source/js_source_presets.dart';
import 'package:duanju_app/js_source/js_source_service.dart';
import 'package:flutter_test/flutter_test.dart';

const _script = '''
var spider = {
  meta: {
    id: "demo-source",
    name: "演示源",
    version: "1.0.0",
    author: "tester",
  },
  home: function () { return { class: [] }; },
};
''';

/// HGhub 插件（HPP 1.0）的典型写法：ES Module 导出 meta 与能力工厂。
const _hppScript = '''
export const meta = {
  id: 'demo-hpp',
  name: '演示插件',
  version: '1.0.3',
  protocol: 1,
  description: 'HPP 演示源',
};

export default function (hg) {
  return {
    media: {
      async resolvePlayback() {
        return { streams: [] };
      },
    },
  };
}
''';

void main() {
  group('订阅解析', () {
    test('sources 数组：取名称与地址', () {
      final entries = JsSourceService.parseJsSubscription('''
      {"sources":[
        {"name":"A","url":"https://example.com/a.js"},
        {"title":"B","address":"https://example.com/b.js"}
      ]}
      ''');
      expect([for (final entry in entries) entry.name], ['A', 'B']);
      expect(entries.first.url, 'https://example.com/a.js');
    });

    test('裸数组与裸地址都认', () {
      final entries = JsSourceService.parseJsSubscription(
        '["https://example.com/a.js", {"name":"B","src":"https://example.com/b.js"}]',
      );
      expect(entries.length, 2);
      expect(entries[0].name, isEmpty);
      expect(entries[1].name, 'B');
    });

    test('映射写法：源名 → 地址', () {
      final entries = JsSourceService.parseJsSubscription(
        '{"甲源":"https://example.com/a.js"}',
      );
      expect(entries.single.name, '甲源');
      expect(entries.single.url, 'https://example.com/a.js');
    });

    test('不是 JSON 时返回空，交给单个脚本直链兜底', () {
      expect(JsSourceService.parseJsSubscription('var spider = {};'), isEmpty);
    });

    test('非 http 地址被忽略', () {
      final entries = JsSourceService.parseJsSubscription(
        '{"sources":[{"name":"X","url":"file:///tmp/a.js"}]}',
      );
      expect(entries, isEmpty);
    });

    test('相对地址按订阅地址解析成绝对地址', () {
      final base = Uri.parse('https://example.com/subs/list.json');
      final entries = JsSourceService.parseJsSubscription(
        jsonEncode({
          'sources': [
            {'name': '同级', 'url': './a.js'},
            {'name': '子目录', 'url': 'js/b.js'},
            {'name': '根目录', 'url': '/root/c.js'},
            {'name': '上级', 'url': '../lib/d.js'},
            {'name': '反斜杠', 'url': r'.\win\e.js'},
            {'name': '协议相对', 'url': '//cdn.example.com/f.js'},
          ],
        }),
        base: base,
      );
      expect([for (final entry in entries) entry.url], [
        'https://example.com/subs/a.js',
        'https://example.com/subs/js/b.js',
        'https://example.com/root/c.js',
        'https://example.com/lib/d.js',
        'https://example.com/subs/win/e.js',
        'https://cdn.example.com/f.js',
      ]);
    });

    test('没有订阅地址时相对地址仍然忽略', () {
      final entries = JsSourceService.parseJsSubscription(
        '{"sources":[{"name":"X","url":"./a.js"}]}',
      );
      expect(entries, isEmpty);
    });

    test('单个对象写法也认，相对地址同样解析', () {
      final entries = JsSourceService.parseJsSubscription(
        jsonEncode({'name': '单源', 'url': './a.js'}),
        base: Uri.parse('https://example.com/subs/list.json'),
      );
      expect(entries.single.name, '单源');
      expect(entries.single.url, 'https://example.com/subs/a.js');
    });

    test('带 BOM 的订阅 JSON 也能识别', () {
      final entries = JsSourceService.parseJsSubscription(
        '\uFEFF{"sources":[{"name":"A","url":"./a.js"}]}',
        base: Uri.parse('https://example.com/list.json'),
      );
      expect(entries.single.url, 'https://example.com/a.js');
    });

    test(r'''url 写 ".\hongguo.js"（单个反斜杠）也能识别''', () {
      final base = Uri.parse(
        'https://raw.githubusercontent.com/o/r/refs/heads/main/xiaoguojs/xiaoguojs.json',
      );
      // 这是常见的「人写」订阅：JSON 里只有一个反斜杠，严格解析是非法转义。
      final entries = JsSourceService.parseJsSubscription(
        r'{"sources":[{"name":"官方流红果","url":".\hongguo.js"}]}',
        base: base,
      );
      expect(entries.single.name, '官方流红果');
      expect(
        entries.single.url,
        'https://raw.githubusercontent.com/o/r/refs/heads/main/'
        'xiaoguojs/hongguo.js',
      );
    });

    test(r'''url 写 ".\hongguo.js"（合法转义 \\）同样识别''', () {
      final base = Uri.parse(
        'https://raw.githubusercontent.com/o/r/refs/heads/main/xiaoguojs/xiaoguojs.json',
      );
      final entries = JsSourceService.parseJsSubscription(
        r'{"sources":[{"name":"官方流红果","url":".\\hongguo.js"}]}',
        base: base,
      );
      expect(
        entries.single.url,
        'https://raw.githubusercontent.com/o/r/refs/heads/main/'
        'xiaoguojs/hongguo.js',
      );
    });

    test('绝对地址与根路径按标准解析', () {
      final base = Uri.parse('https://example.com/subs/list.json');
      final absolute = JsSourceService.parseJsSubscription(
        '{"sources":[{"url":"https://cdn.example.com/a.js"}]}',
        base: base,
      );
      expect(absolute.single.url, 'https://cdn.example.com/a.js');

      final root = JsSourceService.parseJsSubscription(
        '{"sources":[{"url":"/root/a.js"}]}',
        base: base,
      );
      expect(root.single.url, 'https://example.com/root/a.js');
    });

    test('本地配置保留相对地址，供 zip 内查找', () {
      final entries = JsSourceService.parseLocalSubscription(
        r'{"sources":[{"name":"官方流红果","url":".\hongguo.js"},'
        r'{"name":"子目录","url":"./sub/a.js"},'
        r'{"name":"远程","url":"https://example.com/b.js"}]}',
      );
      expect([for (final entry in entries) entry.url], [
        'hongguo.js',
        'sub/a.js',
        'https://example.com/b.js',
      ]);
      expect([for (final entry in entries) entry.name], ['官方流红果', '子目录', '远程']);
    });
  });

  test('zip 往返：导出的包能按 meta 重新解析出脚本', () {
    final meta = parseJsSourceMeta(_script, 'demo-source.js');
    expect(meta, isNotNull);
    expect(meta!.name, '演示源');
    expect(meta.version, '1.0.0');
  });

  test('zip 编码后可解出 .js 条目并还原 meta', () {
    final archive = Archive()
      ..add(ArchiveFile.string('demo-source.js', _script))
      ..add(ArchiveFile.string('readme.txt', 'ignore me'));
    final bytes = ZipEncoder().encodeBytes(archive);

    final decoded = ZipDecoder().decodeBytes(bytes);
    final scripts = [
      for (final file in decoded)
        if (file.isFile && file.name.toLowerCase().endsWith('.js'))
          utf8.decode(file.content),
    ];
    expect(scripts.length, 1);
    final meta = parseJsSourceMeta(normalizeJsScript(scripts.single), 'demo-source.js');
    expect(meta?.id, 'demo-source');
  });

  test('导出包是 xiaoguo.json + 脚本，地址按同目录相对写法', () {
    final bytes = JsSourceService.buildSubscriptionArchive([
      (name: '演示源', fileName: 'demo-source.js', script: _script),
      (name: '重名脚本', fileName: 'demo-source.js', script: _script),
    ]);
    final files = <String, String>{};
    for (final file in ZipDecoder().decodeBytes(bytes)) {
      if (file.isFile) files[file.name] = utf8.decode(file.content);
    }
    expect(files.keys, containsAll(<String>[
      'xiaoguo.json',
      'demo-source.js',
      'demo-source-2.js',
    ]));

    final config = jsonDecode(files['xiaoguo.json']!) as Map;
    final sources = config['sources'] as List;
    expect((sources[0] as Map)['name'], '演示源');
    // JSON 文件里是两个字符 `\\`，解析出来是一个反斜杠。
    expect((sources[0] as Map)['url'], r'.\demo-source.js');
    expect((sources[1] as Map)['url'], r'.\demo-source-2.js');

    // 导入时按包内相对地址查找：解析后应去掉 `.\` 前缀。
    final entries = JsSourceService.parseLocalSubscription(
      files['xiaoguo.json']!,
    );
    expect([for (final entry in entries) entry.url], [
      'demo-source.js',
      'demo-source-2.js',
    ]);
  });

  group('HGhub 订阅与沙箱适配', () {
    const rawBase =
        'https://raw.githubusercontent.com/lionlee0724/hghub-plugin/'
        'refs/heads/main/manifest.json';
    const proxyBase =
        'https://cfkua.wokaotianshi.eu.org/https://raw.githubusercontent.com/'
        'lionlee0724/hghub-plugin/refs/heads/main/manifest.json';

    test('plugins 数组：每个插件都能解析出名字与地址', () {
      final entries = JsSourceService.parseJsSubscription(
        jsonEncode({
          'name': 'hg',
          'description': 'HGhub 插件合集',
          'plugins': [
            {
              'id': 'apple',
              'name': '小苹果',
              'version': '1.0.2',
              'url': 'plugins/apple.js',
            },
            {
              'id': 'bfzy',
              'name': '暴风资源',
              'version': '1.0.4',
              'url': 'https://cdn.example.com/bfzy.js',
            },
          ],
        }),
        base: Uri.parse(rawBase),
      );
      expect([for (final entry in entries) entry.name], ['小苹果', '暴风资源']);
      expect(
        entries[0].url,
        'https://raw.githubusercontent.com/lionlee0724/hghub-plugin/'
        'refs/heads/main/plugins/apple.js',
      );
      expect(entries[1].url, 'https://cdn.example.com/bfzy.js');
    });

    test('订阅走 cfkua 代理时，插件相对地址不会跳出代理前缀', () {
      final entries = JsSourceService.parseJsSubscription(
        jsonEncode({
          'plugins': [
            {'name': '小苹果', 'url': 'plugins/apple.js'},
          ],
        }),
        base: Uri.parse(proxyBase),
      );
      expect(
        entries.single.url,
        'https://cfkua.wokaotianshi.eu.org/https://raw.githubusercontent.com/'
        'lionlee0724/hghub-plugin/refs/heads/main/plugins/apple.js',
      );
    });

    test('内置 hg 订阅与小果订阅同样只预填地址', () {
      final preset = findPresetSubscription('hg');
      expect(preset, isNotNull);
      expect(preset!.name, 'hg');
      expect(preset.url, proxyBase);
      // 原有 js 源订阅必须保留。
      final xiaoguo = findPresetSubscription('xiaoguo');
      expect(xiaoguo, isNotNull);
      expect(xiaoguo!.name, '小果');
    });

    test('HPP 插件能被识别，普通脚本源不会误判', () {
      expect(HppSandboxAdapter.looksLikeHpp(_hppScript), isTrue);
      expect(HppSandboxAdapter.looksLikeHpp(_script), isFalse);
    });

    test('箭头函数工厂（export default hg =>）也能识别并改写', () {
      // 61 个 HGhub 插件里有 14 个是这种写法；漏判会让脚本原样进沙箱，
      // 直接报 SyntaxError: unsupported keyword: export。
      const arrow = '''
export const meta = { id: "arrow-demo", name: "箭头源" };

export default hg => {
  return { media: {} };
};
''';
      expect(HppSandboxAdapter.looksLikeHpp(arrow), isTrue);
      final stripped = HppSandboxAdapter.stripModuleSyntax(arrow);
      expect(stripped, isNot(contains('export ')));
      expect(stripped, contains('const meta = {'));
      expect(stripped, contains('var __hppFactory = hg =>'));
    });

    test('async 箭头工厂同样识别', () {
      const asyncArrow = 'export default async hg => ({ media: {} });\n';
      expect(HppSandboxAdapter.looksLikeHpp(asyncArrow), isTrue);
      expect(
        HppSandboxAdapter.stripModuleSyntax(asyncArrow),
        contains('var __hppFactory = async hg =>'),
      );
    });

    test('字符串里出现 export 不会被误判', () {
      const text = "var hint = 'export default function (hg) {}';\n"
          'var spider = { meta: {} };\n';
      expect(HppSandboxAdapter.looksLikeHpp(text), isFalse);
    });

    test('导出语法改写后只剩普通变量', () {
      final stripped = HppSandboxAdapter.stripModuleSyntax(_hppScript);
      expect(stripped, isNot(contains('export ')));
      expect(stripped, contains('const meta = {'));
      expect(stripped, contains('var __hppFactory = function (hg)'));
    });

    test('适配后的脚本挂出 spider 供沙箱取用', () {
      final built = HppSandboxAdapter.build(_hppScript, 'var __hppMount = null;');
      expect(
        built,
        contains('globalThis.spider = __hppMount(typeof meta'),
      );
      expect(built, contains('var __hppMount = null;'));
      // 行首不能再出现 export，否则整段在 JavascriptCore 里会直接语法报错。
      expect(RegExp(r'^[ \t]*export\s', multiLine: true).hasMatch(built), isFalse);
    });

    test('HPP 插件的 meta 能被导入流程直接解析', () {
      final meta = parseJsSourceMeta(_hppScript, 'demo-hpp.js');
      expect(meta, isNotNull);
      expect(meta!.id, 'demo-hpp');
      expect(meta.name, '演示插件');
      expect(meta.version, '1.0.3');
      expect(meta.description, 'HPP 演示源');
    });

    test('适配层脚本随包发布，拼出来的整段没有模块语法', () async {
      final prelude = await HppSandboxAdapter.loadPrelude();
      expect(prelude, contains('var __hppMount'));
      expect(prelude, contains('PluginError'));
      final built = HppSandboxAdapter.build(_hppScript, prelude);
      expect(RegExp(r'^[ \t]*export\s', multiLine: true).hasMatch(built), isFalse);
      expect(built, contains('globalThis.spider = __hppMount(typeof meta'));
    });

    test('适配层自带沙箱缺失的浏览器全局与兜底逻辑', () async {
      // JavascriptCore / QuickJS 没有这些浏览器对象，插件会直接 ReferenceError。
      final prelude = await HppSandboxAdapter.loadPrelude();
      for (final marker in const [
        'var URL =',
        'var URLSearchParams =',
        'var atob =',
        'var btoa =',
        'var setTimeout =',
        // 「全部」页签的空分类兜底
        'function pickId',
        // 嵌套分类拍平
        'function flattenCategories',
      ]) {
        expect(prelude, contains(marker), reason: '缺少 $marker');
      }
    });
  });
}
