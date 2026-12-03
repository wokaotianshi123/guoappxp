/// 把 HGhubX v1 源插件改写成沙箱能跑的异步脚本。
///
/// ## 为什么需要改写
///
/// HGhubX 的宿主是 Rust + QuickJS：`host.fetch` 直接在 Rust 侧阻塞发起请求，
/// 插件因此写成**同步**函数——`const resp = host.fetch({...}); resp.text`。
///
/// 本项目的沙箱没有同步桥：Dart 侧用「轮询 + Promise 兑现」驱动 JS，
/// `fetch()` 只能返回 Promise。同步写法直接搬进来，`resp.status` 全是
/// `undefined`，插件会走进错误分支。
///
/// 所以这里在**求值前**做一次等价改写：
///
/// 1. 找出（直接或间接）调用 `host.fetch` 的函数；
/// 2. 给它们加上 `async`，并在调用点补 `await`；
/// 3. 校验每个 `host.fetch`／异步函数调用都落在能 `await` 的位置。
///
/// 只改「同步/异步」这一件事，插件逻辑一行不动；遇到改不了的结构
/// （比如在箭头函数里调 `host.fetch`）会抛出 [HgxTransformException]，
/// 让用户看到明确原因，而不是一个诡异的 `HTTP undefined`。
///
/// 这个文件是纯 Dart（不依赖 Flutter），可以直接单测。
library;

/// 改写失败：带上具体位置，便于定位插件里的写法。
class HgxTransformException implements Exception {
  HgxTransformException(this.message, {this.line = 0, this.symbol = ''});

  final String message;
  final int line;
  final String symbol;

  @override
  String toString() => line > 0
      ? 'HGhubX 插件改写失败（第 $line 行${symbol.isEmpty ? '' : ' $symbol'}）：$message'
      : 'HGhubX 插件改写失败：$message';
}

/// 词法单元。只保留改写需要的两类：标识符与标点。
class _Token {
  const _Token(this.text, this.start, this.end, this.isIdent);

  final String text;
  final int start;
  final int end;
  final bool isIdent;

  bool get isPunct => !isIdent;
}

/// 一段函数体（含箭头函数与匿名函数表达式），只用来判断「调用点最内层
/// 落在哪个函数里」。
class _FnRange {
  _FnRange(
    this.start,
    this.end, {
    this.name = '',
    this.canAwait = false,
    this.isAsync = false,
  });

  final int start;
  final int end;
  final String name;

  /// 是否可以在这里 `await`（只有被标成 async 的函数声明／对象方法可以）。
  final bool canAwait;

  /// 源码里本来就写着 `async`：只补 `await`，不再重复加关键字。
  final bool isAsync;
}

class HgxAsyncTransform {
  HgxAsyncTransform._();

  /// 对插件源码做异步化改写，返回可直接放进沙箱的源码。
  static String apply(String code) {
    final tokens = _tokenize(code);
    final functions = _collectFunctions(tokens);
    final asyncNames = _resolveAsync(functions, tokens);
    final edits = _collectEdits(tokens, functions, asyncNames);
    _validate(code, tokens, functions, asyncNames);
    return _applyEdits(code, edits);
  }

  /// 只需要判断「这段代码能不能改」，导入时用来提前给出提示。
  static String? probe(String code) {
    try {
      apply(code);
      return null;
    } on HgxTransformException catch (error) {
      return error.toString();
    } catch (error) {
      return 'HGhubX 插件改写失败：$error';
    }
  }

  // ------------------------------------------------------------ 词法

  static List<_Token> _tokenize(String src) {
    final out = <_Token>[];
    _scan(src, 0, src.length, out);
    return out;
  }

