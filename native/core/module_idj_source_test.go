package core

import (
	"context"
	"strings"
	"testing"
)

// iDuanJu 桥接必须给出符合本站约定的 id / source。
//
// 详情页用 drama.source 判断当前用户有没有这个源的权限（allowsSource）。
// 桥接早期只填了裸 id、source 留空，结果打开任何 idj 模块都报
// 「当前用户无权访问」——这条测试锁住该回归。
func TestIDJDramaCarriesSource(t *testing.T) {
	script := `export default {
  home() { return {categories: [{id: "1", name: "全部"}], items: [{id: "d1", title: "测试剧"}]}; },
  category() { return {items: [{id: "d1", title: "测试剧"}], hasMore: false}; },
  detail({id}) { return {title: "测试剧", lines: [{name: "线路一", episodes: [{id: "e1", name: "第1集"}]}]}; },
  play({episodeId}) { return {streams: [{url: "https://cdn.example.com/e1.m3u8"}]}; }
};`
	adapted, err := idjProviderScript([]byte(script))
	if err != nil {
		t.Fatalf("转换失败: %v", err)
	}
	const id = "com-idj-test"
	module, err := parseModule([]byte(`{"id":"`+id+`","name":"测试","runtime":"js","api":1,"adult":true,"hosts":["cdn.example.com"]}`), adapted)
	if err != nil {
		t.Fatalf("parseModule: %v", err)
	}
	provider := module.provider(&moduleTestHost{})
	ctx := context.Background()

	items, _, err := provider.CatalogPage(ctx, 1, "1")
	if err != nil {
		t.Fatalf("catalogPage: %v", err)
	}
	if len(items) != 1 {
		t.Fatalf("items = %+v", items)
	}
	if items[0].Source != id {
		t.Errorf("列表项 source = %q，期望 %q（留空会被判「无权访问」）", items[0].Source, id)
	}
	if items[0].ID != id+":d1" {
		t.Errorf("列表项 id = %q，期望 %q", items[0].ID, id+":d1")
	}
	if items[0].SourceID != "d1" {
		t.Errorf("列表项 sourceId = %q，期望 d1", items[0].SourceID)
	}

	drama, chapters, err := provider.Detail(ctx, "d1")
	if err != nil {
		t.Fatalf("detail: %v", err)
	}
	if drama.Source != id {
		t.Errorf("详情 source = %q，期望 %q", drama.Source, id)
	}
	if drama.ID != id+":d1" {
		t.Errorf("详情 id = %q，期望 %q", drama.ID, id+":d1")
	}
	if len(chapters) != 1 {
		t.Fatalf("chapters = %+v", chapters)
	}
	if chapters[0].Source != id {
		t.Errorf("分集 source = %q，期望 %q", chapters[0].Source, id)
	}
	if !strings.HasPrefix(chapters[0].ID, id+":") {
		t.Errorf("分集 id = %q，应带 %q 前缀", chapters[0].ID, id+":")
	}
}

// 列表项、详情、分集三者 id 必须能互相对上，否则从列表点进详情会找不到剧。
func TestIDJIDsAreConsistent(t *testing.T) {
	script := `export default {
  home() { return {categories: [{id: "1", name: "全部"}]}; },
  category() { return {items: [{id: "abc", title: "剧 A"}], hasMore: false}; },
  detail({id}) { return {title: "剧 A", lines: [{name: "线路", episodes: [{id: "1", name: "第1集"}, {id: "2", name: "第2集"}]}]}; },
  play() { return {streams: [{url: "https://cdn.example.com/x.m3u8"}]}; }
};`
	adapted, err := idjProviderScript([]byte(script))
	if err != nil {
		t.Fatal(err)
	}
	const id = "com-idj-consistency"
	module, err := parseModule([]byte(`{"id":"`+id+`","name":"一致性","runtime":"js","api":1,"adult":false,"hosts":["cdn.example.com"]}`), adapted)
	if err != nil {
		t.Fatal(err)
	}
	provider := module.provider(&moduleTestHost{})
	ctx := context.Background()

	items, _, err := provider.CatalogPage(ctx, 1, "1")
	if err != nil || len(items) != 1 {
		t.Fatalf("catalogPage = %+v, %v", items, err)
	}
	// 用列表项的 sourceId 调详情，应与列表项 id 一致。
	source, sourceID, ok := strings.SplitN(items[0].ID, ":", 2)[0], "", false
	parts := strings.SplitN(items[0].ID, ":", 2)
	if len(parts) == 2 {
		source, sourceID, ok = parts[0], parts[1], true
	}
	if !ok || source != id || sourceID != "abc" {
		t.Fatalf("拆列表项 id 失败: %q / %q / %v", source, sourceID, ok)
	}
	drama, chapters, err := provider.Detail(ctx, sourceID)
	if err != nil {
		t.Fatalf("detail: %v", err)
	}
	if drama.ID != items[0].ID {
		t.Errorf("详情 id %q 与列表项 id %q 不一致", drama.ID, items[0].ID)
	}
	if len(chapters) != 2 {
		t.Fatalf("chapters = %+v", chapters)
	}
	// 两集 id 必须唯一。
	if chapters[0].ID == chapters[1].ID {
		t.Errorf("分集 id 重复: %q", chapters[0].ID)
	}
}
