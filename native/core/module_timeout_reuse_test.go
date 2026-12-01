package core

import (
	"context"
	"errors"
	"sync/atomic"
	"testing"
	"time"
)

// poisonedHost 第一次请求慢慢返回（模拟站点卡住），之后立即返回。
type poisonedHost struct {
	moduleTestHost
	calls int32
}

func (h *poisonedHost) Fetch(ctx context.Context, request HTTPRequest) (HTTPResponse, error) {
	if atomic.AddInt32(&h.calls, 1) == 1 {
		select {
		case <-time.After(2 * time.Second):
		case <-ctx.Done():
			return HTTPResponse{}, errors.New("interrupted")
		}
	}
	return HTTPResponse{Status: 200, Body: []byte("ok")}, nil
}

// 插件把初始化 Promise 缓存在模块作用域（iDuanJu 插件常见的 ensureDevice/ensureToken）。
// 第一次调用超时后，这个 Promise 永远不会结算；如果实例被放回池里，第二次调用
// await 它就会报「不能是异步函数」。超时实例必须丢弃。
func TestTimeoutInstanceIsNotReused(t *testing.T) {
	code := []byte(`var ready = null;
async function boot() { await host.fetch({ url: 'https://a.example.com/boot' }); return true; }
module.exports = { catalogPage: async function (page, category) {
  if (!ready) ready = boot();
  await ready;
  return { items: [{ id: '1', title: 'ok' }], hasMore: false };
} };`)
	module, err := parseModule([]byte(`{"id":"poisontest","name":"t","runtime":"js","api":1,"adult":false,"hosts":["a.example.com"]}`), code)
	if err != nil {
		t.Fatal(err)
	}
	host := &poisonedHost{moduleTestHost: moduleTestHost{state: map[string][]byte{}}}
	p := module.provider(host)

	short, cancel := context.WithTimeout(context.Background(), 300*time.Millisecond)
	_, _, err = p.CatalogPage(short, 1, "1")
	cancel()
	if err == nil {
		t.Fatal("第一次调用应在慢请求上超时")
	}

	// 第二次调用应该拿到全新 VM，正常返回，而不是 pending。
	items, _, err := p.CatalogPage(context.Background(), 1, "1")
	if err != nil || len(items) != 1 {
		t.Fatalf("第二次调用 items=%d err=%v（超时实例被复用了）", len(items), err)
	}
}