  static void _scan(String s, int from, int to, List<_Token> out) {
    var i = from;
    var prev = '';
    while (i < to) {
      final c = s.codeUnitAt(i);
      if (_isSpace(c)) {
        i++;
        continue;
      }
      if (c == 0x2F) {
        // 注释还是正则
        if (i + 1 < to && s.codeUnitAt(i + 1) == 0x2F) {
          final nl = s.indexOf('\n', i);
          i = nl < 0 || nl >= to ? to : nl + 1;
          continue;
        }
        if (i + 1 < to && s.codeUnitAt(i + 1) == 0x2A) {
          final close = s.indexOf('*/', i + 2);
          i = close < 0 ? to : close + 2;
          continue;
        }
        if (_regexAllowed(prev)) {
          i = _skipRegex(s, i, to);
          prev = 'regex';
          continue;
        }
        out.add(_Token('/', i, i + 1, false));
        prev = '/';
        i++;
        continue;
      }
      if (c == 0x27 || c == 0x22) {
        i = _skipQuoted(s, i, to);
        prev = 'string';
        continue;
      }
      if (c == 0x60) {
        i = _skipTemplate(s, i, to, out);
        prev = 'string';
        continue;
      }
      if (_isIdentStart(c)) {
        final start = i;
        while (i < to && _isIdentPart(s.codeUnitAt(i))) {
          i++;
        }
        final text = s.substring(start, i);
        out.add(_Token(text, start, i, true));
        prev = text;
        continue;
      }
      if (_isDigit(c)) {
        while (i < to && _isNumberPart(s.codeUnitAt(i))) {
          i++;
        }
        prev = 'number';
        continue;
      }
      out.add(_Token(s[i], i, i + 1, false));
      prev = s[i];
      i++;
    }
  }

  /// 模板字符串：`` `a${expr}b` ``。`${}` 里是真代码，递归取词法单元，
  /// 这样 `${edgeCall(...)}` 这种写法也能被补上 `await`。
  static int _skipTemplate(String s, int i, int to, List<_Token>? out) {
    var j = i + 1;
    while (j < to) {
      final c = s.codeUnitAt(j);
      if (c == 0x5C) {
        j += 2;
        continue;
      }
      if (c == 0x60) return j + 1;
      if (c == 0x24 && j + 1 < to && s.codeUnitAt(j + 1) == 0x7B) {
        final exprStart = j + 2;
        final exprEnd = _expressionEnd(s, exprStart, to);
        if (out != null) _scan(s, exprStart, exprEnd, out);
        j = exprEnd + 1;
        continue;
      }
      j++;
    }
    return to;
  }

  /// 从 `${` 之后开始，找到配对的 `}`（跳过字符串、模板、正则、注释）。
  static int _expressionEnd(String s, int i, int to) {
    var depth = 1;
    var prev = '';
    while (i < to) {
      final c = s.codeUnitAt(i);
      if (c == 0x7D) {
        depth--;
        if (depth == 0) return i;
        i++;
        continue;
      }
      if (c == 0x7B) {
        depth++;
        i++;
        continue;
      }
      if (c == 0x27 || c == 0x22) {
        i = _skipQuoted(s, i, to);
        prev = 'string';
        continue;
      }
      if (c == 0x60) {
        i = _skipTemplate(s, i, to, null);
        prev = 'string';
        continue;
      }
      if (c == 0x2F) {
        if (i + 1 < to && s.codeUnitAt(i + 1) == 0x2F) {
          final nl = s.indexOf('\n', i);
          i = nl < 0 || nl >= to ? to : nl + 1;
          continue;
        }
        if (i + 1 < to && s.codeUnitAt(i + 1) == 0x2A) {
          final close = s.indexOf('*/', i + 2);
          i = close < 0 ? to : close + 2;
          continue;
        }
        if (_regexAllowed(prev)) {
          i = _skipRegex(s, i, to);
          prev = 'regex';
          continue;
        }
      }
      if (_isIdentStart(c)) {
        final start = i;
        while (i < to && _isIdentPart(s.codeUnitAt(i))) {
          i++;
        }
        prev = s.substring(start, i);
        continue;
      }
      if (!_isSpace(c)) prev = s[i];
      i++;
    }
    return to;
  }

