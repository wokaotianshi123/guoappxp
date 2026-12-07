package core

import (
	"context"
	"crypto/tls"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
	"time"
)

// 与 app_runtime.go 里装配 client 时用的 base transport 保持一致。
func testCoreTransport() *http.Transport {
	transport := http.DefaultTransport.(*http.Transport).Clone()
	transport.TLSClientConfig = &tls.Config{MinVersion: tls.VersionTLS12}
	transport.MaxIdleConnsPerHost = 8
	transport.ResponseHeaderTimeout = 20 * time.Second
	return transport
}

// 系统 DNS 本身坏掉时（NODATA / 超时 / 被劫持），连 DoH 的域名都解析不出来。
// 端点表里必须同时有「IP 形式」的条目，才能绕开系统解析器把兜底走通（#331）。
func TestDNSResolverIncludesIPFallbackEndpoints(t *testing.T) {
	resolver := newDNSResolver(testCoreTransport())
	if len(resolver.endpoints) < 4 {
		t.Fatalf("DoH 端点太少，IP 兜底不完整：%v", resolver.endpoints)
	}

	var hasAliDomain, hasAliIP, hasGoogleDomain, hasGoogleIP bool
	for _, endpoint := range resolver.endpoints {
		parsed, err := url.Parse(endpoint)
		if err != nil {
			t.Fatalf("端点地址无效 %q: %v", endpoint, err)
		}
		host := parsed.Hostname()
		isIP := strings.Count(host, ".") == 3 && strings.Trim(host, "0123456789.") == ""
		switch {
		case strings.Contains(host, "alidns"):
			hasAliDomain = true
		case host == "223.5.5.5" && isIP:
			hasAliIP = true
		case strings.Contains(host, "dns.google"):
			hasGoogleDomain = true
		case host == "8.8.8.8" && isIP:
			hasGoogleIP = true
		}
	}
	if !hasAliDomain || !hasAliIP {
		t.Fatalf("阿里 DoH 缺域名或 IP 端点：%v", resolver.endpoints)
	}
	if !hasGoogleDomain || !hasGoogleIP {
		t.Fatalf("Google DoH 缺域名或 IP 端点：%v", resolver.endpoints)
	}
}

// 第一个端点失败后要能继续试后面的端点，不能一挂就整体失败。
func TestDNSResolverFallsThroughToNextEndpoint(t *testing.T) {
	attempts := 0
	server := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		attempts++
		if request.URL.Query().Get("name") == "" {
			writer.WriteHeader(http.StatusBadRequest)
			return
		}
		writer.Header().Set("Content-Type", "application/dns-json")
		_, _ = writer.Write([]byte(`{"Status":0,"Answer":[{"type":1,"TTL":60,"data":"93.184.216.34"}]}`))
	}))
	defer server.Close()

	resolver := newDNSResolver(testCoreTransport())
	// 第一个端点故意指向一个必然失败的地址，验证会继续试下一个。
	resolver.endpoints = []string{
		"http://127.0.0.1:1/resolve",
		server.URL + "/resolve",
	}

	entry, err := resolver.lookupEntry(context.Background(), "example.invalid", "")
	if err != nil {
		t.Fatalf("端点失败后没有继续兜底：%v", err)
	}
	if len(entry.addresses) != 1 || entry.addresses[0] != "93.184.216.34" {
		t.Fatalf("解析结果不对：%v", entry.addresses)
	}
	if attempts != 1 {
		t.Fatalf("第二个端点应当只被调用一次，实际 %d 次", attempts)
	}
}
