package core

// 媒体地址的 TLS 兜底。
//
// 现象：一批采集站的播放 CDN（`*.qqqrst.com`、`*.tscjzy.com` 这类）用的是
// Certum 签的证书，站源接口（GTS 之类）一切正常、分类和列表都能出，一进播放
// 就 `[Stream] upstream_error … error=tls`，播放器拿到 502 只能一直「正在重试
// 当前地址」。同一个地址在桌面上能正常拉，到了安卓上就挂。
//
// 两种在现场都很常见的原因：
//
//  1. 根证书没进系统信任库。Certum 的根（Certum Trusted Root CA /
//     Certum Trusted Network CA）在 AOSP 与部分厂商 ROM 的证书库里时有时无，
//     Go 走 x509.SystemCertPool() 就是 `certificate signed by unknownauthority`。
//  2. 设备时钟跑偏。CDN 换证书很勤，叶子证书的 notBefore 常常就在最近几天，
//     系统时间慢一点的机器直接 `certificate is not yet valid`。
//
// 对策：媒体请求照常先用严格通道（系统根 + 系统时钟）；只有证书类错误才换一条
// 兜底通道重试，并且兜底通道仍然自己校验：
//   - 域名必须匹配（防止被随便一张证书顶替）；
//   - 证书链必须挂到「系统根 + 内置 Certum 根」上；
//   - 只有「时间对不上」这一项放宽（夹到叶子证书有效期内再验一次），
//     这样时钟跑偏的机器能播，但不是随便谁签的证书都放行。
//
// 兜底成功的 host 会被记住，后续它的分片直接走兜底通道，不再每个分片都先
// 失败一次 TLS 握手。每次触发都会记一条诊断日志（含 x509 原文），
// 下次再出问题一眼就能看出是缺根证书还是时钟。

import (
	"crypto/tls"
	"crypto/x509"
	"errors"
	"fmt"
	"net/http"
	"sync"
	"time"
)