  static int _skipQuoted(String s, int i, int to) {
    final quote = s.codeUnitAt(i);
    var j = i + 1;
    while (j < to) {
      final c = s.codeUnitAt(j);
      if (c == 0x5C) {
        j += 2;
        continue;
      }
      if (c == quote) return j + 1;
      if (c == 0x0A) return j;
      j++;
    }
    return to;
  }

  static int _skipRegex(String s, int i, int to) {
    var j = i + 1;
    var inClass = false;
    while (j < to) {
      final c = s.codeUnitAt(j);
      if (c == 0x5C) {
        j += 2;
        continue;
      }
      if (c == 0x5B) {
        inClass = true;
        j++;
        continue;
      }
      if (c == 0x5D) {
        inClass = false;
        j++;
        continue;
      }
      if (c == 0x0A) break;
      if (c == 0x2F && !inClass) {
        j++;
        break;
      }
      j++;
    }
    while (j < to && _isFlag(s.codeUnitAt(j))) {
      j++;
    }
    return j;
  }

  /// `/` 是除号还是正则开头：看上一个是运算符／开括号就是正则。
  static bool _regexAllowed(String prev) {
    if (prev.isEmpty) return true;
    if (prev == 'string' || prev == 'regex' || prev == 'number') return false;
    if (_isIdentStart(prev.codeUnitAt(0))) {
      return const {
        'return',
        'typeof',
        'case',
        'in',
        'of',
        'new',
        'delete',
        'instanceof',
        'void',
        'do',
        'else',
        'yield',
        'await',
      }.contains(prev);
    }
    return prev != ')' && prev != ']';
  }

  static bool _isSpace(int c) =>
      c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0xA0 || c == 0xFEFF;

  static bool _isIdentStart(int c) =>
      (c >= 0x41 && c <= 0x5A) ||
      (c >= 0x61 && c <= 0x7A) ||
      c == 0x5F ||
      c == 0x24 ||
      c > 0x7F;

  static bool _isIdentPart(int c) => _isIdentStart(c) || (c >= 0x30 && c <= 0x39);

  static bool _isDigit(int c) => c >= 0x30 && c <= 0x39;

  static bool _isNumberPart(int c) =>
      _isDigit(c) ||
      c == 0x2E ||
      c == 0x78 ||
      c == 0x58 ||
      (c >= 0x41 && c <= 0x46) ||
      (c >= 0x61 && c <= 0x66);

  static bool _isFlag(int c) => c >= 0x61 && c <= 0x7A;

  // ------------------------------------------------------------ 结构

  /// 收集所有「函数体」范围：
  /// - 具名函数声明 `function name(...) {}`：可以被改写成 async；
  /// - `module.exports = { name(...) {} }` 里的对象方法：同上；
  /// - 匿名函数表达式与箭头函数：只能用来判断调用点归属，不能改写。
  static List<_FnRange> _collectFunctions(List<_Token> tokens) {
    final out = <_FnRange>[];
    for (var k = 0; k < tokens.length; k++) {
      final token = tokens[k];
      if (token.isIdent && token.text == 'function') {
        var cursor = k + 1;
        var name = '';
        if (cursor < tokens.length && tokens[cursor].isIdent) {
          name = tokens[cursor].text;
          cursor++;
        }
        final body = _bodyAfterParams(tokens, cursor);
        if (body == null) continue;
        out.add(
          _FnRange(
            tokens[k].start,
            tokens[body.end].end,
            name: name,
            canAwait: name.isNotEmpty,
            isAsync: k > 0 &&
                tokens[k - 1].isIdent &&
                tokens[k - 1].text == 'async',
          ),
        );
        continue;
      }
      if (token.isPunct && token.text == '=' &&
          k + 1 < tokens.length && tokens[k + 1].text == '>' &&
          k + 2 < tokens.length) {
        final bodyStart = k + 2;
        if (tokens[bodyStart].text == '{') {
          final end = _matchBrace(tokens, bodyStart);
          if (end < 0) continue;
          out.add(_FnRange(token.start, tokens[end].end));
          continue;
        }
        final end = _arrowExpressionEnd(tokens, bodyStart);
        out.add(_FnRange(token.start, tokens[end].end));
        continue;
      }
    }
    out.addAll(_collectObjectMethods(tokens));
    return out;
  }

