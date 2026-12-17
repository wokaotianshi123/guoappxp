// A123TV 站源模块（w4 模板）
// 从 guoappxp 的 a123.go 移植：卡片 /v/{slug}.html，播放页内嵌 var pp.la 多线路。
// 运行环境是 goja：所有导出函数同步，访问网络只能走 host.*，域名需在 manifest.hosts。

const BASE = "https://a123tv.com";
const UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";

// 站点主分类（与 a123.go 的 a123Categories 一致；应用会自动在最前面加「全部」）
const CATEGORIES = [
  { id: "10", name: "电影" },
  { id: "11", name: "连续剧" },
  { id: "12", name: "综艺" },
  { id: "13", name: "动漫" },
  { id: "15", name: "福利" },
];

// ---------------- 通用工具 ----------------

function trim(value) {
  return String(value == null ? "" : value).replace(/\s+/g, " ").trim();
}

function nodeText(node) {
  if (!node) return "";
  var out = node.text || "";
  var children = node.children || [];
  for (var i = 0; i < children.length; i++) out += nodeText(children[i]);
  return out;
}

function attr(node, name) {
  if (!node || !node.attrs) return "";
  return node.attrs[name] || "";
}

function hasClass(node, name) {
  var value = attr(node, "class");
  if (!value) return false;
  var parts = value.split(/\s+/);
  for (var i = 0; i < parts.length; i++) {
    if (parts[i] === name) return true;
  }
  return false;
}

function findAll(root, test) {
  var found = [];
  if (!root) return found;
  var stack = [root];
  while (stack.length > 0) {
    var node = stack.pop();
    if (node.tag && test(node)) found.push(node);
    var children = node.children || [];
    for (var i = children.length - 1; i >= 0; i--) stack.push(children[i]);
  }
  return found;
}

function first(root, test) {
  var all = findAll(root, test);
  return all.length > 0 ? all[0] : null;
}

function byClass(node, name) {
  return first(node, function (item) { return hasClass(item, name); });
}

