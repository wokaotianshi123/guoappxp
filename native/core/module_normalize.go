package core

import (
	"strings"
)

// 模块返回数据的兜底归一。
//
// 站源模块由第三方编写，`drama.source` 写漏、`id` 不带「模块ID:」前缀都很常见。
// 详情页用 drama.source 判断当前用户有没有这个源的权限（allowsSource），
// 留空就会被判「当前用户无权访问」——用户在商店里装了模块，点进去却被拦下。
//
// 这里在宿主侧统一补全：模块没写 source 就用模块自己的 ID，id 缺少前缀就补上。
// 补全只在缺失时进行，模块自己写对的值原样保留。

// normalizeModuleDrama 补全单个剧的 source 与 id。
func normalizeModuleDrama(moduleID string, drama *Drama) {
	if drama == nil || strings.TrimSpace(moduleID) == "" {
		return
	}
	moduleID = strings.TrimSpace(moduleID)
	if strings.TrimSpace(drama.Source) == "" {
		drama.Source = moduleID
	}
	// 先定出干净的「源内 ID」：模块写的 sourceId 优先；否则从带前缀的 id 里拆；
	// 再否则 id 本身就是源内 ID。
	sourceID := strings.TrimSpace(drama.SourceID)
	if sourceID == "" {
		if _, inner, ok := splitPrefixedID(drama.ID, moduleID); ok {
			sourceID = inner
		}
	}
	if sourceID == "" {
		sourceID = strings.TrimSpace(drama.ID)
	}
	drama.SourceID = sourceID
	// id 统一成「模块ID:源内ID」。
	if sourceID == "" {
		drama.ID = ensureModuleID(moduleID, drama.ID, "")
	} else {
		drama.ID = moduleID + ":" + sourceID
	}
}

// normalizeModuleChapters 补全分集的 source 与 id，并把来源剧的 ID 写进分集。
func normalizeModuleChapters(moduleID, dramaID string, chapters []Chapter) {
	if strings.TrimSpace(moduleID) == "" {
		return
	}
	moduleID = strings.TrimSpace(moduleID)
	for index := range chapters {
		chapter := &chapters[index]
		if strings.TrimSpace(chapter.Source) == "" {
			chapter.Source = moduleID
		}
		chapter.ID = ensureModuleID(moduleID, chapter.ID, "")
		if chapter.ID == "" {
			// 连 id 都没有时用「剧 ID + 序号」兜一个，避免空 id 互相覆盖。
			chapter.ID = ProviderChapterID(moduleID, dramaID, chapterKey(index))
		}
	}
}

// ensureModuleID 保证 id 带「模块ID:」前缀。
//
// 已有正确前缀时原样返回；裸 id（模块只写了源内 ID）补上模块前缀。
func ensureModuleID(moduleID, id, sourceID string) string {
	trimmed := strings.TrimSpace(id)
	if trimmed == "" {
		trimmed = strings.TrimSpace(sourceID)
	}
	if trimmed == "" {
		return ""
	}
	prefix := moduleID + ":"
	if strings.HasPrefix(trimmed, prefix) {
		return trimmed
	}
	return prefix + trimmed
}

// splitPrefixedID 把「模块ID:源内ID」拆开；前缀不匹配时返回 false。
func splitPrefixedID(id, moduleID string) (source, sourceID string, ok bool) {
	trimmed := strings.TrimSpace(id)
	prefix := strings.TrimSpace(moduleID) + ":"
	if !strings.HasPrefix(trimmed, prefix) {
		return "", "", false
	}
	return moduleID, strings.TrimSpace(strings.TrimPrefix(trimmed, prefix)), true
}

// chapterKey 给没有 id 的分集生成一个稳定的键。
func chapterKey(index int) string {
	return "ep-" + itoa(index+1)
}

// itoa 是 strconv.Itoa 的轻量版本，避免为一个小转换引入依赖。
func itoa(value int) string {
	if value == 0 {
		return "0"
	}
	negative := value < 0
	if negative {
		value = -value
	}
	var digits [20]byte
	position := len(digits)
	for value > 0 {
		position--
		digits[position] = byte('0' + value%10)
		value /= 10
	}
	if negative {
		position--
		digits[position] = '-'
	}
	return string(digits[position:])
}
