package netdisk

import "strings"

// naturalLess 按「自然顺序」比较两个文件名：把连续数字当整数比，
// 这样「第 2 集」排在「第 10 集」前面，而不是按字典序把 10 排到 2 前。
//
// 网盘分享里的剧集几乎都是「第 N 集」这种命名，字典序会把集数顺序打乱，
// 播放时选集就变成乱序。
func naturalLess(left, right string) bool {
	a := []rune(strings.ToLower(left))
	b := []rune(strings.ToLower(right))
	i, j := 0, 0
	for i < len(a) && j < len(b) {
		ca, cb := a[i], b[j]
		if isDigitRune(ca) && isDigitRune(cb) {
			// 两边都是数字：比较完整的数字串。
			startA, startB := i, j
			for i < len(a) && isDigitRune(a[i]) {
				i++
			}
			for j < len(b) && isDigitRune(b[j]) {
				j++
			}
			numA := trimLeadingZeros(string(a[startA:i]))
			numB := trimLeadingZeros(string(b[startB:j]))
			if len(numA) != len(numB) {
				return len(numA) < len(numB)
			}
			if numA != numB {
				return numA < numB
			}
			continue
		}
		if ca != cb {
			return ca < cb
		}
		i++
		j++
	}
	// 一方是另一方的前缀时，短的排前面。
	return len(a) < len(b)
}

func isDigitRune(r rune) bool { return r >= '0' && r <= '9' }

// trimLeadingZeros 去掉数字串的前导零；全零时保留一个零。
func trimLeadingZeros(digits string) string {
	trimmed := strings.TrimLeft(digits, "0")
	if trimmed == "" {
		return "0"
	}
	return trimmed
}
