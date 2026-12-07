package core

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// 无痕模式校验：只认 off / adult / all。
func TestValidIncognitoMode(t *testing.T) {
	for _, mode := range []string{"off", "adult", "all"} {
		if !validIncognitoMode(mode) {
			t.Fatalf("%q 应当是合法模式", mode)
		}
	}
	for _, mode := range []string{"", "on", "ALL", "none", "secret"} {
		if validIncognitoMode(mode) {
			t.Fatalf("%q 不该被当成合法模式", mode)
		}
	}
}

// all 模式对所有站源生效。
func TestIncognitoAllModeCoversEverySource(t *testing.T) {
	downloader := &Downloader{}
	downloader.setIncognitoMode("all")
	for _, source := range []string{"hongguo", "custom:abc", "anything"} {
		if !downloader.isIncognito(source) {
			t.Fatalf("all 模式下 %q 应当走无痕", source)
		}
	}
}

// off 模式对所有站源都不生效。
func TestIncognitoOffModeCoversNothing(t *testing.T) {
	downloader := &Downloader{}
	if downloader.incognitoMode() != "off" {
		t.Fatalf("默认应当是 off：%q", downloader.incognitoMode())
	}
	if downloader.isIncognito("hongguo") {
		t.Fatal("off 模式下不该走无痕")
	}
}

// 非法模式要被拒绝，保持原设置。
func TestSetIncognitoModeRejectsInvalid(t *testing.T) {
	downloader := &Downloader{}
	downloader.setIncognitoMode("all")
	previous := downloader.setIncognitoMode("bogus")
	if previous != "all" {
		t.Fatalf("返回的上一个模式不对：%q", previous)
	}
	if downloader.incognitoMode() != "all" {
		t.Fatalf("非法模式不该改动当前设置：%q", downloader.incognitoMode())
	}
}

// 切换模式要返回上一个模式，调用方据此决定清不清缓存。
func TestSetIncognitoModeReturnsPrevious(t *testing.T) {
	downloader := &Downloader{}
	if previous := downloader.setIncognitoMode("adult"); previous != "off" {
		t.Fatalf("首次设置应返回 off：%q", previous)
	}
	if previous := downloader.setIncognitoMode("all"); previous != "adult" {
		t.Fatalf("切换应返回上一个模式：%q", previous)
	}
}

// 缓存键里的分类后缀要能被正确剥掉。
func TestNativeBaseSourceStripsCategorySuffix(t *testing.T) {
	cases := map[string]string{
		"hongguo":        "hongguo",
		"hongguo|short":  "hongguo",
		"hongguo|a|b":    "hongguo",
		"custom:abc|hot": "custom:abc",
	}
	for input, want := range cases {
		if got := nativeBaseSource(input); got != want {
			t.Fatalf("nativeBaseSource(%q) = %q, want %q", input, got, want)
		}
	}
}

// 剧集 id 里的站源要能被正确提取。
func TestNativeDramaSourceFromID(t *testing.T) {
	if got := nativeDramaSource("hongguo:12345"); got != "hongguo" {
		t.Fatalf("剧集 id 解析失败：%q", got)
	}
	if got := nativeDramaSource("12345"); got != "" {
		t.Fatalf("无站源前缀时应当返回空：%q", got)
	}
}

// 无痕站源的目录缓存退出时要被清掉，没标记的要保留。
func TestClearIncognitoMemoryDropsOnlyMarkedSources(t *testing.T) {
	engine := &nativeEngine{
		downloader:      &Downloader{},
		catalogs:        map[string][]LibraryDrama{"hongguo|hot": {}, "other|hot": {}},
		catalogStates:   map[string]nativeCatalogState{"hongguo|hot": {}, "other|hot": {}},
		categoryOptions: map[string][]Category{"hongguo": {}, "other": {}},
		providerStates:  map[string]json.RawMessage{"hongguo": nil, "other": nil},
		recommendations: map[string]nativeRecommendationState{},
		incognitoSources: map[string]bool{
			"hongguo": true,
		},
	}

	engine.clearIncognitoMemory()

	for key := range engine.catalogs {
		if nativeBaseSource(key) == "hongguo" {
			t.Fatalf("无痕站源的目录缓存没被清掉：%s", key)
		}
	}
	if _, kept := engine.catalogs["other|hot"]; !kept {
		t.Fatal("普通站源的目录缓存被误删")
	}
	if len(engine.incognitoSources) != 0 {
		t.Fatalf("无痕名单应当清空：%v", engine.incognitoSources)
	}
}

// 无痕模式下写盘要跳过被标记的站源，普通站源照常写。
// 用 adult 模式：只对声明 adult 的站源生效，这里用标记名单模拟。
func TestIncognitoSkipsDiskForMarkedSource(t *testing.T) {
	directory := t.TempDir()
	engine := &nativeEngine{
		downloader:      &Downloader{},
		directory:       directory,
		cacheDirectory:  filepath.Join(directory, "cache"),
		catalogs:        map[string][]LibraryDrama{"hongguo|hot": {{ID: "hongguo:1"}}, "other|hot": {{ID: "other:1"}}},
		catalogStates:   map[string]nativeCatalogState{},
		categoryOptions: map[string][]Category{},
		recommendations: map[string]nativeRecommendationState{},
		providerStates:  map[string]json.RawMessage{},
		incognitoSources: map[string]bool{
			"hongguo": true,
		},
	}
	// adult 模式下只有登记在册的成人源走无痕；这里没注册 provider，
	// 靠 incognitoSources 名单兜住 hongguo。
	engine.downloader.setIncognitoMode("adult")

	engine.mu.Lock()
	err := engine.writeCatalogDiskLocked()
	engine.mu.Unlock()
	if err != nil {
		t.Fatalf("写入失败：%v", err)
	}

	body, readErr := os.ReadFile(filepath.Join(engine.cacheDirectory, "catalogs.json"))
	if readErr != nil {
		t.Fatalf("读取失败：%v", readErr)
	}
	text := string(body)
	if strings.Contains(text, "hongguo") {
		t.Fatalf("无痕站源不该落盘：%s", text)
	}
	if !strings.Contains(text, "other") {
		t.Fatalf("普通站源应当照常落盘：%s", text)
	}
}

// all 模式下所有站源都不落盘。
func TestIncognitoAllModeSkipsEverySource(t *testing.T) {
	directory := t.TempDir()
	engine := &nativeEngine{
		downloader:      &Downloader{},
		directory:       directory,
		cacheDirectory:  filepath.Join(directory, "cache"),
		catalogs:        map[string][]LibraryDrama{"hongguo|hot": {{ID: "hongguo:1"}}, "other|hot": {{ID: "other:1"}}},
		catalogStates:   map[string]nativeCatalogState{},
		categoryOptions: map[string][]Category{},
		recommendations: map[string]nativeRecommendationState{},
		providerStates:  map[string]json.RawMessage{},
	}
	engine.downloader.setIncognitoMode("all")

	engine.mu.Lock()
	err := engine.writeCatalogDiskLocked()
	engine.mu.Unlock()
	if err != nil {
		t.Fatalf("写入失败：%v", err)
	}

	body, readErr := os.ReadFile(filepath.Join(engine.cacheDirectory, "catalogs.json"))
	if readErr != nil {
		t.Fatalf("读取失败：%v", readErr)
	}
	text := string(body)
	if strings.Contains(text, "hongguo") || strings.Contains(text, "other") {
		t.Fatalf("all 模式下任何站源都不该落盘：%s", text)
	}
}
