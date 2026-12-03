package core

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
)

// iDuanJu 插件的函数名到本站模块接口的映射。
//
// idj1 用 home / category / search / detail / play，返回结构与本站的
// categories / catalogPage / search / detail / resolveMedia 都不同，
// 需要在 JS 侧包一层转换。
//
// 转换脚本被追加到适配后的插件脚本末尾：它读取插件导出的 idj 函数，
// 再导出本站要求的同步接口。所有 await 都在 goja 里同步完成（见
// module_async_probe_test.go 的验证），所以外层仍可保持同步。

// idjBridgeMarker 用于判断安装包里是不是当前版本的桥接；旧包加载时自动升级。
const idjBridgeMarker = "idj-bridge-2"

const idjBridgeSource = `
/* idj-bridge-2 */
(function(){
	var __idj = module.exports || {};
	// 已经是本站模块格式（导出 categories/catalogPage 等）的包不要覆盖：
	// 少数旧安装包被标了 idjType，但实际按本站接口写。
	if (typeof __idj.home !== 'function' && typeof __idj.category !== 'function' &&
		typeof __idj.search !== 'function' && typeof __idj.detail !== 'function' &&
		typeof __idj.play !== 'function') {
		return;
	}
	function __has(name) { return typeof __idj[name] === 'function'; }
	function __text(value) {
		return value == null ? '' : String(value);
	}
	// iDuanJu 插件的 CENC 流用十六进制给密钥，本站模块接口收 Base64。
	function __hexBytes(hex) {
		var out = [];
		for (var i = 0; i + 1 < hex.length; i += 2) out.push(parseInt(hex.substr(i, 2), 16));
		return out;
	}
	function __base64Bytes(bytes) {
		var table = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
		var out = '';
		for (var i = 0; i < bytes.length; i += 3) {
			var b0 = bytes[i] || 0;
			var b1 = bytes[i + 1];
			var b2 = bytes[i + 2];
			out += table[b0 >> 2];
			out += table[((b0 & 3) << 4) | ((b1 === undefined ? 0 : b1) >> 4)];
			out += b1 === undefined ? '=' : table[((b1 & 15) << 2) | ((b2 === undefined ? 0 : b2) >> 6)];
			out += b2 === undefined ? '=' : table[b2 & 63];
		}
		return out;
	}
	// 本模块的站源标识。本站约定 Drama.id / Chapter.id 都带「模块ID:」前缀，
	// Drama.source / Chapter.source 必须是模块 ID 本身——详情页用 drama.source
	// 判断当前用户有没有这个源的权限，留空会被判成「当前用户无权访问」。
	var __source = host.source;
	function __dramaId(sourceId) { return host.dramaId(sourceId); }
	function __chapterId(sourceId, key) { return host.chapterId(sourceId, key); }
	function __item(raw) {
		raw = raw || {};
		var sourceId = __text(raw.id);
		return {
			id: __dramaId(sourceId),
			source: __source,
			sourceId: sourceId,
			title: __text(raw.title || raw.name),
			cover: __text(raw.cover || raw.pic),
			desc: __text(raw.desc || raw.description),
			badge: __text(raw.remarks),
			episodes: Number(raw.total || raw.episodes || 0) || undefined
		};
	}
	var __routes = {};
	var __bridge = {
		categories: async function () {
			var home = __has('home') ? (await __idj.home({})) || {} : {};
			var categories = [];
			var seen = {};
			var list = home.categories || [];
			for (var i = 0; i < list.length; i++) {
				var category = list[i] || {};
				var id = __text(category.id);
				var name = __text(category.name);
				if (!id || !name || seen[id]) continue;
				seen[id] = true;
				categories.push({ id: id, name: name });
			}
			return categories;
		},
		catalogPage: async function (page, category) {
			if (!__has('category') && !__has('home')) {
				return { items: [], hasMore: false };
			}
			var wanted = __text(category);
			// 应用会自动插一条「全部」（分类 id 为空），iDuanJu 插件没有这个分类，
			// 直接传空 id 会被判「未知列表」。第一页用首页 items 兜底，之后退回
			// 插件的第一个分类，保证「全部」不会是一片错误。
			if (!wanted && __has('home')) {
				var home = (await __idj.home({})) || {};
				if ((Number(page) || 1) <= 1) {
					var homeItems = home.items || [];
					var homeRows = [];
					for (var h = 0; h < homeItems.length; h++) {
						var homeDrama = __item(homeItems[h]);
						if (homeDrama.id) homeRows.push(homeDrama);
					}
					if (homeRows.length) {
						return { items: homeRows, hasMore: false };
					}
				}
				var homeCategories = home.categories || [];
				wanted = homeCategories.length ? __text(homeCategories[0].id) : '';
			}
			if (!wanted || !__has('category')) {
				return { items: [], hasMore: false };
			}
			var result = (await __idj.category({ id: wanted, page: Number(page) || 1, filters: {} })) || {};
			var items = [];
			var raw = result.items || [];
			for (var i = 0; i < raw.length; i++) {
				var drama = __item(raw[i]);
				if (!drama.id) continue;
				items.push(drama);
			}
			return { items: items, hasMore: result.hasMore === true };
		},
		search: async function (page, query) {
			if (!__has('search')) {
				return { items: [], hasMore: false };
			}
			var result = (await __idj.search({ keyword: __text(query), page: Number(page) || 1 })) || {};
			var items = [];
			var raw = result.items || [];
			for (var i = 0; i < raw.length; i++) {
				var drama = __item(raw[i]);
				if (!drama.id) continue;
				items.push(drama);
			}
			return { items: items, hasMore: result.hasMore === true };
		},
		suggestions: async function (query) {
			if (!__has('suggestions')) {
				return [];
			}
			var result = (await __idj.suggestions({ keyword: __text(query), limit: 10 })) || {};
			var rows = result.items || [];
			var names = [];
			for (var i = 0; i < rows.length; i++) {
				var title = __text(rows[i] && (rows[i].title || rows[i].name));
				if (title) names.push(title);
			}
			return names;
		},
		detail: async function (sourceId) {
			if (!__has('detail')) {
				throw new Error('插件没有提供详情');
			}
			var result = (await __idj.detail({ id: __text(sourceId) })) || {};
			var lines = result.lines || [];
			var chapters = [];
			var index = 0;
			for (var i = 0; i < lines.length; i++) {
				var line = lines[i] || {};
				var lineName = __text(line.name);
				var episodes = line.episodes || [];
				for (var j = 0; j < episodes.length; j++) {
					var episode = episodes[j] || {};
					index++;
					var episodeId = __text(episode.id);
					// AI 子源按集号取流；个别剧集插件不给 id 或给 0，用线路内序号兜底。
					if (episodeId === '' || episodeId === '0') episodeId = String(j + 1);
					var route = { line: lineName, episodeId: episodeId, seriesId: __text(sourceId) };
					var key = lineName + '\u0001' + episodeId;
					__routes[key] = route;
					var episodeName = __text(episode.name) || ('第 ' + index + ' 集');
					chapters.push({
						id: __chapterId(__text(sourceId), String(index)),
						source: __source,
						title: lineName && lines.length > 1 ? lineName + ' · ' + episodeName : episodeName,
						videoUrl: 'idj:' + encodeURIComponent(JSON.stringify(route)),
						currentEpisode: index
					});
				}
			}
			return {
				drama: {
					id: __dramaId(__text(sourceId)),
					source: __source,
					sourceId: __text(sourceId),
					title: __text(result.title) || __text(sourceId),
					cover: __text(result.cover),
					desc: __text(result.desc),
					category: __text(result.category)
				},
				chapters: chapters
			};
		},
		resolveMedia: async function (task) {
			if (!__has('play')) {
				throw new Error('插件没有提供播放');
			}
			var videoUrl = task && task.chapter ? __text(task.chapter.videoUrl) : '';
			if (videoUrl.indexOf('idj:') !== 0) {
				throw new Error('该集缺少播放标识');
			}
			var raw = decodeURIComponent(videoUrl.substring(4));
			// 线路信息直接随分集地址走，模块实例被回收重建后也不会丢。
			var route = null;
			if (raw.charAt(0) === '{') {
				try {
					route = JSON.parse(raw);
				} catch (error) {
					route = null;
				}
			}
			if (!route) route = __routes[raw] || { line: '', episodeId: '', seriesId: '' };
			// idj 的 play 签名是 {line, episodeId, id}，其中 id 是**剧集 id**；
			// 之前把 episodeId 当 id 传，插件按剧 id 查不到就报「短视频不存在」。
			var result = (await __idj.play({ line: route.line, episodeId: route.episodeId, id: route.seriesId || route.episodeId })) || {};
			var streams = result.streams || [];
			var mapped = [], seen = {};
			for (var i = 0; i < streams.length; i++) {
				var stream = streams[i] || {};
				var address = __text(stream.url);
				if (!address || seen[address]) continue;
				seen[address] = 1;
				var headers = stream.headers || {};
				var referer = '', userAgent = '', cookie = '';
				for (var name in headers) {
					var lower = String(name).toLowerCase();
					if (lower === 'referer') referer = __text(headers[name]);
					else if (lower === 'user-agent') userAgent = __text(headers[name]);
					else if (lower === 'cookie') cookie = __text(headers[name]);
				}
				// 红果的流是 CENC AES-CTR 的 mp4，key 是十六进制内容密钥。
				// 丢掉它就会「能取到地址但放不出来」，恢复流程再反复取流。
				var rawKey = __text(stream.key || (stream.proxy && stream.proxy.drm && stream.proxy.drm.key) || '');
				var cencKey = /^[0-9a-fA-F]{32}$/.test(rawKey) ? __base64Bytes(__hexBytes(rawKey)) : '';
				var quality = Number(stream.height) || parseInt(String(stream.name || ''), 10) || 0;
				var format = __text(stream.format) || (/\.m3u8/i.test(address) ? 'hls' : 'mp4');
				var item = {
					url: address, referer: referer, quality: quality, cencKey: cencKey,
					credentials: { referer: referer, userAgent: userAgent, cookie: cookie }
				};
				if (format === 'hls') {
					if (stream.hlsManifest) item.playlist = __text(stream.hlsManifest);
					else if (stream.hls && stream.hls.manifest) item.playlist = __text(stream.hls.manifest);
					// HLS 的 AES-128 密钥：插件通常用 hls.keys 给出 Base64。
					var keys = stream.hls && stream.hls.keys;
					if (keys && typeof keys === 'object') {
						for (var name in keys) {
							var value = __text(keys[name]);
							if (/^[A-Za-z0-9+/=]{16,}$/.test(value)) { item.hlsKey = value; break; }
						}
					}
				}
				mapped.push(item);
			}
			if (!mapped.length) {
				throw new Error('插件没有返回播放地址');
			}
			mapped.sort(function (a, b) { return (b.quality || 0) - (a.quality || 0); });
			var first = mapped[0];
			var variants = mapped.slice(1);
			return {
				url: first.url, referer: first.referer, quality: first.quality,
				cencKey: first.cencKey, credentials: first.credentials, variants: variants
			};
		}
	};
	// iDuanJu 插件把账号能力做成导出的函数（authQrStart / authQrPoll /
	// accountProfile / accountLogout），宿主负责调用并把结果交给界面。
	function __idjAccount(command, payload) {
		var name = __text(command);
		if (name === 'profile') name = 'accountProfile';
		else if (name === 'logout') name = 'accountLogout';
		else if (name === 'qrStart') name = 'authQrStart';
		else if (name === 'qrPoll') name = 'authQrPoll';
		else if (name === 'history') name = 'accountHistory';
		else if (name === 'reportProgress') name = 'accountReportProgress';
		else if (name === 'favorites') name = 'accountFavorites';
		else if (name === 'setFavorite') name = 'accountSetFavorite';
		if (!__has(name)) throw new Error('插件没有账号能力：' + name);
		return __idj[name](payload || {});
	}
	__bridge.account = async function (command, payload) { return __idjAccount(command, payload); };
	module.exports = __bridge;
})();
`

