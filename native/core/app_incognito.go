package core

import "strings"

// 无痕浏览：命中的站源不落盘（观看记录、搜索记录、日记、目录缓存全不写）。
//
// 三种模式：
//   - off   ：关闭，正常落盘
//   - adult ：只对声明了 adult 的站源生效
//   - all   ：所有站源都生效
//
// 退出或切换到别的模式时，把无痕期间攒在内存里的缓存一并清掉，
// 并回退到开启前的站源（#311）。

func validIncognitoMode(mode string) bool {
	return mode == "off" || mode == "adult" || mode == "all"
}

// nativeBaseSource 去掉缓存键里的分类后缀（"source|category" → "source"）。
func nativeBaseSource(key string) string {
	base, _, _ := strings.Cut(key, "|")
	return canonicalProviderSource(base)
}

// nativeDramaSource 从剧集 id 里取站源（"source:id" → "source"）。
func nativeDramaSource(id string) string {
	if source := SourceFromDramaID(id); source != "" {
		return source
	}
	source, _, ok := strings.Cut(strings.TrimSpace(id), ":")
	if !ok {
		return ""
	}
	return canonicalProviderSource(source)
}

func (d *Downloader) incognitoMode() string {
	if d == nil {
		return "off"
	}
	if mode, ok := d.incognito.Load().(string); ok && validIncognitoMode(mode) {
		return mode
	}
	return "off"
}

// setIncognitoMode 设置模式并返回上一个模式（调用方据此决定要不要清缓存）。
// 非法模式不动设置，原样返回当前模式。
func (d *Downloader) setIncognitoMode(mode string) string {
	if d == nil {
		return "off"
	}
	previous := d.incognitoMode()
	if !validIncognitoMode(mode) || previous == mode {
		return previous
	}
	d.incognito.Store(mode)
	return previous
}

// isIncognito 判断某个站源在当前模式下是否走无痕。
func (d *Downloader) isIncognito(source string) bool {
	if d == nil {
		return false
	}
	switch d.incognitoMode() {
	case "all":
		return true
	case "adult":
		base := nativeBaseSource(source)
		if base == "" {
			return false
		}
		if p, ok := d.provider(base); ok {
			return p.Descriptor().Adult
		}
		return false
	default:
		return false
	}
}

// markIncognitoSourceLocked 记下「这次访问过、但被无痕挡掉落盘」的站源，
// 退出无痕时按这份名单清内存缓存。
func (engine *nativeEngine) markIncognitoSourceLocked(source string) {
	base := nativeBaseSource(source)
	if base == "" {
		return
	}
	if engine.incognitoSources == nil {
		engine.incognitoSources = map[string]bool{}
	}
	engine.incognitoSources[base] = true
}

// skipDiskSourceLocked 判断这个站源的缓存该不该落盘。
func (engine *nativeEngine) skipDiskSourceLocked(source string) bool {
	base := nativeBaseSource(source)
	if engine.incognitoSources[base] {
		return true
	}
	return engine.downloader != nil && engine.downloader.isIncognito(base)
}

// syncIncognito 切换无痕模式；从无痕退出或换档时清掉内存里的痕迹。
func (engine *nativeEngine) syncIncognito(mode string, clear bool) {
	if !validIncognitoMode(mode) {
		return
	}
	previous := engine.downloader.setIncognitoMode(mode)
	if clear || (previous != "off" && previous != mode) {
		engine.clearIncognitoMemory()
	}
}

// clearIncognitoMemory 清掉无痕期间攒下的全部内存缓存。
func (engine *nativeEngine) clearIncognitoMemory() {
	engine.mu.Lock()
	if len(engine.incognitoSources) > 0 {
		for key := range engine.catalogs {
			if engine.incognitoSources[nativeBaseSource(key)] {
				delete(engine.catalogs, key)
			}
		}
		for key := range engine.catalogStates {
			if engine.incognitoSources[nativeBaseSource(key)] {
				delete(engine.catalogStates, key)
			}
		}
		for key := range engine.recommendations {
			if engine.incognitoSources[nativeBaseSource(key)] {
				delete(engine.recommendations, key)
			}
		}
		for source := range engine.incognitoSources {
			delete(engine.categoryOptions, source)
			delete(engine.categoryVersions, source)
			delete(engine.providerStates, source)
		}
		clear(engine.incognitoSources)
	}
	engine.mu.Unlock()
	if engine.covers != nil {
		engine.covers.clearMemory()
	}
}
