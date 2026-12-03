import 'package:duanju_app/js_source/hgx_async_transform.dart';
import 'package:flutter_test/flutter_test.dart';

/// HGhubX 的插件是「同步 fetch」写法：`host.fetch({...})` 直接返回响应对象。
/// 沙箱里 `fetch` 只能是 Promise，所以装载前必须把发请求的函数改成 `async`、
/// 在调用点补 `await`。这些用例锁住改写的边界：改该改的，其它一个字不动。
void main() {
  group('直白写法', () {
    test('host.fetch 所在函数变 async，调用点补 await', () {
      const source = '''
function load(url) {
  const resp = host.fetch({ url: url });
  return resp.text;
}
module.exports = { load };
''';
      final out = HgxAsyncTransform.apply(source);
      expect(out, contains('async function load(url)'));
      expect(out, contains('const resp = await host.fetch('));
    });

    test('没有发请求的函数保持同步', () {
      const source = '''
function pick(list) {
  return list[0];
}
module.exports = { pick };
''';
      expect(HgxAsyncTransform.apply(source), source);
    });

    test('已经是 async 的函数不重复加关键字', () {
      const source = '''
async function load(url) {
  const resp = host.fetch({ url: url });
  return resp.text;
}
''';
      final out = HgxAsyncTransform.apply(source);
      expect(out, isNot(contains('async async function')));
      expect(out, contains('await host.fetch('));
    });
  });

  group('调用链', () {
    test('中转函数也要 async，并把 await 传下去', () {
      const source = '''
function inner(url) {
  return host.fetch({ url: url });
}
function outer(url) {
  return inner(url).text;
}
module.exports = { outer };
''';
      final out = HgxAsyncTransform.apply(source);
      expect(out, contains('async function inner('));
      expect(out, contains('async function outer('));
      expect(out, contains('await inner('));
    });

    test('module.exports 里的方法简写能改写', () {
      const source = r'''
module.exports = {
  home({ page = 1 }) {
    const resp = host.fetch({ url: `/home?p=${page}` });
    return JSON.parse(resp.text);
  },
  pick(list) {
    return list[0];
  },
};
''';
      final out = HgxAsyncTransform.apply(source);
      expect(out, contains('async home('));
      expect(out, contains('await host.fetch('));
      expect(out, contains('pick(list) {'));
      expect(out, isNot(contains('async pick(')));
    });

    test('方法定义不会被误当成调用', () {
      const source = '''
module.exports = {
  home() {
    return 1;
  },
};
''';
      final out = HgxAsyncTransform.apply(source);
      expect(out, isNot(contains('await home(')));
      expect(out, isNot(contains('await module.exports.home(')));
    });
  });

  group('词法细节', () {
    test('字符串与注释里的 host.fetch 不被改写', () {
      const source = '''
function note() {
  // host.fetch({ url: 'x' }) 是同步的，别动注释
  return "host.fetch({ url: 'x' })";
}
''';
      final out = HgxAsyncTransform.apply(source);
      expect(out, contains('// host.fetch'));
      expect(out, contains('"host.fetch('));
      expect(out, isNot(contains('async function note')));
    });

    test('模板字符串里的表达式照样扫描', () {
      const source = '''
function make(n) {
  return `第 \${n} 集`;
}
function load(url) {
  return host.fetch({ url: url });
}
''';
      final out = HgxAsyncTransform.apply(source);
      expect(out, contains('async function load('));
      expect(out, contains(r'第 ${n} 集'));
    });

    test('箭头函数里发请求会报可读的错', () {
      const source = 'const load = (url) => host.fetch({ url: url }).text;\n';
      expect(
        () => HgxAsyncTransform.apply(source),
        throwsA(isA<HgxTransformException>()),
      );
    });

    test('顶层发请求会报可读的错', () {
      const source = 'const resp = host.fetch({ url: "x" });\n';
      expect(
        () => HgxAsyncTransform.apply(source),
        throwsA(isA<HgxTransformException>()),
      );
    });
  });

  group('真实插件的常见写法', () {
    test('try/catch 里发请求：await 补在 try 内，函数变 async', () {
      const source = '''
function probe(origin) {
  try {
    const resp = host.fetch({ url: origin + "/" });
    if (resp.ok) return resp.text;
  } catch (_) { /* ignore */ }
  return "";
}
''';
      final out = HgxAsyncTransform.apply(source);
      expect(out, contains('async function probe('));
      expect(out, contains('const resp = await host.fetch('));
    });

    test('嵌套函数：内层 async，外层补 await', () {
      const source = '''
function outer(url) {
  function inner() {
    return host.fetch({ url: url }).text;
  }
  return inner();
}
''';
      final out = HgxAsyncTransform.apply(source);
      expect(out, contains('async function outer('));
      expect(out, contains('async function inner('));
      expect(out, contains('return await inner()'));
    });

    test('方法之间用 module.exports 互相调用', () {
      const source = '''
module.exports = {
  videos({ cate, page = 1 }) {
    return host.fetch({ url: "/v?cate=" + cate + "&page=" + page }).text;
  },
  category({ cate, page = 1, sort }) {
    if (cate === "original") {
      return module.exports.videos({ cate: "all", page });
    }
    return module.exports.videos({ cate: cate, page });
  },
};
''';
      final out = HgxAsyncTransform.apply(source);
      expect(out, contains('async videos('));
      expect(out, contains('async category('));
      expect(out, contains('return await module.exports.videos('));
    });

    test('对象字面量里的普通字段不会被当成方法', () {
      const source = '''
module.exports = {
  meta: { id: "x", name: "y" },
  home() {
    return host.fetch({ url: "/" });
  },
};
''';
      final out = HgxAsyncTransform.apply(source);
      expect(out, contains('async home('));
      expect(out, contains('id: "x"'));
      expect(out, isNot(contains('async meta')));
    });
  });
}
