package core

import (
	"testing"

	"github.com/dop251/goja"
)

// 探针：确认 goja 在同步宿主调用下能把 async 函数链跑到完成。
// iDuanJu 插件全部是 async 函数，宿主若不能等待 Promise，整套适配就无从谈起。
func TestGojaAsyncProbe(t *testing.T) {
	vm := goja.New()
	host := vm.NewObject()
	_ = host.Set("http", func(o map[string]any) map[string]any {
		return map[string]any{"status": 200, "body": "ok"}
	})
	program, err := goja.Compile("probe", `(function(host) {
		async function home() {
			var r = await host.http({url: "x"});
			var again = await host.http({url: "y"});
			return {body: r.body + again.body};
		}
		return home;
	})`, true)
	if err != nil {
		t.Fatal(err)
	}
	wrapper, err := vm.RunProgram(program)
	if err != nil {
		t.Fatal(err)
	}
	factory, _ := goja.AssertFunction(wrapper)
	value, err := factory(goja.Undefined(), host)
	if err != nil {
		t.Fatal(err)
	}
	fn, _ := goja.AssertFunction(value)
	result, err := fn(goja.Undefined())
	if err != nil {
		t.Fatal(err)
	}
	promise, ok := result.Export().(*goja.Promise)
	if !ok {
		t.Fatalf("返回值不是 Promise，而是 %T", result.Export())
	}
	t.Logf("state=%v", promise.State())
	if promise.State() != goja.PromiseStateFulfilled {
		t.Fatalf("Promise 未在调用返回后完成，state=%v", promise.State())
	}
	exported, _ := promise.Result().Export().(map[string]any)
	if exported["body"] != "okok" {
		t.Fatalf("结果不对: %+v", exported)
	}
}

// 探针 2：确认 export default 在 goja 里能否被识别。
func TestGojaExportDefaultProbe(t *testing.T) {
	vm := goja.New()
	program, err := goja.Compile("probe2", `
		var exports = {};
		var module = {exports: exports};
		export default {home: function(){ return {categories: []}; }};
	`, true)
	if err != nil {
		t.Logf("直接 export default 编译失败: %v", err)
		return
	}
	_, err = vm.RunProgram(program)
	t.Logf("运行 export default 结果: %v", err)
}