  /// `module.exports = { ... }` 里的一层方法是 HGhubX 的导出面。
  static List<_FnRange> _collectObjectMethods(List<_Token> tokens) {
    final out = <_FnRange>[];
    for (var k = 0; k + 4 < tokens.length; k++) {
      if (tokens[k].text != 'module' ||
          tokens[k + 1].text != '.' ||
          tokens[k + 2].text != 'exports' ||
          tokens[k + 3].text != '=' ||
          tokens[k + 4].text != '{') {
        continue;
      }
      final open = k + 4;
      final close = _matchBrace(tokens, open);
      if (close < 0) break;
      var cursor = open + 1;
      var depth = 1;
      while (cursor < close && cursor < tokens.length) {
        final token = tokens[cursor];
        if (token.text == '{') {
          depth++;
          cursor++;
          continue;
        }
        if (token.text == '}') {
          depth--;
          cursor++;
          continue;
        }
        if (depth == 1 &&
            token.isIdent &&
            cursor + 1 < tokens.length &&
            tokens[cursor + 1].text == '(') {
          final body = _bodyAfterParams(tokens, cursor + 1);
          if (body != null && body.end < close) {
            out.add(
              _FnRange(
                token.start,
                tokens[body.end].end,
                name: token.text,
                canAwait: true,
                isAsync: cursor > 0 &&
                    tokens[cursor - 1].isIdent &&
                    tokens[cursor - 1].text == 'async',
              ),
            );
            cursor = body.end + 1;
            continue;
          }
        }
        cursor++;
      }
      k = close;
    }
    return out;
  }

  static _Body? _bodyAfterParams(List<_Token> tokens, int cursor) {
    while (cursor < tokens.length && tokens[cursor].text != '(') {
      // 参数列表前可能有空白或泛型之类，跳过即可。
      if (tokens[cursor].text == '{') return null;
      cursor++;
    }
    if (cursor >= tokens.length) return null;
    final close = _matchPair(tokens, cursor, '(', ')');
    if (close < 0) return null;
    var bodyStart = close + 1;
    while (bodyStart < tokens.length && tokens[bodyStart].text != '{') {
      if (tokens[bodyStart].text == ';') return null;
      bodyStart++;
    }
    if (bodyStart >= tokens.length) return null;
    final bodyEnd = _matchBrace(tokens, bodyStart);
    if (bodyEnd < 0) return null;
    return _Body(bodyStart, bodyEnd);
  }

  static int _matchBrace(List<_Token> tokens, int open) => _matchPair(tokens, open, '{', '}');

  static int _matchPair(List<_Token> tokens, int open, String left, String right) {
    var depth = 0;
    for (var k = open; k < tokens.length; k++) {
      if (tokens[k].text == left) depth++;
      if (tokens[k].text == right) {
        depth--;
        if (depth == 0) return k;
      }
    }
    return -1;
  }

  /// 省略块的箭头函数：`(a) => a + b`，范围到同层的 `,` `)` `;` `]` `}`。
  static int _arrowExpressionEnd(List<_Token> tokens, int from) {
    var depth = 0;
    for (var k = from; k < tokens.length; k++) {
      final text = tokens[k].text;
      if (text == '(' || text == '[' || text == '{') {
        depth++;
        continue;
      }
      if (text == ')' || text == ']' || text == '}') {
        if (depth == 0) return k - 1 < from ? from : k - 1;
        depth--;
        continue;
      }
      if (depth == 0 && (text == ',' || text == ';')) {
        return k - 1 < from ? from : k - 1;
      }
    }
    return tokens.length - 1;
  }

