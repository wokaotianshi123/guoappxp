package core

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"errors"
	"io"
	"math/big"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"time"
)

// testMediaCA 造一个本地 CA。
func testMediaCA(t *testing.T, notBefore, notAfter time.Time) (*x509.Certificate, *ecdsa.PrivateKey) {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatalf("生成 CA 私钥失败：%v", err)
	}
	template := &x509.Certificate{
		SerialNumber:          big.NewInt(1),
		Subject:               pkix.Name{CommonName: "Test Media CA"},
		NotBefore:             notBefore,
		NotAfter:              notAfter,
		KeyUsage:              x509.KeyUsageCertSign | x509.KeyUsageDigitalSignature,
		BasicConstraintsValid: true,
		IsCA:                  true,
	}
	der, err := x509.CreateCertificate(rand.Reader, template, template, &key.PublicKey, key)
	if err != nil {
		t.Fatalf("签 CA 失败：%v", err)
	}
	certificate, err := x509.ParseCertificate(der)
	if err != nil {
		t.Fatalf("解析 CA 失败：%v", err)
	}
	return certificate, key
}

// testMediaLeaf 用 CA 签一张站点证书，host 可以是域名也可以是 IP。
func testMediaLeaf(t *testing.T, ca *x509.Certificate, caKey *ecdsa.PrivateKey, host string, notBefore, notAfter time.Time) tls.Certificate {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatalf("生成站点私钥失败：%v", err)
	}
	template := &x509.Certificate{
		SerialNumber:          big.NewInt(2),
		Subject:               pkix.Name{CommonName: host},
		NotBefore:             notBefore,
		NotAfter:              notAfter,
		KeyUsage:              x509.KeyUsageDigitalSignature | x509.KeyUsageKeyEncipherment,
		ExtKeyUsage:           []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		BasicConstraintsValid: true,
	}
	if address := net.ParseIP(host); address != nil {
		template.IPAddresses = []net.IP{address}
	} else {
		template.DNSNames = []string{host}
	}
	der, err := x509.CreateCertificate(rand.Reader, template, ca, &key.PublicKey, caKey)
	if err != nil {
		t.Fatalf("签站点证书失败：%v", err)
	}
	leaf, err := x509.ParseCertificate(der)
	if err != nil {
		t.Fatalf("解析站点证书失败：%v", err)
	}
	return tls.Certificate{Certificate: [][]byte{der, ca.Raw}, PrivateKey: key, Leaf: leaf}
}

// useMediaRoots 把兜底通道的证书池换成给定的根。
func useMediaRoots(t *testing.T, certificates ...*x509.Certificate) {
	t.Helper()
	previous := mediaVerifyRoots
	pool := x509.NewCertPool()
	for _, certificate := range certificates {
		pool.AddCert(certificate)
	}
	mediaVerifyRoots = func() *x509.CertPool { return pool }
	t.Cleanup(func() { mediaVerifyRoots = previous })
}

func TestVerifyMediaCertificateToleratesClockSkew(t *testing.T) {
	now := time.Now()
	ca, caKey := testMediaCA(t, now.Add(-time.Hour), now.Add(24*365*time.Hour))
	// 证书还没生效：模拟设备时钟比 CDN 换证书的时间慢。
	leaf := testMediaLeaf(t, ca, caKey, "media.example.com", now.Add(48*time.Hour), now.Add(240*time.Hour))
	useMediaRoots(t, ca)

	state := tls.ConnectionState{PeerCertificates: []*x509.Certificate{leaf.Leaf, ca}, ServerName: "media.example.com"}
	if err := verifyMediaCertificate(state); err != nil {
		t.Fatalf("证书还没生效时应该容忍时钟跑偏，实际报错：%v", err)
	}
}

func TestVerifyMediaCertificateRejectsUnknownAuthority(t *testing.T) {
	now := time.Now()
	ca, caKey := testMediaCA(t, now.Add(-time.Hour), now.Add(24*365*time.Hour))
	leaf := testMediaLeaf(t, ca, caKey, "media.example.com", now.Add(-time.Hour), now.Add(24*time.Hour))
	other, _ := testMediaCA(t, now.Add(-time.Hour), now.Add(24*365*time.Hour))
	useMediaRoots(t, other)

	state := tls.ConnectionState{PeerCertificates: []*x509.Certificate{leaf.Leaf, ca}, ServerName: "media.example.com"}
	if err := verifyMediaCertificate(state); err == nil {
		t.Fatal("链挂不到受信任根上时必须拒绝")
	}
}

