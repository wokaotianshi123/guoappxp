package core

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

// 量化懒编译带来的注册成本下降：对比 parseModule（懒）与「注册即编译」。
//
// 这条测试同时是回归闸门：如果哪天有人把 goja.Compile 挪回 parseModule，
// 它会直接失败。绝对时间随机器浮动，因此只断言「懒编译更快」。
func TestModuleRegistrationCostDrop(t *testing.T) {
	root := filepath.Join("..", "..", "modules")
	entries, err := os.ReadDir(root)
	if err != nil {
		t.Skipf("没有内置模块目录：%v", err)
	}
	type pair struct{ raw, code []byte }
	var modules []pair
	for _, entry := range entries {
		if !entry.IsDir() {
			continue
		}
		raw, err := os.ReadFile(filepath.Join(root, entry.Name(), moduleManifest))
		if err != nil {
			continue
		}
		code, err := os.ReadFile(filepath.Join(root, entry.Name(), moduleEntry))
		if err != nil {
			continue
		}
		modules = append(modules, pair{raw, code})
	}
	if len(modules) == 0 {
		t.Skip("没有可测的模块")
	}

	start := time.Now()
	for _, module := range modules {
		if _, err := parseModule(module.raw, module.code); err != nil {
			t.Fatalf("parseModule: %v", err)
		}
	}
	lazy := time.Since(start)

	start = time.Now()
	for _, module := range modules {
		parsed, err := parseModule(module.raw, module.code)
		if err != nil {
			t.Fatalf("parseModule: %v", err)
		}
		if _, err := parsed.moduleScript(); err != nil {
			t.Fatalf("moduleScript: %v", err)
		}
	}
	eager := time.Since(start)

	t.Logf("%d 个模块：懒编译注册 %v，注册即编译 %v（省下 %v，约 %.0f%%）",
		len(modules), lazy, eager, eager-lazy, 100*float64(eager-lazy)/float64(eager))
	if lazy >= eager {
		t.Fatalf("懒编译没有更快：lazy=%v eager=%v", lazy, eager)
	}
}