  /// 找出所有「直接或间接调用 host.fetch」的具名函数／对象方法。
  static Set<String> _resolveAsync(List<_FnRange> functions, List<_Token> tokens) {
    final named = <String, _FnRange>{};
    for (final fn in functions) {
      if (fn.name.isNotEmpty) named[fn.name] = fn;
    }
    final async = <String>{};

    // 每个函数体内出现的调用（只关心能被改写的名字）。
    final callees = <String, Set<String>>{};
    for (final fn in functions) {
      if (fn.name.isEmpty) continue;
      callees[fn.name] = <String>{};
    }
    for (var k = 0; k < tokens.length; k++) {
      final call = _readCall(tokens, k);
      if (call == null) continue;
      final owner = _owner(functions, tokens[k].start);
      if (owner == null || owner.name.isEmpty) continue;
      if (call.receiver.isEmpty || call.receiver == 'module.exports') {
        if (named.containsKey(call.name)) {
          callees[owner.name]!.add(call.name);
        }
      }
      if (call.isHostFetch) async.add(owner.name);
    }

    var changed = true;
    while (changed) {
      changed = false;
      for (final entry in callees.entries) {
        if (async.contains(entry.key)) continue;
        if (entry.value.any(async.contains)) {
          async.add(entry.key);
          changed = true;
        }
      }
    }
    return async;
  }

  /// 读出 tokens[k] 处的调用（`name(`、`obj.name(`、`module.exports.name(`）。
  ///
  /// [anchor] 是 `await ` 要插到的位置：就近插到接收者前面，
  /// `host.fetch(...)` → `await host.fetch(...)`，
  /// `module.exports.home(...)` → `await module.exports.home(...)`。
  static _Call? _readCall(List<_Token> tokens, int k) {
    final token = tokens[k];
    if (!token.isIdent || k + 1 >= tokens.length || tokens[k + 1].text != '(') {
      return null;
    }
    var receiver = '';
    var anchor = k;
    if (k >= 2 && tokens[k - 1].text == '.' && tokens[k - 2].isIdent) {
      receiver = tokens[k - 2].text;
      anchor = k - 2;
      if (receiver == 'exports' &&
          k >= 4 &&
          tokens[k - 3].text == '.' &&
          tokens[k - 4].text == 'module') {
        receiver = 'module.exports';
        anchor = k - 4;
      }
    } else if (k >= 1 && tokens[k - 1].text == '.') {
      // `obj?.name(` / `)(` 之类，动词不是我们要改的标识符。
      return null;
    }
    if (k >= 1 && tokens[k - 1].text == 'function') return null;
    // `name(...) {` 是函数／方法**定义**，不是调用：`async` 由另一条规则插入。
    final paramsClose = _matchPair(tokens, k + 1, '(', ')');
    if (paramsClose > 0 &&
        paramsClose + 1 < tokens.length &&
        tokens[paramsClose + 1].text == '{') {
      return null;
    }
    final isHostFetch = receiver == 'host' && token.text == 'fetch';
    return _Call(token.text, receiver, isHostFetch, anchor);
  }

  /// 位置 [position] 最内层落在哪个函数体里。
  static _FnRange? _owner(List<_FnRange> functions, int position) {
    _FnRange? best;
    for (final fn in functions) {
      if (position >= fn.start && position < fn.end) {
        if (best == null || fn.end - fn.start < best.end - best.start) best = fn;
      }
    }
    return best;
  }

  // ------------------------------------------------------------ 补 await / async

