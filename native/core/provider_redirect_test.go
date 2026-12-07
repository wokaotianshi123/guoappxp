package core

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

// 跨域跳转：直接返回目标地址，不再继续跟。
func TestResolveRedirectCrossHost(t *testing.T) {
	target := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, _ *http.Request) {
		writer.WriteHeader(http.StatusOK)
	}))
	defer target.Close()

	origin := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		http.Redirect(writer, request, target.URL+"/video/1.m3u8", http.StatusFound)
	}))
	defer origin.Close()

	downloader := &Downloader{}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()

	// 注意：IsProviderHTTPMediaURL 只放行 http/https，httptest 是 http。
	got, err := downloader.ResolveRedirect(ctx, origin.URL+"/sign/1")
	if err != nil {
		t.Fatalf("跨域跳转解析失败：%v", err)
	}
	if !strings.HasPrefix(got, target.URL) {
		t.Fatalf("跨域跳转应返回目标地址：got %q, want prefix %q", got, target.URL)
	}
}

// 同域多跳：一直跟到 200，返回最终地址。
func TestResolveRedirectSameHostChain(t *testing.T) {
	var server *httptest.Server
	server = httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		switch request.URL.Path {
		case "/hop1":
			http.Redirect(writer, request, "/hop2", http.StatusFound)
		case "/hop2":
			http.Redirect(writer, request, "/final", http.StatusMovedPermanently)
		case "/final":
			writer.WriteHeader(http.StatusOK)
		default:
			writer.WriteHeader(http.StatusNotFound)
		}
	}))
	defer server.Close()

	downloader := &Downloader{}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()

	got, err := downloader.ResolveRedirect(ctx, server.URL+"/hop1")
	if err != nil {
		t.Fatalf("同域跳转解析失败：%v", err)
	}
	if got != server.URL+"/final" {
		t.Fatalf("应跟到最终地址：got %q, want %q", got, server.URL+"/final")
	}
}

// 非法地址直接拒绝，不发请求。
func TestResolveRedirectRejectsInvalidAddress(t *testing.T) {
	downloader := &Downloader{}
	ctx := context.Background()
	for _, raw := range []string{"", "file:///etc/passwd", "ftp://example.com/x", "not-a-url"} {
		if _, err := downloader.ResolveRedirect(ctx, raw); err == nil {
			t.Fatalf("%q 应当被拒绝", raw)
		}
	}
}

// host.fetch 的响应要带上跟随重定向后的最终地址。
func TestFetchResponseCarriesFinalURL(t *testing.T) {
	var server *httptest.Server
	server = httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		if request.URL.Path == "/start" {
			http.Redirect(writer, request, "/landed", http.StatusFound)
			return
		}
		_, _ = writer.Write([]byte("ok"))
	}))
	defer server.Close()

	downloader := &Downloader{}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()

	response, err := downloader.Fetch(ctx, HTTPRequest{
		Label: "测试", Method: http.MethodGet, URL: server.URL + "/start",
		FollowRedirects: true, AnyStatus: true,
	})
	if err != nil {
		t.Fatalf("请求失败：%v", err)
	}
	if response.URL != server.URL+"/landed" {
		t.Fatalf("最终地址不对：got %q, want %q", response.URL, server.URL+"/landed")
	}
}
