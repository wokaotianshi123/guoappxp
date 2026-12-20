package githubmirror

import (
	"strings"
	"testing"
)

func TestCandidatesExpandFivePrefixes(t *testing.T) {
	raw := "https://raw.githubusercontent.com/o/r/main/a.json"
	out := Candidates(raw, false)
	if len(out) != len(Prefixes)+1 {
		t.Fatalf("got %d candidates, want %d: %v", len(out), len(Prefixes)+1, out)
	}
	for _, prefix := range Prefixes {
		if !contains(out, prefix+raw) {
			t.Errorf("missing accelerated candidate for %s", prefix)
		}
	}
	if out[len(out)-1] != raw {
		t.Errorf("last candidate should be direct: %v", out)
	}
}

func TestCandidatesNormalizeExistingPrefix(t *testing.T) {
	raw := "https://github.com/o/r/releases/latest"
	wrapped := "https://legacy-mirror.example/" + raw
	out := Candidates(wrapped, true)
	if len(out) == 0 || out[0] != raw {
		t.Fatalf("direct candidate should be first: %v", out)
	}
	for _, candidate := range out {
		if strings.Count(candidate, "://") > 2 {
			t.Errorf("double prefix: %v", candidate)
		}
	}
}

func TestCandidatesLeaveNonGitHubURL(t *testing.T) {
	raw := "https://example.com/a.json"
	out := Candidates(raw, false)
	if len(out) != 1 || out[0] != raw {
		t.Fatalf("non-GitHub URL should stay unchanged: %v", out)
	}
}

func contains(values []string, target string) bool {
	for _, value := range values {
		if value == target {
			return true
		}
	}
	return false
}