  static bool _needsAwait(_Call call, Set<String> asyncNames) =>
      call.isHostFetch ||
      ((call.receiver.isEmpty || call.receiver == 'module.exports') &&
          asyncNames.contains(call.name));

  static List<_Edit> _collectEdits(
    List<_Token> tokens,
    List<_FnRange> functions,
    Set<String> asyncNames,
  ) {
    final edits = <_Edit>[];
    for (var k = 0; k < tokens.length; k++) {
      final call = _readCall(tokens, k);
      if (call == null || !_needsAwait(call, asyncNames)) continue;
      if (_precededByAwait(tokens, call)) continue;
      edits.add(_Edit(tokens[call.anchor].start, 'await '));
    }
    for (final fn in functions) {
      if (!fn.canAwait || !asyncNames.contains(fn.name)) continue;
      if (fn.isAsync) continue;
      edits.add(_Edit(fn.start, 'async '));
    }
    edits.sort((a, b) => a.position.compareTo(b.position));
    final seen = <int>{};
    return [
      for (final edit in edits)
        if (seen.add(edit.position)) edit,
    ];
  }

  static bool _precededByAwait(List<_Token> tokens, _Call call) {
    final from = call.anchor - 1;
    return from >= 0 && tokens[from].isIdent && tokens[from].text == 'await';
  }

  /// 每个需要 `await` 的调用点，最内层函数必须是可以 `await` 的异步函数。
  ///
  /// 插件把 `host.fetch` 写进箭头函数时，这里会抛错：箭头函数没法安全地
  /// 改写成 async（会被 `map` / `sort` 当同步回调用），与其运行时给出
  /// `HTTP undefined`，不如现在说清楚。
  static void _validate(
    String code,
    List<_Token> tokens,
    List<_FnRange> functions,
    Set<String> asyncNames,
  ) {
    for (var k = 0; k < tokens.length; k++) {
      final call = _readCall(tokens, k);
      if (call == null || !_needsAwait(call, asyncNames)) continue;
      if (_precededByAwait(tokens, call)) continue;
      final owner = _owner(functions, tokens[k].start);
      if (owner == null) {
        throw HgxTransformException(
          '${call.name}() 写在了顶层作用域，无法补 await',
          line: _lineOf(code, tokens[k].start),
          symbol: call.name,
        );
      }
      if (!owner.canAwait || !asyncNames.contains(owner.name)) {
        throw HgxTransformException(
          '${call.name}() 位于${owner.name.isEmpty ? '箭头函数／匿名函数' : '函数 ${owner.name}'}'
          '内，但该函数不能被改写为 async',
          line: _lineOf(code, tokens[k].start),
          symbol: call.name,
        );
      }
    }
  }

  static int _lineOf(String code, int position) {
    var line = 1;
    final limit = position < code.length ? position : code.length;
    for (var i = 0; i < limit; i++) {
      if (code.codeUnitAt(i) == 0x0A) line++;
    }
    return line;
  }

  /// 按位置从前往后拼回去：编辑点都在原始字符串上，插字符串不会互相影响。
  static String _applyEdits(String code, List<_Edit> edits) {
    final buffer = StringBuffer();
    var cursor = 0;
    for (final edit in edits) {
      if (edit.position < cursor || edit.position > code.length) continue;
      buffer.write(code.substring(cursor, edit.position));
      buffer.write(edit.text);
      cursor = edit.position;
    }
    buffer.write(code.substring(cursor));
    return buffer.toString();
  }
}

class _Body {
  const _Body(this.start, this.end);

  /// `{` 的下标与配对 `}` 的下标。
  final int start;
  final int end;
}

class _Call {
  const _Call(this.name, this.receiver, this.isHostFetch, this.anchor);

  final String name;
  final String receiver;
  final bool isHostFetch;

  /// `await ` 的插入位置（对应 token 下标）。
  final int anchor;
}

class _Edit {
  const _Edit(this.position, this.text);

  final int position;
  final String text;
}
