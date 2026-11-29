package main

import (
	"testing"

	"duanjuapp/native/core"
)

// 限制级模块源的可见性：内置成人源默认隐藏，用户手动开关后才可见。
func TestAdultModuleSourceVisibleByDefault(t *testing.T) {
	// 重置可见性状态，避免受本机已有配置影响。
	visibilityMu.Lock()
	hiddenSources = map[string]bool{}
	visibilityExplicit = map[string]bool{}
	visibilityLoaded = true
	visibilityMu.Unlock()

	// 找一个内置成人源（包自带，没被用户安装过）。
	var builtinAdult string
	for _, descriptor := range core.RegisteredSources() {
		if descriptor.Adult && !core.ModuleSource(descriptor.ID) {
			builtinAdult = descriptor.ID
			break
		}
	}

	visibilityMu.Lock()
	defer visibilityMu.Unlock()
	// 内置成人源默认隐藏——这是本次要守住的关键点。
	if builtinAdult != "" && !hiddenLocked(builtinAdult) {
		t.Errorf("内置成人源 %s 应默认隐藏", builtinAdult)
	}
	// 显式隐藏的源永远隐藏。
	hiddenSources["whatever"] = true
	if !hiddenLocked("whatever") {
		t.Error("显式隐藏的源应保持隐藏")
	}
	delete(hiddenSources, "whatever")
	// 显式开启的内置成人源要可见。
	if builtinAdult != "" {
		visibilityExplicit[builtinAdult] = true
		if hiddenLocked(builtinAdult) {
			t.Errorf("显式开启的 %s 应可见", builtinAdult)
		}
		delete(visibilityExplicit, builtinAdult)
	}
}

// ModuleSource 导出函数要与内部判定一致。
func TestModuleSourceExport(t *testing.T) {
	// 未安装的标识一律为 false。
	if core.ModuleSource("definitely-not-installed-source") {
		t.Fatal("未安装的标识不应判定为模块源")
	}
}