// idjProviderScript 返回完整的、可直接交给 parseModule 的脚本：
// 适配后的插件源码 + 名称映射桥。
func idjProviderScript(code []byte) ([]byte, error) {
	adapted, err := idjAdaptedSource(code)
	if err != nil {
		return nil, err
	}
	var builder strings.Builder
	builder.Write(adapted)
	builder.WriteString("\n")
	builder.WriteString(idjBridgeSource)
	return []byte(builder.String()), nil
}

// idjIsProvider 判断某个已安装模块是否来自 iDuanJu 插件。
// 依据是清单里的 idjType 字段（由 idjModuleManifest 写入）。
func idjIsProvider(manifest ModuleManifest) bool {
	return strings.TrimSpace(manifest.IDJType) != ""
}

// idjManifest 反序列化出原始 idj 清单字段（type 等）。
func idjManifestFromRaw(raw []byte) (map[string]any, error) {
	var decoded map[string]any
	if err := json.Unmarshal(raw, &decoded); err != nil {
		return nil, errors.New("插件清单无法解析")
	}
	return decoded, nil
}

// idjModuleDescription 生成带类型标注的简介。
func idjModuleDescription(idj map[string]any, fallback string) string {
	label := idjTypeLabel(idjManifestField(idj, "type"))
	desc := strings.TrimSpace(fallback)
	switch {
	case label == "":
		return desc
	case desc == "":
		return "iDuanJu 插件（" + label + "）"
	default:
		return desc + "（" + label + "）"
	}
}

// idjUnsupported 判断该类型插件本站是否支持。
// 漫画 / 音乐 / 直播插件暂不支持：本站没有对应的阅读器与播放管线，
// 强行装成视频源只会得到空详情（QQ 音乐那条「站源暂未返回剧集」）。
func idjUnsupported(idjType string) error {
	if reason := idjUnsupportedReason(idjType); reason != "" {
		return errors.New(reason)
	}
	return nil
}

// idjCheckContext 保证转换过程能响应取消。
func idjCheckContext(ctx context.Context) error {
	select {
	case <-ctx.Done():
		return fmt.Errorf("插件下载已取消")
	default:
		return nil
	}
}
