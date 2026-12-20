package githubmirror

import (
	"net/url"
	"strings"
)

var Prefixes = []string{
	"https://gh-proxy.com/",
	"https://gh-proxy.org/",
	"https://xsadwsd.kdns.fr/",
	"https://fastgit.cc/",
	"https://githubproxy.cc/",
}

func IsGitHubHost(host string) bool {
	switch strings.ToLower(host) {
	case "github.com", "raw.githubusercontent.com", "api.github.com", "codeload.github.com":
		return true
	default:
		return false
	}
}

func target(raw string) (string, bool) {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return "", false
	}
	parsed, err := url.Parse(trimmed)
	if err != nil || parsed.Host == "" {
		return "", false
	}
	if IsGitHubHost(parsed.Host) {
		return trimmed, true
	}
	rest := strings.TrimPrefix(parsed.Path, "/")
	if !strings.HasPrefix(rest, "http://") && !strings.HasPrefix(rest, "https://") {
		return "", false
	}
	if parsed.RawQuery != "" {
		rest += "?" + parsed.RawQuery
	}
	if parsed.Fragment != "" {
		rest += "#" + parsed.Fragment
	}
	embedded, err := url.Parse(rest)
	if err != nil || !IsGitHubHost(embedded.Host) {
		return "", false
	}
	return rest, true
}

func Candidates(raw string, directFirst bool) []string {
	targetURL, ok := target(raw)
	if !ok {
		trimmed := strings.TrimSpace(raw)
		if trimmed == "" {
			return nil
		}
		return []string{trimmed}
	}
	out := make([]string, 0, len(Prefixes)+1)
	if directFirst {
		out = append(out, targetURL)
	}
	for _, prefix := range Prefixes {
		out = append(out, prefix+targetURL)
	}
	if !directFirst {
		out = append(out, targetURL)
	}
	return out
}
