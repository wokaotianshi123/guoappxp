package core

import (
	"errors"
	"regexp"
	"strings"
)

// iDuanJu 插件脚本（idj1）到本站模块脚本的适配。
//
// 两边脚本的宿主接口完全不同：
//
//	idj1：export default { home, category, search, detail, play }，函数都是 async，
//	      联网用 await host.http.request({url, headers, body, method})，
//	      返回 {status, body, url}。
//	本站：module.exports = { categories, catalogPage, detail, resolveMedia, search }，
//	      函数必须同步，联网用 host.fetch({url, ...}) 同步返回。
//
// goja 支持 async/await（已在 module_async_probe_test.go 验证：宿主同步返回时，
// Promise 在调用返回前就已 Fulfilled），所以运行时不用改；但 goja 不支持 ES
// module 的 export 语法，编译前必须把 `export default {...}` 改写成
// `module.exports = {...}`。
//
// 这里做两件事：
//  1. 语法改写（export default → module.exports）；
//  2. 注入一个 idj 兼容垫片，把 host.http.request 映射到本站的 host.fetch。

// idjExportDefaultPattern 匹配 `export default <expr>`。
//
// 只处理最常见的 `export default {` 与 `export default {`（带换行）两种写法；
// 插件脚本统一是 `export default {...};` 结尾，不会出现 `export default function`。
var idjExportDefaultPattern = regexp.MustCompile(`(?m)^\s*export\s+default\s+`)

// idjShimSource 是注入到插件脚本前面的兼容垫片。
//
// 它做三件事：
//  1. 让 idj 的 `host.http.request(...)` 走本站的 `host.fetch(...)`；
//  2. 提供 `host.error(code, message)`（idj 用它抛带错误码的异常）；
//  3. 提供 idj 常用但本站没有的 `host.storage` / `host.settings` 空实现，
//     避免脚本一加载就因缺成员报错。
//
// 垫片只补齐 idj 用到的成员，不改变本站原有 host 的行为。
const idjShimSource = `(function(){
	var __idjHost = host;
	var __storage = {};
	if (!__idjHost.http) {
		__idjHost.http = function (options) {
			return __idjRequest(options);
		};
	}
	__idjHost.http.request = function (options) { return __idjRequest(options); };
	function __idjRequest(options) {
		options = options || {};
		var headers = options.headers || {};
		var response = __idjHost.fetch({
			url: options.url,
			method: options.method || 'GET',
			headers: headers,
			body: options.body,
			anyStatus: true,
			followRedirects: options.redirect !== 'manual'
		});
		var body = response && response.body != null ? response.body : '';
		if (typeof body !== 'string') {
			try { body = String(body); } catch (e) { body = ''; }
		}
		return {
			status: response && response.status ? response.status : 0,
			body: body,
			url: options.url,
			headers: (response && response.headers) || {}
		};
	}
	if (!__idjHost.error) {
		__idjHost.error = function (code, message) {
			var failure = new Error(message || code || '插件执行失败');
			failure.code = code || 'E_INTERNAL';
			return failure;
		};
	}
	if (!__idjHost.storage) {
		__idjHost.storage = {
			get: function (key) { return __storage[key]; },
			set: function (key, value) { __storage[key] = value; }
		};
	}
	if (!__idjHost.settings) {
		__idjHost.settings = {};
	}
	if (!__idjHost.log) {
		__idjHost.log = function () {};
	}
})();
`

// idjAdaptedSource 把 idj1 插件脚本改写成能由本站模块运行时加载的形式。
//
// 返回值已是 `module.exports = {...}` 结尾的普通脚本，可直接交给
// parseModule 编译。
func idjAdaptedSource(code []byte) ([]byte, error) {
	text := strings.TrimSpace(string(code))
	text = strings.TrimPrefix(text, "\ufeff")
	if text == "" {
		return nil, errors.New("插件脚本为空")
	}
	if !idjExportDefaultPattern.MatchString(text) {
		// 已经是 module.exports 写法（少数插件直接按本站格式写），原样返回。
		if strings.Contains(text, "module.exports") {
			return []byte(text), nil
		}
		return nil, errors.New("插件脚本缺少 export default，无法识别")
	}
	// export default {...} → module.exports = {...}
	rewritten := idjExportDefaultPattern.ReplaceAllString(text, "module.exports = ")
	// 垫片放在最前面：它要在脚本引用 host.http 之前就把成员补齐。
	var builder strings.Builder
	builder.WriteString(idjShimSource)
	builder.WriteString("\n")
	builder.WriteString(rewritten)
	return []byte(builder.String()), nil
}

// idjExportsDefault 判断脚本是否用的是 idj1 的 export default 写法。
func idjExportsDefault(code []byte) bool {
	return idjExportDefaultPattern.MatchString(string(code))
}
