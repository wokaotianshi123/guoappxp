// HGhubX v1 插件异步改写器（本地服务版 / Worker）。
//
// HGhubX 的宿主是 Rust + QuickJS，`host.fetch` 在 Rust 侧阻塞发起请求，
// 所以插件写成**同步**风格：
//
//     const resp = host.fetch({ url: ... });
//     if (resp.status === 404) ...
//     const has = resp.headers["x-hg-public-json"] === "1";
//
// 沙箱这边 `fetch` 只能是 Promise（`assets/sources/hgx_prelude.js` 里的
// `hostFetch` 是 async）。同步写法直接跑，`resp` 是 Promise，
// `resp.headers` 就是 undefined —— 报错长这样：
//
//     Cannot read properties of undefined (reading 'x-hg-public-json')
//
// App 端在装载前用 Dart 版改写器（lib/js_source/hgx_async_transform.dart）
// 把插件改成 async/await。这份文件是同一套算法在网页端的移植：**逐条对应**
// Dart 版的词法、结构、改写与校验规则，输出必须与 Dart 版一字不差
// （test/hgx_async_transform_js_parity_test.dart 守住）。
//
// 保持 ES5：既能跑在 Worker 里，也能被 Windows 的 JScript 装载做一致性测试。
// 对外只有 `__hgxApplyAsyncTransform(code)`：成功返回改写后的源码，
// 失败抛出带 `.hgxLine` 的 Error。

