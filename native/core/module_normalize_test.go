package core

import (
	"context"
	"strings"
	"testing"
)

// 模块漏写 source / id 前缀时，宿主必须补全，否则详情页会判「当前用户无权访问」。
//
// 这条兜底对所有模块生效（不只 iDuanJu），覆盖第三方模块最常见的两种疏漏。
func TestModuleNormalizesMissingSource(t *testing.T) {
	// 一个「写得不规范」的模块：列表项没 source、id 是裸的；分集也没 source。
	code := `module.exports = {
		categories() { return [{ id: "1", name: "全部" }]; },
		catalogPage() {
			return { items: [{ id: "d1", title: "剧 A" }], hasMore: false };
		},
		search() { return { items: [{ id: "d1", title: "剧 A" }], hasMore: false }; },
		detail() {
			return {
				drama: { id: "d1", title: "剧 A" },
				chapters: [
					{ id: "c1", title: "第1集", videoUrl: "https://cdn.example.com/1.m3u8" },
					{ id: "c2", title: "第2集", videoUrl: "https://cdn.example.com/2.m3u8" }
				]
			};
		}
	};`
	const id = "sloppy-module"
	module, err := parseModule([]byte(`{"id":"`+id+`","name":"不规范模块","runtime":"js","api":1,"adult":false,"hosts":["cdn.example.com"],"capabilities":["search"]}`), []byte(code))
	if err != nil {
		t.Fatalf("parseModule: %v", err)
	}
	provider := module.provider(&moduleTestHost{})
	ctx := context.Background()

	// 列表：source 补成模块 ID，id 补上前缀。
	items, _, err := provider.CatalogPage(ctx, 1, "1")
	if err != nil {
		t.Fatalf("catalogPage: %v", err)
	}
	if len(items) != 1 {
		t.Fatalf("items = %+v", items)
	}
	if items[0].Source != id {
		t.Errorf("列表项 source = %q，期望 %q", items[0].Source, id)
	}
	if items[0].ID != id+":d1" {
		t.Errorf("列表项 id = %q，期望 %q", items[0].ID, id+":d1")
	}
	if items[0].SourceID != "d1" {
		t.Errorf("列表项 sourceId = %q，期望 d1", items[0].SourceID)
	}

	// 搜索：同样补全（Search 是可选能力，需要类型断言）。
	searcher, ok := providerAs[Searcher](provider)
	if !ok {
		t.Fatal("模块应实现 Searcher")
	}
	found, _, err := searcher.Search(ctx, 1, "剧")
	if err != nil {
		t.Fatalf("search: %v", err)
	}
	if len(found) != 1 || found[0].Source != id || found[0].ID != id+":d1" {
		t.Errorf("搜索结果未补全: %+v", found)
	}

	// 详情：drama.source 必须有，分集 source 也要有。
	drama, chapters, err := provider.Detail(ctx, "d1")
	if err != nil {
		t.Fatalf("detail: %v", err)
	}
	if drama.Source != id {
		t.Errorf("详情 source = %q，期望 %q（否则会判「无权访问」）", drama.Source, id)
	}
	if drama.ID != id+":d1" {
		t.Errorf("详情 id = %q，期望 %q", drama.ID, id+":d1")
	}
	if len(chapters) != 2 {
		t.Fatalf("chapters = %+v", chapters)
	}
	for index, chapter := range chapters {
		if chapter.Source != id {
			t.Errorf("第 %d 集 source = %q，期望 %q", index+1, chapter.Source, id)
		}
		if !strings.HasPrefix(chapter.ID, id+":") {
			t.Errorf("第 %d 集 id = %q，应带前缀 %q", index+1, chapter.ID, id+":")
		}
	}
	if chapters[0].ID == chapters[1].ID {
		t.Errorf("分集 id 重复: %q", chapters[0].ID)
	}
}

// 模块自己写对的值必须原样保留，不能被兜底改写。
func TestModuleNormalizeKeepsCorrectValues(t *testing.T) {
	code := `module.exports = {
		categories() { return [{ id: "1", name: "全部" }]; },
		catalogPage() {
			return { items: [{ id: host.dramaId("d9"), source: host.source, sourceId: "d9", title: "规范剧" }], hasMore: false };
		},
		detail(sourceId) {
			return {
				drama: { id: host.dramaId(sourceId), source: host.source, sourceId: sourceId, title: "规范剧" },
				chapters: [{ id: host.chapterId(sourceId, "e1"), source: host.source, title: "第1集" }]
			};
		}
	};`
	const id = "proper-module"
	module, err := parseModule([]byte(`{"id":"`+id+`","name":"规范模块","runtime":"js","api":1,"adult":false,"hosts":["x.example.com"]}`), []byte(code))
	if err != nil {
		t.Fatalf("parseModule: %v", err)
	}
	provider := module.provider(&moduleTestHost{})
	ctx := context.Background()

	items, _, err := provider.CatalogPage(ctx, 1, "1")
	if err != nil || len(items) != 1 {
		t.Fatalf("catalogPage = %+v, %v", items, err)
	}
	if items[0].ID != id+":d9" || items[0].Source != id {
		t.Errorf("规范值被改写: id=%q source=%q", items[0].ID, items[0].Source)
	}

	drama, chapters, err := provider.Detail(ctx, "d9")
	if err != nil {
		t.Fatalf("detail: %v", err)
	}
	if drama.ID != id+":d9" || drama.Source != id {
		t.Errorf("详情规范值被改写: id=%q source=%q", drama.ID, drama.Source)
	}
	if len(chapters) != 1 || chapters[0].ID != id+":d9:e1" {
		t.Errorf("分集规范值被改写: %+v", chapters)
	}
}

// 分集完全没有 id 时要兜一个唯一值，避免空 id 互相覆盖。
func TestModuleNormalizeFillsEmptyChapterID(t *testing.T) {
	code := `module.exports = {
		categories() { return []; },
		catalogPage() { return { items: [], hasMore: false }; },
		detail(sourceId) {
			return {
				drama: { title: "无 id 剧" },
				chapters: [{ title: "第1集" }, { title: "第2集" }]
			};
		}
	};`
	const id = "no-id-module"
	module, err := parseModule([]byte(`{"id":"`+id+`","name":"无 id","runtime":"js","api":1,"adult":false}`), []byte(code))
	if err != nil {
		t.Fatalf("parseModule: %v", err)
	}
	_, chapters, err := module.provider(&moduleTestHost{}).Detail(context.Background(), "d1")
	if err != nil {
		t.Fatalf("detail: %v", err)
	}
	if len(chapters) != 2 {
		t.Fatalf("chapters = %+v", chapters)
	}
	for index, chapter := range chapters {
		if chapter.ID == "" {
			t.Errorf("第 %d 集 id 仍为空", index+1)
		}
		if chapter.Source != id {
			t.Errorf("第 %d 集 source = %q", index+1, chapter.Source)
		}
	}
	if chapters[0].ID == chapters[1].ID {
		t.Errorf("兜底 id 重复: %q", chapters[0].ID)
	}
}
