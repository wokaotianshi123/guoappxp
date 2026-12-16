package core

import (
	"strings"
	"sync"
	"testing"
)

// 懒编译的行为契约：
//  1. parseModule 不编译，只查语法；
//  2. 第一次 moduleScript() 才编译，之后复用同一份 Program；
//  3. 语法错误的模块在 parseModule 阶段就被拒绝（不能等到起 VM 才报错）；
//  4. 编译期错误（语法对、语义不行）延迟到 moduleScript()，且失败结果被缓存。
func TestModuleScriptCompilesLazily(t *testing.T) {
	manifest := []byte(`{"id":"lazytest","name":"懒编译","runtime":"js","api":1,"adult":false,"hosts":["a.example.com"]}`)
	module, err := parseModule(manifest, []byte(`module.exports = { ping: function() { return "pong"; } };`))
	if err != nil {
		t.Fatalf("parseModule: %v", err)
	}
	if module.program.Load() != nil {
		t.Fatal("parseModule 不应在注册阶段编译模块")
	}
	if module.source == "" {
		t.Fatal("parseModule 应保留待编译的源码")
	}

	first, err := module.moduleScript()
	if err != nil {
		t.Fatalf("moduleScript: %v", err)
	}
	if first == nil {
		t.Fatal("moduleScript 应返回编译结果")
	}
	second, err := module.moduleScript()
	if err != nil {
		t.Fatalf("moduleScript 第二次: %v", err)
	}
	if second != first {
		t.Fatal("moduleScript 应复用同一份 Program，而不是每次重新编译")
	}
}

func TestParseModuleRejectsSyntaxErrors(t *testing.T) {
	manifest := []byte(`{"id":"syntaxtest","name":"语法错","runtime":"js","api":1,"adult":false,"hosts":["a.example.com"]}`)
	if _, err := parseModule(manifest, []byte(`module.exports = {`)); err == nil {
		t.Fatal("语法错误的模块应在注册阶段被拒绝")
	}
}

func TestModuleScriptCachesCompileFailure(t *testing.T) {
	// "1 + ;" 在语法层就过不了；构造一个能过 parse 但过不了 compile 的例子不现实，
	// 因此这里直接改源码，模拟「注册后被改动」的情况。
	manifest := []byte(`{"id":"cachefail","name":"坏模块","runtime":"js","api":1,"adult":false,"hosts":["a.example.com"]}`)
	module, err := parseModule(manifest, []byte(`module.exports = {};`))
	if err != nil {
		t.Fatalf("parseModule: %v", err)
	}
	module.source = "(function(module, exports, host) { module.exports = { ; })"

	if _, err := module.moduleScript(); err == nil {
		t.Fatal("坏源码应返回错误")
	}
	cached := module.programErr
	if cached == nil {
		t.Fatal("编译失败的结果应被缓存")
	}
	if _, err := module.moduleScript(); err != cached {
		t.Fatal("第二次调用应返回同一份缓存错误")
	}
}

func TestModuleScriptConcurrentCompile(t *testing.T) {
	manifest := []byte(`{"id":"concurrent","name":"并发","runtime":"js","api":1,"adult":false,"hosts":["a.example.com"]}`)
	module, err := parseModule(manifest, []byte(`module.exports = {};`))
	if err != nil {
		t.Fatalf("parseModule: %v", err)
	}
	var wg sync.WaitGroup
	results := make([]any, 8)
	for index := range results {
		wg.Add(1)
		go func(slot int) {
			defer wg.Done()
			program, err := module.moduleScript()
			if err != nil {
				t.Errorf("moduleScript: %v", err)
				return
			}
			results[slot] = program
		}(index)
	}
	wg.Wait()
	for _, result := range results {
		if result != results[0] {
			t.Fatal("并发调用应只编译一次，拿到同一份 Program")
		}
	}
}

// 语法检查阶段就要报出模块标识，方便定位是哪个模块坏了。
func TestParseModuleSyntaxErrorNamesModule(t *testing.T) {
	manifest := []byte(`{"id":"namedbad","name":"命名","runtime":"js","api":1,"adult":false,"hosts":["a.example.com"]}`)
	_, err := parseModule(manifest, []byte(`module.exports = {`))
	if err == nil {
		t.Fatal("语法错误应被拒绝")
	}
	if !strings.Contains(err.Error(), "namedbad") {
		t.Fatalf("错误信息应包含模块标识，实际：%v", err)
	}
}