var __hgxAsyncTransform = (function () {
  // JScript（cscript，用来跑一致性测试）不认识 ES5 的「保留字当键名」写法，
  // 所以键统一加引号；功能完全一样。
  var REGEX_KEYWORDS = {
    'return': 1,
    'typeof': 1,
    'case': 1,
    'in': 1,
    'of': 1,
    'new': 1,
    'delete': 1,
    'instanceof': 1,
    'void': 1,
    'do': 1,
    'else': 1,
    'yield': 1,
    'await': 1
  };

  function isSpace(c) {
    return c === 0x20 || c === 0x09 || c === 0x0a || c === 0x0d || c === 0xa0 || c === 0xfeff;
  }

  function isIdentStart(c) {
    return (c >= 0x41 && c <= 0x5a) || (c >= 0x61 && c <= 0x7a) || c === 0x5f || c === 0x24 || c > 0x7f;
  }

  function isIdentPart(c) {
    return isIdentStart(c) || (c >= 0x30 && c <= 0x39);
  }

  function isDigit(c) {
    return c >= 0x30 && c <= 0x39;
  }

  function isNumberPart(c) {
    return (
      isDigit(c) ||
      c === 0x2e ||
      c === 0x78 ||
      c === 0x58 ||
      (c >= 0x41 && c <= 0x46) ||
      (c >= 0x61 && c <= 0x66)
    );
  }

  function isFlag(c) {
    return c >= 0x61 && c <= 0x7a;
  }

  function makeToken(text, start, end, isIdent) {
    return { text: text, start: start, end: end, isIdent: isIdent };
  }

  function makeFnRange(start, end, name, canAwait, isAsync) {
    return {
      start: start,
      end: end,
      name: name || '',
      canAwait: !!canAwait,
      isAsync: !!isAsync
    };
  }

  function transformError(message, line, symbol) {
    var error = new Error(line > 0 ? line + '|' + symbol + '|' + message : message);
    error.hgxMessage = message;
    error.hgxLine = line || 0;
    error.hgxSymbol = symbol || '';
    return error;
  }

  // ------------------------------------------------------------ 词法

  function regexAllowed(prev) {
    if (!prev) return true;
    if (prev === 'string' || prev === 'regex' || prev === 'number') return false;
    if (isIdentStart(prev.charCodeAt(0))) return REGEX_KEYWORDS[prev] === 1;
    return prev !== ')' && prev !== ']';
  }

  function skipQuoted(src, i, to) {
    var quote = src.charCodeAt(i);
    var j = i + 1;
    while (j < to) {
      var c = src.charCodeAt(j);
      if (c === 0x5c) {
        j += 2;
        continue;
      }
      if (c === quote) return j + 1;
      if (c === 0x0a) return j;
      j++;
    }
    return to;
  }

  function skipRegex(src, i, to) {
    var j = i + 1;
    var inClass = false;
    while (j < to) {
      var c = src.charCodeAt(j);
      if (c === 0x5c) {
        j += 2;
        continue;
      }
      if (c === 0x5b) {
        inClass = true;
        j++;
        continue;
      }
      if (c === 0x5d) {
        inClass = false;
        j++;
        continue;
      }
      if (c === 0x0a) break;
      if (c === 0x2f && !inClass) {
        j++;
        break;
      }
      j++;
    }
    while (j < to && isFlag(src.charCodeAt(j))) j++;
    return j;
  }

  function expressionEnd(src, i, to) {
    var depth = 1;
    var prev = '';
    while (i < to) {
      var c = src.charCodeAt(i);
      if (c === 0x7d) {
        depth--;
        if (depth === 0) return i;
        i++;
        continue;
      }
      if (c === 0x7b) {
        depth++;
        i++;
        continue;
      }
      if (c === 0x27 || c === 0x22) {
        i = skipQuoted(src, i, to);
        prev = 'string';
        continue;
      }
      if (c === 0x60) {
        i = skipTemplate(src, i, to, null);
        prev = 'string';
        continue;
      }
      if (c === 0x2f) {
        if (i + 1 < to && src.charCodeAt(i + 1) === 0x2f) {
          var nl = src.indexOf('\n', i);
          i = nl < 0 || nl >= to ? to : nl + 1;
          continue;
        }
        if (i + 1 < to && src.charCodeAt(i + 1) === 0x2a) {
          var close = src.indexOf('*/', i + 2);
          i = close < 0 ? to : close + 2;
          continue;
        }
        if (regexAllowed(prev)) {
          i = skipRegex(src, i, to);
          prev = 'regex';
          continue;
        }
      }
      if (isIdentStart(c)) {
        var start = i;
        while (i < to && isIdentPart(src.charCodeAt(i))) i++;
        prev = src.slice(start, i);
        continue;
      }
      if (!isSpace(c)) prev = src.charAt(i);
      i++;
    }
    return to;
  }

  function skipTemplate(src, i, to, out) {
    var j = i + 1;
    while (j < to) {
      var c = src.charCodeAt(j);
      if (c === 0x5c) {
        j += 2;
        continue;
      }
      if (c === 0x60) return j + 1;
      if (c === 0x24 && j + 1 < to && src.charCodeAt(j + 1) === 0x7b) {
        var exprStart = j + 2;
        var exprEnd = expressionEnd(src, exprStart, to);
        if (out) scan(src, exprStart, exprEnd, out);
        j = exprEnd + 1;
        continue;
      }
      j++;
    }
    return to;
  }

  function scan(src, from, to, out) {
    var i = from;
    var prev = '';
    while (i < to) {
      var c = src.charCodeAt(i);
      if (isSpace(c)) {
        i++;
        continue;
      }
      if (c === 0x2f) {
        if (i + 1 < to && src.charCodeAt(i + 1) === 0x2f) {
          var nl = src.indexOf('\n', i);
          i = nl < 0 || nl >= to ? to : nl + 1;
          continue;
        }
        if (i + 1 < to && src.charCodeAt(i + 1) === 0x2a) {
          var close = src.indexOf('*/', i + 2);
          i = close < 0 ? to : close + 2;
          continue;
        }
        if (regexAllowed(prev)) {
          i = skipRegex(src, i, to);
          prev = 'regex';
          continue;
        }
        out.push(makeToken('/', i, i + 1, false));
        prev = '/';
        i++;
        continue;
      }
      if (c === 0x27 || c === 0x22) {
        i = skipQuoted(src, i, to);
        prev = 'string';
        continue;
      }
      if (c === 0x60) {
        i = skipTemplate(src, i, to, out);
        prev = 'string';
        continue;
      }
      if (isIdentStart(c)) {
        var start = i;
        while (i < to && isIdentPart(src.charCodeAt(i))) i++;
        var text = src.slice(start, i);
        out.push(makeToken(text, start, i, true));
        prev = text;
        continue;
      }
      if (isDigit(c)) {
        while (i < to && isNumberPart(src.charCodeAt(i))) i++;
        prev = 'number';
        continue;
      }
      out.push(makeToken(src.charAt(i), i, i + 1, false));
      prev = src.charAt(i);
      i++;
    }
  }

  function tokenize(src) {
    var out = [];
    scan(src, 0, src.length, out);
    return out;
  }

  // ------------------------------------------------------------ 结构

  function matchPair(tokens, open, left, right) {
    var depth = 0;
    for (var k = open; k < tokens.length; k++) {
      if (tokens[k].text === left) depth++;
      if (tokens[k].text === right) {
        depth--;
        if (depth === 0) return k;
      }
    }
    return -1;
  }

  function matchBrace(tokens, open) {
    return matchPair(tokens, open, '{', '}');
  }

  function bodyAfterParams(tokens, cursor) {
    while (cursor < tokens.length && tokens[cursor].text !== '(') {
      if (tokens[cursor].text === '{') return null;
      cursor++;
    }
    if (cursor >= tokens.length) return null;
    var close = matchPair(tokens, cursor, '(', ')');
    if (close < 0) return null;
    var bodyStart = close + 1;
    while (bodyStart < tokens.length && tokens[bodyStart].text !== '{') {
      if (tokens[bodyStart].text === ';') return null;
      bodyStart++;
    }
    if (bodyStart >= tokens.length) return null;
    var bodyEnd = matchBrace(tokens, bodyStart);
    if (bodyEnd < 0) return null;
    return { start: bodyStart, end: bodyEnd };
  }

  function arrowExpressionEnd(tokens, from) {
    var depth = 0;
    for (var k = from; k < tokens.length; k++) {
      var text = tokens[k].text;
      if (text === '(' || text === '[' || text === '{') {
        depth++;
        continue;
      }
      if (text === ')' || text === ']' || text === '}') {
        if (depth === 0) return k - 1 < from ? from : k - 1;
        depth--;
        continue;
      }
      if (depth === 0 && (text === ',' || text === ';')) {
        return k - 1 < from ? from : k - 1;
      }
    }
    return tokens.length - 1;
  }

  function collectObjectMethods(tokens) {
    var out = [];
    for (var k = 0; k + 4 < tokens.length; k++) {
      if (
        tokens[k].text !== 'module' ||
        tokens[k + 1].text !== '.' ||
        tokens[k + 2].text !== 'exports' ||
        tokens[k + 3].text !== '=' ||
        tokens[k + 4].text !== '{'
      ) {
        continue;
      }
      var open = k + 4;
      var close = matchBrace(tokens, open);
      if (close < 0) break;
      var cursor = open + 1;
      var depth = 1;
      while (cursor < close && cursor < tokens.length) {
        var token = tokens[cursor];
        if (token.text === '{') {
          depth++;
          cursor++;
          continue;
        }
        if (token.text === '}') {
          depth--;
          cursor++;
          continue;
        }
        if (
          depth === 1 &&
          token.isIdent &&
          cursor + 1 < tokens.length &&
          tokens[cursor + 1].text === '('
        ) {
          var body = bodyAfterParams(tokens, cursor + 1);
          if (body !== null && body.end < close) {
            out.push(
              makeFnRange(
                token.start,
                tokens[body.end].end,
                token.text,
                true,
                cursor > 0 && tokens[cursor - 1].isIdent && tokens[cursor - 1].text === 'async'
              )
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

  function collectFunctions(tokens) {
    var out = [];
    for (var k = 0; k < tokens.length; k++) {
      var token = tokens[k];
      if (token.isIdent && token.text === 'function') {
        var cursor = k + 1;
        var name = '';
        if (cursor < tokens.length && tokens[cursor].isIdent) {
          name = tokens[cursor].text;
          cursor++;
        }
        var body = bodyAfterParams(tokens, cursor);
        if (body === null) continue;
        out.push(
          makeFnRange(
            tokens[k].start,
            tokens[body.end].end,
            name,
            name !== '',
            k > 0 && tokens[k - 1].isIdent && tokens[k - 1].text === 'async'
          )
        );
        continue;
      }
      if (
        !token.isIdent &&
        token.text === '=' &&
        k + 1 < tokens.length &&
        tokens[k + 1].text === '>' &&
        k + 2 < tokens.length
      ) {
        var bodyStart = k + 2;
        if (tokens[bodyStart].text === '{') {
          var end = matchBrace(tokens, bodyStart);
          if (end < 0) continue;
          out.push(makeFnRange(token.start, tokens[end].end, '', false, false));
          continue;
        }
        var exprEnd = arrowExpressionEnd(tokens, bodyStart);
        out.push(makeFnRange(token.start, tokens[exprEnd].end, '', false, false));
        continue;
      }
    }
    var methods = collectObjectMethods(tokens);
    for (var m = 0; m < methods.length; m++) out.push(methods[m]);
    return out;
  }

  /// 位置 [position] 最内层落在哪个函数体里。
  function ownerOf(functions, position) {
    var best = null;
    for (var i = 0; i < functions.length; i++) {
      var fn = functions[i];
      if (position >= fn.start && position < fn.end) {
        if (best === null || fn.end - fn.start < best.end - best.start) best = fn;
      }
    }
    return best;
  }

  /// 读出 tokens[k] 处的调用（`name(`、`obj.name(`、`module.exports.name(`）。
  function readCall(tokens, k) {
    var token = tokens[k];
    if (!token.isIdent || k + 1 >= tokens.length || tokens[k + 1].text !== '(') return null;
    var receiver = '';
    var anchor = k;
    if (k >= 2 && tokens[k - 1].text === '.' && tokens[k - 2].isIdent) {
      receiver = tokens[k - 2].text;
      anchor = k - 2;
      if (
        receiver === 'exports' &&
        k >= 4 &&
        tokens[k - 3].text === '.' &&
        tokens[k - 4].text === 'module'
      ) {
        receiver = 'module.exports';
        anchor = k - 4;
      }
    } else if (k >= 1 && tokens[k - 1].text === '.') {
      return null;
    }
    if (k >= 1 && tokens[k - 1].text === 'function') return null;
    var paramsClose = matchPair(tokens, k + 1, '(', ')');
    if (paramsClose > 0 && paramsClose + 1 < tokens.length && tokens[paramsClose + 1].text === '{') {
      return null;
    }
    var isHostFetch = receiver === 'host' && token.text === 'fetch';
    return { name: token.text, receiver: receiver, isHostFetch: isHostFetch, anchor: anchor };
  }

  /// 找出所有「直接或间接调用 host.fetch」的具名函数／对象方法。
  ///
  /// 用普通对象当集合（JScript 里没有 Object.create(null)），键统一加 `$`
  /// 前缀，插件里的 `constructor` / `__proto__` 之类名字不会撞到原型链上。
  function mapKey(name) {
    return '$' + name;
  }

  function resolveAsync(functions, tokens) {
    var named = {};
    var i;
    for (i = 0; i < functions.length; i++) {
      if (functions[i].name !== '') named[mapKey(functions[i].name)] = functions[i];
    }
    var asyncNames = {};
    var callees = {};
    for (i = 0; i < functions.length; i++) {
      if (functions[i].name === '') continue;
      callees[mapKey(functions[i].name)] = {};
    }
    for (var k = 0; k < tokens.length; k++) {
      var call = readCall(tokens, k);
      if (call === null) continue;
      var owner = ownerOf(functions, tokens[k].start);
      if (owner === null || owner.name === '') continue;
      if (call.receiver === '' || call.receiver === 'module.exports') {
        if (mapKey(call.name) in named) {
          callees[mapKey(owner.name)][mapKey(call.name)] = true;
        }
      }
      if (call.isHostFetch) asyncNames[mapKey(owner.name)] = true;
    }
    var changed = true;
    while (changed) {
      changed = false;
      for (var key in callees) {
        if (asyncNames[key]) continue;
        var uses = callees[key];
        for (var callee in uses) {
          if (asyncNames[callee]) {
            asyncNames[key] = true;
            changed = true;
            break;
          }
        }
      }
    }
    return asyncNames;
  }

  function needsAwait(call, asyncNames) {
    if (call.isHostFetch) return true;
    if (call.receiver !== '' && call.receiver !== 'module.exports') return false;
    return asyncNames[mapKey(call.name)] === true;
  }

  function precededByAwait(tokens, call) {
    var from = call.anchor - 1;
    return from >= 0 && tokens[from].isIdent && tokens[from].text === 'await';
  }

  function collectEdits(tokens, functions, asyncNames) {
    var edits = [];
    var i;
    for (i = 0; i < tokens.length; i++) {
      var call = readCall(tokens, i);
      if (call === null || !needsAwait(call, asyncNames)) continue;
      if (precededByAwait(tokens, call)) continue;
      edits.push({ position: tokens[call.anchor].start, text: 'await ' });
    }
    for (i = 0; i < functions.length; i++) {
      var fn = functions[i];
      if (!fn.canAwait || !asyncNames[mapKey(fn.name)]) continue;
      if (fn.isAsync) continue;
      edits.push({ position: fn.start, text: 'async ' });
    }
    edits.sort(function (a, b) {
      return a.position - b.position;
    });
    var seen = {};
    var out = [];
    for (i = 0; i < edits.length; i++) {
      if (seen['$' + edits[i].position]) continue;
      seen['$' + edits[i].position] = true;
      out.push(edits[i]);
    }
    return out;
  }

  function lineOf(code, position) {
    var line = 1;
    var limit = position < code.length ? position : code.length;
    for (var i = 0; i < limit; i++) {
      if (code.charCodeAt(i) === 0x0a) line++;
    }
    return line;
  }

  /// 每个需要 `await` 的调用点，最内层函数必须是可以 `await` 的异步函数。
  function validate(code, tokens, functions, asyncNames) {
    for (var k = 0; k < tokens.length; k++) {
      var call = readCall(tokens, k);
      if (call === null || !needsAwait(call, asyncNames)) continue;
      if (precededByAwait(tokens, call)) continue;
      var owner = ownerOf(functions, tokens[k].start);
      if (owner === null) {
        throw transformError(
          call.name + '() 写在了顶层作用域，无法补 await',
          lineOf(code, tokens[k].start),
          call.name
        );
      }
      if (!owner.canAwait || !asyncNames[mapKey(owner.name)]) {
        throw transformError(
          call.name +
            '() 位于' +
            (owner.name === '' ? '箭头函数／匿名函数' : '函数 ' + owner.name) +
            '内，但该函数不能被改写为 async',
          lineOf(code, tokens[k].start),
          call.name
        );
      }
    }
  }

  function applyEdits(code, edits) {
    var out = '';
    var cursor = 0;
    for (var i = 0; i < edits.length; i++) {
      var edit = edits[i];
      if (edit.position < cursor || edit.position > code.length) continue;
      out += code.substring(cursor, edit.position);
      out += edit.text;
      cursor = edit.position;
    }
    out += code.substring(cursor);
    return out;
  }

  function apply(code) {
    var tokens = tokenize(code);
    var functions = collectFunctions(tokens);
    var asyncNames = resolveAsync(functions, tokens);
    var edits = collectEdits(tokens, functions, asyncNames);
    validate(code, tokens, functions, asyncNames);
    return applyEdits(code, edits);
  }

  return {
    apply: apply,
    /// 只判断「能不能改」：成功返回 null，失败返回可读原因。
    probe: function (code) {
      try {
        apply(code);
        return null;
      } catch (error) {
        return error && error.hgxMessage
          ? formatError(error)
          : 'HGhubX 插件改写失败：' + (error && error.message ? error.message : String(error));
      }
    },
    formatError: formatError
  };

  function formatError(error) {
    if (!error || !error.hgxMessage) return String(error && error.message ? error.message : error);
    if (error.hgxLine > 0) {
      return (
        'HGhubX 插件改写失败（第 ' +
        error.hgxLine +
        ' 行' +
        (error.hgxSymbol ? ' ' + error.hgxSymbol : '') +
        '）：' +
        error.hgxMessage
      );
    }
    return 'HGhubX 插件改写失败：' + error.hgxMessage;
  }
})();

function __hgxApplyAsyncTransform(code) {
  return __hgxAsyncTransform.apply(code);
}

function __hgxTransformErrorText(error) {
  return __hgxAsyncTransform.formatError(error);
}
