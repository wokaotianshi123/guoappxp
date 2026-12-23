import 'dart:io';

import 'package:duanju_app/py_source/py_source_models.dart';
import 'package:duanju_app/subscription_models.dart';
import 'package:flutter_test/flutter_test.dart';

/// py 源显示名解析：优先脚本里的 `getName()`，读不到才退回文件名。
///
/// 这条链路以前只按文件名推导，导致导入 `hongguoxian.py` 后沙箱里显示
/// 「hongguoxian」而不是脚本自己声明的「红果短剧」。
void main() {
  group('从脚本读显示名', () {
    test('标准 getName 写法', () {
      const script = '''
class Spider:
    def getName(self):
        return "红果短剧"

    def isVideoFormat(self, url):
        return ".mp4" in url
''';
      expect(pyNameFromScript(script), '红果短剧');
    });

    test('带返回类型注解', () {
      const script = '''
class Spider:
    def getName(self) -> str:
        return "注解版"
''';
      expect(pyNameFromScript(script), '注解版');
    });

    test('单引号与同行 return', () {
      expect(
        pyNameFromScript(
          "class Spider:\n    def getName(self):\n        return '单引号'\n",
        ),
        '单引号',
      );
      expect(
        pyNameFromScript('class Spider:\n    def getName(self): return "同行"\n'),
        '同行',
      );
    });

    test('self.name 与裸 name 属性', () {
      expect(
        pyNameFromScript(
          'class Spider:\n    def __init__(self):\n        self.name = "属性名"\n',
        ),
        '属性名',
      );
      expect(
        pyNameFromScript('name = "裸名字"\nclass Spider:\n    pass\n'),
        '裸名字',
      );
    });

    test('meta 字典写法', () {
      expect(
        pyNameFromScript(
          'meta = {"name": "字典名", "id": "x"}\nclass Spider:\n    pass\n',
        ),
        '字典名',
      );
      // 单引号、大写键、跨行字典都得吃得下。
      expect(pyNameFromScript("meta = {'name': '单引号字典'}\n"), '单引号字典');
      expect(pyNameFromScript('META = {"NAME": "大写键"}\n'), '大写键');
      expect(
        pyNameFromScript('meta = {\n    "id": "x",\n    "name": "多行字典",\n}\n'),
        '多行字典',
      );
    });

    test('meta 里取不到有效名字时退回文件名', () {
      // 内嵌转义引号会在第一个引号处截断，剩下的尾巴以反斜杠结尾，不能当名字。
      expect(pyNameFromScript('meta = {"name": "带转义\\"引号"}\n'), '');
      expect(pyNameFromScript('meta = {"id": "x"}\n'), '');
      // 方法优先于 meta，裸 name 优先于 meta。
      expect(
        pyNameFromScript(
          'class Spider:\n    def getName(self):\n        return "方法优先"\n'
          'meta = {"name": "字典名"}\n',
        ),
        '方法优先',
      );
      expect(pyNameFromScript('name = "裸名字"\nmeta = {"name": "字典名"}\n'), '裸名字');
    });

    test('不会误取别的方法的 return', () {
      const script = '''
class Spider:
    def other(self):
        return "错的"
    def getName(self):
        return "对的"
''';
      expect(pyNameFromScript(script), '对的');
    });

    test('不会把普通变量当名字', () {
      const script = '''
class Spider:
    def __init__(self):
        file_name = "误取.py"
''';
      expect(pyNameFromScript(script), '');
    });

    test('返回变量时不硬猜', () {
      expect(
        pyNameFromScript(
          'class Spider:\n    def getName(self):\n        return self._title\n',
        ),
        '',
      );
    });

    test('完全没有名字信息时返回空串', () {
      expect(
        pyNameFromScript(
          'class Spider:\n    def homeContent(self, f=False):\n        return {}\n',
        ),
        '',
      );
    });
  });

  group('文件名兜底', () {
    test('脚本有名字时用脚本的', () {
      final result = pyMetaFromFileName(
        'hongguoxian.py',
        script:
            'class Spider:\n    def getName(self):\n        return "红果短剧"\n',
      );
      expect(result.meta!.name, '红果短剧');
      // 标识仍然来自文件名，保持稳定。
      expect(result.meta!.id, 'hongguoxian');
      expect(result.meta!.fileName, 'hongguoxian.py');
    });

    test('脚本没名字时退回文件名', () {
      final result = pyMetaFromFileName(
        '我的蜘蛛.py',
        script: 'class Spider:\n    pass\n',
      );
      expect(result.meta!.name, '我的蜘蛛');
    });

    test('不给脚本时保持原行为', () {
      final result = pyMetaFromFileName('demo.py');
      expect(result.meta!.name, 'demo');
    });
  });

  group('内置网盘源', () {
    test('随包的 wangpan.py 能解析出显示名与稳定标识', () {
      final script = File('assets/py/wangpan.py').readAsStringSync();
      // 必须是合法的 TVBox py 蜘蛛，否则沙箱加载会直接失败。
      expect(script.contains('class Spider'), isTrue);
      final result = pyMetaFromFileName('wangpan.py', script: script);
      expect(result.meta, isNotNull);
      // 显示名来自脚本自己的 getName()，不是文件名。
      expect(result.meta!.name, '网盘');
      // 标识来自文件名，脚本改名也不会让已有开关/记录失联。
      expect(result.meta!.id, 'wangpan');
      expect(result.meta!.sourceId, 'py:wangpan');
    });

    test('内置源已登记进 pubspec 的 assets', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      // 漏登记的话 `rootBundle.loadString` 运行时会抛异常，内置源等于没打进去。
      expect(pubspec.contains('assets/py/wangpan.py'), isTrue);
    });

    test('脚本的 getName 在聚合模式下返回「网盘」', () {
      final script = File('assets/py/wangpan.py').readAsStringSync();
      // 播种后沙箱按 `getName()` 取名；这条守住「聚合模式」那个分支没被改坏。
      expect(script.contains('return "网盘"'), isTrue);
      // 免登专站模式会拼成「UC+夸克免登」这类名字，分隔符不能丢。
      expect(script.contains('"+".join(sorted(self.mode_pans))'), isTrue);
    });
  });

  group('内置央视源', () {
    test('随包的 cctv.py 能解析出显示名与稳定标识', () {
      final script = File('assets/py/cctv.py').readAsStringSync();
      expect(script.contains('class Spider'), isTrue);
      final result = pyMetaFromFileName('cctv.py', script: script);
      expect(result.meta, isNotNull);
      expect(result.meta!.name, '央视节目');
      expect(result.meta!.id, 'cctv');
      expect(result.meta!.sourceId, 'py:cctv');
    });

    test('内置央视源已登记进 pubspec 的 assets', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      expect(pubspec.contains('assets/py/cctv.py'), isTrue);
    });
  });

  group('脚本版本与更新判断', () {
    test('读取常见版本号写法', () {
      expect(pyVersionFromScript('VERSION = "1.2.3"'), '1.2.3');
      expect(pyVersionFromScript('__version__ = "v2.0.1"'), '2.0.1');
      expect(pyVersionFromScript("meta = {'version': '3.4.0'}"), '3.4.0');
      expect(pyVersionFromScript('app-version = "1.0.0"'), isEmpty);
      expect(pyVersionFromScript('protocol_version = "HTTP/1.1"'), isEmpty);
    });

    test('已解析版本随元信息带出', () {
      final result = pyMetaFromFileName(
        'demo.py',
        script: 'VERSION = "1.0.0"\nclass Spider:\n    pass\n',
      );
      expect(result.meta!.version, '1.0.0');
    });

    test('语义化版本比较', () {
      expect(isNewerVersion('1.2.4', '1.2.3'), isTrue);
      expect(isNewerVersion('1.3.0', '1.2.9'), isTrue);
      expect(isNewerVersion('1.2.3', '1.2.3'), isFalse);
      expect(isNewerVersion('1.2.2', '1.2.3'), isFalse);
      expect(isNewerVersion('1.2.3-beta.2', '1.2.3-beta.1'), isTrue);
      expect(isNewerVersion('未标注', '1.0.0'), isFalse);
    });
  });
}
