package core

import (
	"context"
	"testing"
)

// 直接确认 jsProvider.fetch 把 URL 填进返回值。
func TestJsFetchResponseCarriesURL(t *testing.T) {
	host := &moduleTestHost{state: map[string][]byte{}}
	provider := &jsProvider{host: host, module: &jsModule{
		manifest: ModuleManifest{ID: "t", Name: "t", Hosts: []string{"gate.example.invalid"}},
	}}
	response, err := provider.fetch(context.Background(), jsFetchRequest{
		URL:    "https://gate.example.invalid/start",
		Method: "GET",
	}, nil)
	if err != nil {
		t.Fatalf("fetch: %v", err)
	}
	if response.URL != "https://gate.example.invalid/start" {
		t.Fatalf("URL 没填进去：%q", response.URL)
	}
}