// mediaExtraRootsPEM 内置的公共根证书：只在系统证书库缺它们时才起作用。
// 两条都是 Certum 自签根（sha256 fe769657… 与 5c58468d…），公开证书，可以随
// 二进制分发。注意这里只是「补充信任」，不替代系统证书库。
const mediaExtraRootsPEM = `-----BEGIN CERTIFICATE-----
MIIFwDCCA6igAwIBAgIQHr9ZULjJgDdMBvfrVU+17TANBgkqhkiG9w0BAQ0FADB6
MQswCQYDVQQGEwJQTDEhMB8GA1UEChMYQXNzZWNvIERhdGEgU3lzdGVtcyBTLkEu
MScwJQYDVQQLEx5DZXJ0dW0gQ2VydGlmaWNhdGlvbiBBdXRob3JpdHkxHzAdBgNV
BAMTFkNlcnR1bSBUcnVzdGVkIFJvb3QgQ0EwHhcNMTgwMzE2MTIxMDEzWhcNNDMw
MzE2MTIxMDEzWjB6MQswCQYDVQQGEwJQTDEhMB8GA1UEChMYQXNzZWNvIERhdGEg
U3lzdGVtcyBTLkEuMScwJQYDVQQLEx5DZXJ0dW0gQ2VydGlmaWNhdGlvbiBBdXRo
b3JpdHkxHzAdBgNVBAMTFkNlcnR1bSBUcnVzdGVkIFJvb3QgQ0EwggIiMA0GCSqG
SIb3DQEBAQUAA4ICDwAwggIKAoICAQDRLY67tzbqbTeRn06TpwXkKQMlzhyC93yZ
n0EGze2jusDbCSzBfN8pfktlL5On1AFrAygYo9idBcEq2EXxkd7fO9CAAozPOA/q
p1x4EaTByIVcJdPTsuclzxFUl6s1wB52HO8AU5853BSlLCIls3Jy/I2z5T4IHhQq
NwuIPMqw9MjCoa68wb4pZ1Xi/K1ZXP69VyywkI3C7Te2fJmItdUDmj0VDT06qKhF
8JVOJVkdzZhpu9PMMsmN74H+rX2Ju7pgE8pllWeg8xn2A1bUatMn4qGtg/BKEiJ3
HAVz4hlxQsDsdUaakFjgao4rpUYwBI4Zshfjvqm6f1bxJAPXsiEodg42MEx51UGa
mqi4NboMOvJEGyCI98Ul1z3G4z5D3Yf+xOr1Uz5MZf87Sst4WmsXXw3Hw09Omiqi
7VdNIuJGmj8PkTQkfVXjjJU30xrwCSss0smNtA0Aq2cpKNgB9RkEth2+dv5yXMSF
ytKAQd8FqKPVhJBPC/PgP5sZ0jeJP/J7UhyM9uH3PAeXjA6iWYEMspA90+NZRu0P
qafegGtaqge2Gcu8V/OXIXoMsSt0Puvap2ctTMSYnjYJdmZm/Bo/6khUHL4wvYBQ
v3y1zgD2DGHZ5yQD4OMBgQ692IU0iL2yNqh7XAjlRICMb/gv1SHKHRzQ+8S1h9E6
Tsd2tTVItQIDAQABo0IwQDAPBgNVHRMBAf8EBTADAQH/MB0GA1UdDgQWBBSM+xx1
vALTn04uSNn5YFSqxLNP+jAOBgNVHQ8BAf8EBAMCAQYwDQYJKoZIhvcNAQENBQAD
ggIBAEii1QALLtA/vBzVtVRJHlpr9OTy4EA34MwUe7nJ+jW1dReTagVphZzNTxl4
WxmB82M+w85bj/UvXgF2Ez8sALnNllI5SW0ETsXpD4YN4fqzX4IS8TrOZgYkNCvo
zMrnadyHncI013nR03e4qllY/p0m+jiGPp2Kh2RX5Rc64vmNueMzeMGQ2Ljdt4NR
5MTMI9UGfOZR0800McD2RrsLrfw9EAUqO0qRJe6M1ISHgCq8CYyqOhNf6DR5UMEQ
GfnTKB7U0VEwKbOukGfWHwpjscWpxkIxYxeU72nLL/qMFH3EQxiJ2fAyQOaA4kZf
5ePBAFmo+eggvIksDkc0C+pXwlM2/KfUrzHN/gLldfq5Jwn58/U7yn2fqSLLiMmq
0Uc9NneoWWRrJ8/vJ8HjJLWG965+Mk2weWjROeiQWMODvA8s1pfrzgzhIMfatz7D
P78v3DSk+yshzWePS/Tj6tQ/50+6uaWTRRxmHyH6ZF5v4HaUMst19W7l9o/HuKTM
qJZ9ZPskWkoDbGs4xugDQ5r3V7mzKWmTOPQD8rv7gmsHINFSH5pkAnuYZttcTVoP
0ISVoDwUQwbKytu4QTbaakRnh6+v40URFWkIsr4WOZckbxJF0WddCajJFdr60qZf
E2Efv4WstK2tBZQIgx51F9NxO5NQI1mg7TyRVJ12AMXDuDjb
-----END CERTIFICATE-----
-----BEGIN CERTIFICATE-----
MIIDuzCCAqOgAwIBAgIDBETAMA0GCSqGSIb3DQEBBQUAMH4xCzAJBgNVBAYTAlBM
MSIwIAYDVQQKExlVbml6ZXRvIFRlY2hub2xvZ2llcyBTLkEuMScwJQYDVQQLEx5D
ZXJ0dW0gQ2VydGlmaWNhdGlvbiBBdXRob3JpdHkxIjAgBgNVBAMTGUNlcnR1bSBU
cnVzdGVkIE5ldHdvcmsgQ0EwHhcNMDgxMDIyMTIwNzM3WhcNMjkxMjMxMTIwNzM3
WjB+MQswCQYDVQQGEwJQTDEiMCAGA1UEChMZVW5pemV0byBUZWNobm9sb2dpZXMg
Uy5BLjEnMCUGA1UECxMeQ2VydHVtIENlcnRpZmljYXRpb24gQXV0aG9yaXR5MSIw
IAYDVQQDExlDZXJ0dW0gVHJ1c3RlZCBOZXR3b3JrIENBMIIBIjANBgkqhkiG9w0B
AQEFAAOCAQ8AMIIBCgKCAQEA4/t9o3K6wvDJFIf1awFO4W5AB7ptJ11/91sts1rH
UV+rpDKmYYe2bg+G0jACl/jXaVehGDldamR5xgFZrDwxSjh80gTSSyjoIF87B6LM
TXPb865Px1bVWqeWifrzq2jUI4ZZJ88JJ7ysbnKDHDBy3+Ci6dLhdHUZvSqeexVU
BBvXQzmtVSjF4hq79MDkrjhJM8x2hZ85RdKknvISjFH4fOQtf/WsX+sWn7Et0brM
kUJ3TCXJkDhv2/DM+44el1k+1WBO5gUo7Ul5E0u6SNsv+XLTOcr+H9g0cvW0QM8x
AcPs3hEtF10fuFDRXhmnad4HMyjKUJX5p1TLVIZQRan5SQIDAQABo0IwQDAPBgNV
HRMBAf8EBTADAQH/MB0GA1UdDgQWBBQIds3LB/8k9sXN7buQvOKEN0Z19zAOBgNV
HQ8BAf8EBAMCAQYwDQYJKoZIhvcNAQEFBQADggEBAKaorSLOAT2mo/9i0Eidi15y
sHhE49wcrwn9I0j6vSrEuVUEtRCjjSfeC4Jj0O7eDDd5QVsisrCaQVymcODU0HfL
I9MA4GxWL+FpDQ3Zqr8hgVDZBqWo/5U30Kr+4rP1mS1FhIrlQgnXdAIv94nYmem8
J9RHjboNRhx3zxSkHLmkMcScKHQDNP8zGSal6Q10tz6XxnboJ5ajZt3hrvJBW8qY
VoNzcOSGGtIxQbovvi0TWnZvTuhOgQ4/WwMioBK+ZlgRSssDxLQqKi2WF+A5VLxI
03YnnZotBqbJ7DnSq9ufmgsnAjUpsUCV5/nonFWIGUbWtzT1fs45mtk48VH3Tyw=
-----END CERTIFICATE-----
`