function unescapeHtml(text) {
  return String(text == null ? "" : text)
    .replace(/&amp;/g, "&").replace(/&lt;/g, "<").replace(/&gt;/g, ">")
    .replace(/&quot;/g, '"').replace(/&#39;/g, "'").replace(/&nbsp;/g, " ")
    .replace(/&#(\d+);/g, function (all, code) { return String.fromCharCode(Number(code) || 0); });
}

// 协议相对（//host/path）与根相对（/path）都要补成绝对地址
function fixUrl(raw) {
  var value = unescapeHtml(trim(raw));
  if (!value) return "";
  if (value.indexOf("//") === 0) return "https:" + value;
  if (value.indexOf("http") === 0) return value;
  if (value.charAt(0) === "/") return BASE + value;
  return host.resolveUrl(BASE + "/", value);
}

function getPage(url, referer) {
  var full = String(url).indexOf("http") === 0 ? url : BASE + url;
  var response = host.fetchText({
    url: full,
    referer: referer || BASE + "/",
    userAgent: UA,
  });
  return { body: response.body, url: response.url || full, root: host.parseHtml(response.body) };
}

function pageSuffix(page) {
  return page <= 1 ? "" : "/p" + page;
}

function categoryName(id) {
  for (var i = 0; i < CATEGORIES.length; i++) {
    if (CATEGORIES[i].id === id) return CATEGORIES[i].name;
  }
  return "";
}

function validCategory(category) {
  var value = category == null ? "" : String(category).trim();
  if (value === "") return true;
  if (!/^\d{1,8}$/.test(value)) return false;
  return categoryName(value) !== "";
}

// ---------------- 卡片解析（目录页与搜索页共用） ----------------

function parseCards(root, category) {
  var items = [];
  var seen = {};
  var cards = findAll(root, function (node) { return hasClass(node, "w4-item"); });
  for (var i = 0; i < cards.length; i++) {
    var card = cards[i];
    var href = attr(card, "href");
    var matched = /\/v\/([^"/]+)\.html/.exec(href);
    if (!matched) continue;
    var sourceId = matched[1];
    if (!/^[A-Za-z0-9_-]{1,128}$/.test(sourceId) || seen[sourceId]) continue;

    var title = "";
    var titleNode = byClass(card, "t");
    if (titleNode) title = unescapeHtml(trim(attr(titleNode, "title") || nodeText(titleNode)));
    if (!title) {
      var image = first(card, function (node) { return node.tag === "img"; });
      if (image) title = unescapeHtml(trim(attr(image, "alt")));
    }
    if (!title) continue;

    var coverNode = first(card, function (node) { return node.tag === "img"; });
    var cover = coverNode ? fixUrl(attr(coverNode, "data-src") || attr(coverNode, "src")) : "";
    var metaNode = byClass(card, "i");
    var remark = metaNode ? trim(nodeText(metaNode)) : "";

    seen[sourceId] = true;
    items.push({
      id: host.dramaId(sourceId),
      source: host.source,
      sourceId: sourceId,
      title: title.slice(0, 512),
      name: title.slice(0, 512),
      cover: cover,
      remark: remark.slice(0, 64),
      categoryName: category || "",
      channelName: "A123",
    });
  }
  return items;
}

// ---------------- 必需导出 ----------------

function categories(force) {
  return CATEGORIES;
}

function catalogPage(page, category) {
  var current = page > 0 ? page : 1;
  var cat = category == null ? "" : String(category).trim();
  if (!validCategory(cat)) throw new Error("A123 内容分类无效");

  var path;
  var name = "";
  if (cat === "" && current === 1) {
    path = "/";
  } else if (cat === "") {
    // 首页没有翻页，落到电影分类，保证「全部」tab 能持续加载
    path = "/t/10" + pageSuffix(current) + ".html";
    name = "电影";
  } else {
    path = "/t/" + cat + pageSuffix(current) + ".html";
    name = categoryName(cat);
  }
  var result = getPage(path);
  var items = parseCards(result.root, name);
  return { items: items, hasMore: items.length >= 24 };
}

function search(page, query) {
  var keyword = trim(query);
  if (!keyword || keyword.length > 256) return { items: [], hasMore: false };
  if (page > 1) return { items: [], hasMore: false };
  var result = getPage("/s/" + encodeURIComponent(keyword) + ".html");
  return { items: parseCards(result.root, ""), hasMore: false };
}

function episodeOrder(title, fallback) {
  var matched = /第\s*(\d{1,6})\s*[集期话部]/.exec(String(title || ""));
  if (matched) {
    var number = Number(matched[1]);
    if (number > 0 && number <= 100000) return number;
  }
  return fallback;
}

function detail(sourceId) {
  var id = trim(sourceId);
  if (!/^[A-Za-z0-9_-]{1,128}$/.test(id)) throw new Error("A123 影片标识无效");
  var result = getPage("/v/" + id + ".html");
  var root = result.root;
  var body = result.body;

  var heading = first(root, function (node) { return node.tag === "h1"; });
  var title = heading ? unescapeHtml(trim(nodeText(heading))) : "";

  var player = byClass(root, "w4-player");
  var playerTitle = player ? unescapeHtml(trim(attr(player, "data-title"))) : "";
  var parts = playerTitle.split(" - ");
  if (!title && parts[0]) title = trim(parts[0]);
  if (!title) throw new Error("A123 详情缺少影片名称");

  var cover = player ? fixUrl(attr(player, "data-poster")) : "";
  var remark = parts.length >= 2 ? trim(parts[1]).slice(0, 64) : "";

  // w4 模板没有统一简介 class：优先 meta description
  var meta = first(root, function (node) {
    return node.tag === "meta" && String(attr(node, "name")).toLowerCase() === "description";
  });
  var intro = meta ? unescapeHtml(trim(attr(meta, "content"))) : "";
  if (intro === title || intro.length < 4) intro = "";

  // 只取 w4-episode-list 里的选集，避开「切换线路」的 w4-line-item
  var block = byClass(root, "w4-episode-list");
  var scope = block || root;
  var links = findAll(scope, function (node) {
    return node.tag === "a" && new RegExp("^/v/" + id + "/[^\"]+\\.html$").test(attr(node, "href"));
  });

  var episodes = [];
  var seen = {};
  for (var i = 0; i < links.length; i++) {
    var link = links[i];
    var path = attr(link, "href");
    if (seen[path]) continue;
    seen[path] = true;
    var name = unescapeHtml(trim(attr(link, "title") || nodeText(link)));
    episodes.push({ path: path, title: name, order: episodeOrder(name, i + 1) });
  }
  if (episodes.length === 0) throw new Error("A123 详情缺少选集列表");

  episodes.sort(function (a, b) {
    return a.order - b.order || (a.path < b.path ? -1 : a.path > b.path ? 1 : 0);
  });

  var chapters = [];
  for (var j = 0; j < episodes.length; j++) {
    var entry = episodes[j];
    var chapterTitle = entry.title || ("第 " + entry.order + " 集");
    chapters.push({
      id: host.chapterId(id, entry.path),
      source: host.source,
      title: chapterTitle.slice(0, 128),
      currentEpisode: entry.order,
      videoUrl: "a123-play://" + entry.path,
      pageUrl: BASE + entry.path,
      referer: BASE + "/",
    });
  }

  return {
    drama: {
      id: host.dramaId(id),
      source: host.source,
      sourceId: id,
      title: title,
      name: title,
      desc: intro.slice(0, 12000),
      intro: intro.slice(0, 12000),
      cover: cover,
      remark: remark,
      totalEpisode: chapters.length,
      channelName: "A123",
    },
    chapters: chapters,
  };
}

// 从播放页的 var pp={ld,la:[[code,name,count,?,m3u8],...]} 取全线路
function parsePlayback(body) {
  var matched = /var\s+pp\s*=\s*(\{[\s\S]*?\})\s*;/.exec(String(body || ""));
  if (!matched) return { routes: [], ld: "" };
  var data;
  try {
    data = JSON.parse(matched[1]);
  } catch (error) {
    return { routes: [], ld: "" };
  }
  var routes = [];
  var rows = data.la || [];
  for (var i = 0; i < rows.length; i++) {
    var row = rows[i];
    if (!row || row.length < 5) continue;
    var code = String(row[0] || "");
    var address = String(row[4] || "");
    if (!code || !/^https?:\/\//i.test(address)) continue;
    routes.push({ code: code, name: trim(row[1]), count: Number(row[2]) || 0, address: address });
  }
  return { routes: routes, ld: String(data.ld || "") };
}

function resolveMedia(task) {
  var dramaId = String(task.dramaId || "");
  var split = dramaId.indexOf(":");
  var sourceId = split > 0 ? dramaId.slice(split + 1) : dramaId;
  var chapter = task.chapter || {};
  var pageUrl = trim(chapter.pageUrl || "");
  if (!pageUrl) {
    var video = trim(chapter.videoUrl || "");
    if (video.indexOf("a123-play://") === 0) pageUrl = BASE + video.slice("a123-play://".length);
  }
  if (!/^https?:\/\//i.test(pageUrl) || pageUrl.indexOf("/v/" + sourceId + "/") < 0) {
    throw new Error("A123 播放分集信息无效，请刷新详情");
  }

  var result = getPage(pageUrl, BASE + "/");
  var options = [];
  var seen = {};
  function add(address) {
    var value = fixUrl(address);
    if (!/^https?:\/\//i.test(value) || seen[value]) return;
    seen[value] = true;
    options.push({ url: value, referer: pageUrl });
  }

  // 当前集直链排第一
  var playerRe = /<div[^>]*class="w4-player"[^>]*data-src="([^"]+)"/i;
  var playerMatch = playerRe.exec(result.body);
  if (playerMatch) add(playerMatch[1]);

  // 当前线路（pp.ld）其次，其余线路作为可切换备选
  var playback = parsePlayback(result.body);
  var i;
  for (i = 0; i < playback.routes.length; i++) {
    if (playback.routes[i].code === playback.ld) add(playback.routes[i].address);
  }
  for (i = 0; i < playback.routes.length; i++) {
    if (playback.routes[i].code !== playback.ld) add(playback.routes[i].address);
  }

  if (options.length === 0) throw new Error("A123 该集暂无可用播放地址，请换线路或稍后重试");
  // 注意：根对象必须新建，不能直接用 options[0] 再把 options 挂回它的 variants，
  // 否则 media.variants[0] === media 形成循环引用，宿主序列化时报错。
  var primary = options[0];
  var media = { url: primary.url, referer: primary.referer };
  media.variants = options.slice();
  return media;
}

module.exports = {
  categories: categories,
  validCategory: validCategory,
  catalogPage: catalogPage,
  search: search,
  detail: detail,
  resolveMedia: resolveMedia,
};
