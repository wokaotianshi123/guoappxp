package core

import (
	"context"
	"strings"
	"testing"
)

// host.resolveRedirects 批量解析落地地址，返回顺序与入参一致。
func TestModuleHostResolveRedirects(t *testing.T) {
	directory := writeTestModule(t, `{"id":"redirecttest","name":"跳转测试","runtime":"js","api":1,"adult":false,"hosts":["gate.example.invalid"]}`, `
module.exports = {
  categories() {
    const list = host.resolveRedirects([
      "https://gate.example.invalid/ok",
      "https://gate.example.invalid/fail",
    ]);
    return [{ id: list[0], name: list[1] }];
  },
  catalogPage() { return { items: [], hasMore: false }; },
  detail() { return { drama: {}, chapters: [] }; },
};`)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	host := &moduleTestHost{state: map[string][]byte{}}
	host.resolveRedirect = func(_ context.Context, raw string) (string, error) {
		if strings.HasSuffix(raw, "/fail") {
			return "", context.DeadlineExceeded
		}
		return raw + "?landed=1", nil
	}
	p := module.provider(host)

	categories, err := p.Categories(context.Background(), false)
	if err != nil {
		t.Fatalf("categories: %v", err)
	}
	if len(categories) != 1 {
		t.Fatalf("分类数量不对：%d", len(categories))
	}
	if categories[0].ID != "https://gate.example.invalid/ok?landed=1" {
		t.Fatalf("解析成功的地址不对：%q", categories[0].ID)
	}
	// 解析失败的地址要保留原值，不能变成空串。
	if categories[0].Name != "https://gate.example.invalid/fail" {
		t.Fatalf("解析失败的地址应保留原值：%q", categories[0].Name)
	}
}

// 清单没放行的域名要直接拒绝，不能发出请求。
func TestModuleHostResolveRedirectsRejectsDisallowedHost(t *testing.T) {
	directory := writeTestModule(t, `{"id":"redirectbad","name":"跳转越权","runtime":"js","api":1,"adult":false,"hosts":["gate.example.invalid"]}`, `
module.exports = {
  categories() {
    host.resolveRedirects(["https://evil.invalid/x"]);
    return [];
  },
  catalogPage() { return { items: [], hasMore: false }; },
  detail() { return { drama: {}, chapters: [] }; },
};`)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	p := module.provider(&moduleTestHost{state: map[string][]byte{}})
	if _, err := p.Categories(context.Background(), false); err == nil {
		t.Fatal("越权域名应当被拒绝")
	}
}

// host.fetch 的响应要带 url 字段，模块拿它当相对路径基准。
func TestModuleHostFetchExposesFinalURL(t *testing.T) {
	directory := writeTestModule(t, `{"id":"fetchedurl","name":"最终地址","runtime":"js","api":1,"adult":false,"hosts":["gate.example.invalid"]}`, `
module.exports = {
  categories() {
    const response = host.fetch({ url: "https://gate.example.invalid/start" });
    return [{ id: String(response.url), name: String(response.status) }];
  },
  catalogPage() { return { items: [], hasMore: false }; },
  detail() { return { drama: {}, chapters: [] }; },
};`)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	host := &moduleTestHost{state: map[string][]byte{}}
	host.resolveRedirect = func(_ context.Context, raw string) (string, error) { return raw, nil }
	p := module.provider(host)

	categories, err := p.Categories(context.Background(), false)
	if err != nil {
		t.Fatalf("categories: %v", err)
	}
	if len(categories) != 1 {
		t.Fatalf("分类数量不对：%d", len(categories))
	}
	if !strings.Contains(categories[0].ID, "gate.example.invalid/start") {
		t.Fatalf("host.fetch 响应没带上最终地址：%q", categories[0].ID)
	}
}