var mediaRoots struct {
	once sync.Once
	pool *x509.CertPool
}

// mediaVerifyRoots 是兜底通道实际使用的证书池；留成变量只为测试能塞自己的
// 本地 CA（生产环境就是 mediaRootPool）。
var mediaVerifyRoots = mediaRootPool

// mediaRootPool 返回「系统根证书 + 内置 Certum 根」的证书池。
func mediaRootPool() *x509.CertPool {
	mediaRoots.once.Do(func() {
		pool, err := x509.SystemCertPool()
		if err != nil || pool == nil {
			// 个别精简 ROM 读不出系统证书库；这时只剩内置根可用，
			// 兜底通道随后会自己判定链能不能挂上，不需要在这里报错。
			pool = x509.NewCertPool()
		}
		pool.AppendCertsFromPEM([]byte(mediaExtraRootsPEM))
		mediaRoots.pool = pool
	})
	return mediaRoots.pool
}

// mediaTLSRetryable 判断这次失败值不值得走兜底通道重试。
// 只有证书链 / 证书有效期这两类；域名不匹配、DNS、连接、超时、协议错误
// 重试也没用，直接返回原错误。
func mediaTLSRetryable(err error) bool {
	if err == nil {
		return false
	}
	var verified *tls.CertificateVerificationError
	if errors.As(err, &verified) {
		return true
	}
	var unknown x509.UnknownAuthorityError
	if errors.As(err, &unknown) {
		return true
	}
	var invalid x509.CertificateInvalidError
	if errors.As(err, &invalid) {
		return invalid.Reason == x509.Expired || invalid.Reason == x509.NotAuthorizedToSign
	}
	var roots x509.SystemRootsError
	return errors.As(err, &roots)
}

// verifyMediaCertificate 是兜底通道的证书检查：域名 + 证书链 + 有效期限。
// 和系统默认校验的区别只有一条——「时间」这一项允许把校验时间夹到叶子证书
// 的有效期内，用来消化设备时钟跑偏；链本身仍然必须挂到受信任根上。
func verifyMediaCertificate(state tls.ConnectionState) error {
	if len(state.PeerCertificates) == 0 {
		return errors.New("对端没有提供证书")
	}
	leaf := state.PeerCertificates[0]
	if state.ServerName == "" {
		// 连的是 IP 时 Go 不发 SNI，ConnectionState 里就没有域名可对。
		// 这时退一步：证书必须带 IP SAN（确实是按 IP 签的），链照旧要挂在
		// 受信任根上。采集站的播放地址几乎全是域名，这条只是兜底。
		if len(leaf.IPAddresses) == 0 {
			return errors.New("没有记录证书对应的域名")
		}
	} else if err := leaf.VerifyHostname(state.ServerName); err != nil {
		return err
	}
	intermediates := x509.NewCertPool()
	for _, certificate := range state.PeerCertificates[1:] {
		intermediates.AddCert(certificate)
	}
	options := x509.VerifyOptions{
		Roots:         mediaVerifyRoots(),
		Intermediates: intermediates,
		DNSName:       state.ServerName,
		KeyUsages:     []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
	}
	_, verifyErr := leaf.Verify(options)
	if verifyErr == nil {
		return nil
	}
	now := time.Now()
	var moments []time.Time
	if now.Before(leaf.NotBefore) {
		moments = append(moments, leaf.NotBefore.Add(time.Minute))
	}
	if now.After(leaf.NotAfter) {
		moments = append(moments, leaf.NotAfter.Add(-time.Minute))
	}
	for _, moment := range moments {
		options.CurrentTime = moment
		if _, again := leaf.Verify(options); again == nil {
			return nil
		}
	}
	return fmt.Errorf("证书链不可信：%w", verifyErr)
}