func TestVerifyMediaCertificateRejectsWrongHost(t *testing.T) {
	now := time.Now()
	ca, caKey := testMediaCA(t, now.Add(-time.Hour), now.Add(24*365*time.Hour))
	leaf := testMediaLeaf(t, ca, caKey, "media.example.com", now.Add(-time.Hour), now.Add(24*time.Hour))
	useMediaRoots(t, ca)

	state := tls.ConnectionState{PeerCertificates: []*x509.Certificate{leaf.Leaf, ca}, ServerName: "evil.example.com"}
	if err := verifyMediaCertificate(state); err == nil {
		t.Fatal("域名对不上时必须拒绝")
	}
}

func TestMediaTLSRetryable(t *testing.T) {
	if !mediaTLSRetryable(&tls.CertificateVerificationError{Err: x509.UnknownAuthorityError{}}) {
		t.Fatal("证书校验失败应该走兜底")
	}
	if mediaTLSRetryable(errors.New("connection reset by peer")) {
		t.Fatal("普通 IO 错误不该走兜底")
	}
	if mediaTLSRetryable(context.DeadlineExceeded) {
		t.Fatal("超时不该走兜底")
	}
}

// TestMediaRoundTripFallsBackForUntrustedChain 跑一遍真实管线：严格通道用空
// 证书池（等价于系统库里缺根），兜底通道用本地 CA，请求应该成功；成功之后
// 这个 host 要被记住。
func TestMediaRoundTripFallsBackForUntrustedChain(t *testing.T) {
	now := time.Now()
	ca, caKey := testMediaCA(t, now.Add(-time.Hour), now.Add(24*365*time.Hour))
	leaf := testMediaLeaf(t, ca, caKey, "127.0.0.1", now.Add(-time.Hour), now.Add(24*time.Hour))
	useMediaRoots(t, ca)

	server := httptest.NewUnstartedServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		http.ServeContent(writer, request, "x.ts", now, strings.NewReader("segment"))
	}))
	server.TLS = &tls.Config{Certificates: []tls.Certificate{leaf}, MinVersion: tls.VersionTLS12}
	server.StartTLS()
	defer server.Close()

	strict := &http.Client{Transport: &http.Transport{TLSClientConfig: &tls.Config{MinVersion: tls.VersionTLS12, RootCAs: x509.NewCertPool()}}}
	downloader := &Downloader{client: strict}
	for attempt := 0; attempt < 2; attempt++ {
		request, err := http.NewRequest(http.MethodGet, server.URL+"/x.ts", nil)
		if err != nil {
			t.Fatalf("构造请求失败：%v", err)
		}
		response, err := downloader.doMediaRequestWithClient(request, strict)
		if err != nil {
			t.Fatalf("第 %d 次请求失败：%v", attempt+1, err)
		}
		body, _ := io.ReadAll(response.Body)
		response.Body.Close()
		if response.StatusCode != http.StatusOK || string(body) != "segment" {
			t.Fatalf("第 %d 次请求内容不对：%d %q", attempt+1, response.StatusCode, string(body))
		}
	}
	if !downloader.mediaFallbackHostRemembered("127.0.0.1") {
		t.Fatal("兜底成功的 host 应该被记住，后续分片不必再失败一次握手")
	}
}

// TestMediaTLSFallbackAgainstRealCDN 打真实采集站 CDN，验证「系统库缺根」
// 这条路径在真机上确实能修好播放。默认跳过，设 DUANJU_NET_TESTS=1 才跑。
func TestMediaTLSFallbackAgainstRealCDN(t *testing.T) {
	if os.Getenv("DUANJU_NET_TESTS") == "" {
		t.Skip("设置 DUANJU_NET_TESTS=1 才跑真实 CDN")
	}
	strict := &http.Client{Transport: &http.Transport{TLSClientConfig: &tls.Config{MinVersion: tls.VersionTLS12, RootCAs: x509.NewCertPool()}}}
	downloader := &Downloader{client: strict}
	address := "https://v15.qqqrst.com/yyv15/202612/05/CkNyRHvKRJ23/video/index.m3u8"
	body, _, err := downloader.fetchMediaPlaylist(context.Background(), address, "https://sdzyapi.com/")
	if err != nil {
		t.Fatalf("兜底通道没能拉下清单：%v", err)
	}
	if !strings.HasPrefix(body, "#EXTM3U") {
		t.Fatalf("清单内容不对：%q", Truncate(body, 80))
	}
}