// mediaTLSFallbackTransport 惰性创建兜底用的 http.Transport：同样的代理设置，
// 证书校验交给 verifyMediaCertificate 自己判。
func (d *Downloader) mediaTLSFallbackTransport() *http.Transport {
	d.mediaFallbackOnce.Do(func() {
		transport := http.DefaultTransport.(*http.Transport).Clone()
		transport.MaxIdleConnsPerHost = 8
		transport.ResponseHeaderTimeout = 30 * time.Second
		transport.TLSClientConfig = &tls.Config{
			MinVersion:         tls.VersionTLS12,
			InsecureSkipVerify: true,
			VerifyConnection:   verifyMediaCertificate,
		}
		if d.proxyRouter != nil {
			transport.Proxy = d.proxyRouter.proxy
		}
		d.mediaFallback = transport
	})
	return d.mediaFallback
}

// mediaFallbackClient 保留原 http.Client 的其它设置（Cookie、重定向、超时），
// 只换掉 Transport，返回只用于这一次媒体请求的副本。
func (d *Downloader) mediaFallbackClient(client *http.Client) *http.Client {
	if client == nil {
		return nil
	}
	transport := d.mediaTLSFallbackTransport()
	if transport == nil {
		return nil
	}
	scoped := *client
	scoped.Transport = transport
	return &scoped
}

// mediaFallbackHostRemembered 报告这个 host 之前是不是已经走通过兜底通道。
func (d *Downloader) mediaFallbackHostRemembered(host string) bool {
	d.mediaFallbackHostsMu.Lock()
	defer d.mediaFallbackHostsMu.Unlock()
	return d.mediaFallbackHosts[host]
}

func (d *Downloader) rememberMediaFallbackHost(host string) {
	d.mediaFallbackHostsMu.Lock()
	defer d.mediaFallbackHostsMu.Unlock()
	if d.mediaFallbackHosts == nil {
		d.mediaFallbackHosts = map[string]bool{}
	}
	d.mediaFallbackHosts[host] = true
}

// doMediaRoundTrip 发一次媒体请求；证书类错误换兜底通道重试一次。
// 只有 GET / HEAD 这类请求体可重放的媒体请求才重试。
func (d *Downloader) doMediaRoundTrip(client *http.Client, request *http.Request) (*http.Response, error) {
	host := ""
	if request != nil && request.URL != nil {
		host = request.URL.Hostname()
	}
	// 这个 host 之前已经证明严格通道走不通了：别每个分片都先失败一次握手。
	if host != "" && d.mediaFallbackHostRemembered(host) {
		if fallback := d.mediaFallbackClient(client); fallback != nil {
			return fallback.Do(request)
		}
	}
	response, err := client.Do(request)
	if err == nil || !mediaTLSRetryable(err) {
		return response, err
	}
	if request.Body != nil && request.Body != http.NoBody && request.GetBody == nil {
		return response, err
	}
	fallback := d.mediaFallbackClient(client)
	if fallback == nil {
		return response, err
	}
	d.recordMediaTrustFallback(host, err)
	if request.GetBody != nil {
		if body, bodyErr := request.GetBody(); bodyErr == nil {
			request.Body = body
		}
	}
	retried, retryErr := fallback.Do(request)
	if retryErr != nil {
		return response, retryErr
	}
	if host != "" {
		d.rememberMediaFallbackHost(host)
	}
	return retried, nil
}

// recordMediaTrustFallback 把兜底记进诊断日志：带上 x509 原文，方便区分
// 「缺根证书」和「时钟跑偏」。
func (d *Downloader) recordMediaTrustFallback(host string, err error) {
	if d == nil {
		return
	}
	d.recordDiagnostic(diagnosticEvent{
		Event: "network.media_tls_fallback", Level: "warning",
		Host: host, Client: "media",
		Message: "媒体证书校验未通过，改用兜底通道重试（仍校验域名与受信任根）：" + err.Error(),
	})
}
