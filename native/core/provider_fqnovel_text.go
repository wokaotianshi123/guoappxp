package core

import (
	"bytes"
	"compress/gzip"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/md5"
	"crypto/rand"
	"crypto/sha512"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"html"
	"io"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
)

// 番茄正文接口返回 AES-CBC 加密的正文：先用番茄小说（aid=1967）设备号向 /reading/crypt/registerkey
// 换正文密钥，再解开正文。听书章节的正文带 ASR 段落，每个 start_time（毫秒）是一句话的起始时间。
const fqnovelTextBaseA = "https://api5-normal-sinfonlinea.fqnovel.com"

var fqnovelRegisterKey, _ = hex.DecodeString("ac25c67ddd8f38c1b37a2348828e222e")

var fqnovelTTConstant = []byte{
	0x4d, 0xd4, 0xc2, 0xe6, 0xb8, 0x31, 0x62, 0x09, 0x0e, 0x52, 0xb3, 0xc7, 0xa6, 0x73, 0x3b, 0xa4,
	0x1c, 0xb2, 0x46, 0x2b, 0x82, 0x9a, 0xb5, 0x8a, 0x19, 0x6b, 0x39, 0xdb, 0x57, 0x17, 0x75, 0x24,
	0xf4, 0x9b, 0xaf, 0x7f, 0x08, 0xe8, 0xd6, 0x8d, 0x26, 0xa7, 0x2e, 0x37, 0xc1, 0xa9, 0x5a, 0x2f,
	0x1f, 0x05, 0xa5, 0x18, 0x92, 0xae, 0xf2, 0x94, 0x97, 0x32, 0xb6, 0x2a, 0x38, 0xaa, 0xdd, 0x58,
}

var fqnovelTTPrefix, _ = hex.DecodeString("3176c9b6d71579d7e82179c9e7cbde787b54d541bad3b15f2e8fed92293fa25a")

type AudiobookSegment struct {
	Text  string  `json:"text"`
	Start float64 `json:"start"`
}

type AudiobookParagraph struct {
	Text     string             `json:"text"`
	Start    float64            `json:"start"`
	Segments []AudiobookSegment `json:"segments,omitempty"`
}

type fqnovelTextDevice struct {
	DeviceID       string
	Install        string
	CDID           string
	OpenUDID       string
	Ttreq          string
	StoreRegion    string
	StoreRegionSrc string
}

type fqnovelKeyEntry struct {
	device string
	key    []byte
	keyver int
	at     time.Time
}

var fqnovelTextState struct {
	sync.Mutex
	device   fqnovelTextDevice
	deviceAt time.Time
	key      fqnovelKeyEntry
}

type fqnovelOaid struct {
	ReqID           string `json:"req_id"`
	HwIDVersionCode string `json:"hw_id_version_code"`
	TakeMS          string `json:"take_ms"`
	IsTrackLimited  string `json:"is_track_limited"`
	QueryTimes      string `json:"query_times"`
	ID              string `json:"id"`
	Time            string `json:"time"`
}

type fqnovelRegisterHeader struct {
	DisplayName         string      `json:"display_name"`
	UpdateVersionCode   int         `json:"update_version_code"`
	ManifestVersionCode int         `json:"manifest_version_code"`
	AppVersionMinor     string      `json:"app_version_minor"`
	Aid                 int         `json:"aid"`
	Channel             string      `json:"channel"`
	Package             string      `json:"package"`
	AppVersion          string      `json:"app_version"`
	VersionCode         int         `json:"version_code"`
	OS                  string      `json:"os"`
	OSVersion           string      `json:"os_version"`
	OSAPI               int         `json:"os_api"`
	DeviceModel         string      `json:"device_model"`
	DeviceBrand         string      `json:"device_brand"`
	DeviceManufacturer  string      `json:"device_manufacturer"`
	CPUABI              string      `json:"cpu_abi"`
	Language            string      `json:"language"`
	Timezone            int         `json:"timezone"`
	Access              string      `json:"access"`
	Region              string      `json:"region"`
	TZName              string      `json:"tz_name"`
	TZOffset            int         `json:"tz_offset"`
	CDID                string      `json:"cdid"`
	OpenUDID            string      `json:"openudid"`
	ClientUDID          string      `json:"clientudid"`
	IPv6List            []string    `json:"ipv6_list"`
	SIMSerialNumber     []string    `json:"sim_serial_number"`
	OAID                fqnovelOaid `json:"oaid"`
	OAIDMaySupport      bool        `json:"oaid_may_support"`
	ReqID               string      `json:"req_id"`
	DevicePlatform      string      `json:"device_platform"`
	GuestMode           int         `json:"guest_mode"`
	IsSystemApp         int         `json:"is_system_app"`
	SDKFlavor           string      `json:"sdk_flavor"`
	DeviceID            string      `json:"device_id"`
	InstallID           string      `json:"install_id"`
}

func fqnovelTTKeyIV() []byte {
	prefixHash := sha512.Sum512(fqnovelTTPrefix)
	mixed := append(append([]byte(nil), prefixHash[:]...), fqnovelTTConstant...)
	keyIV := sha512.Sum512(mixed)
	return keyIV[:]
}

func fqnovelTTEncrypt(plain []byte) ([]byte, error) {
	var compressed bytes.Buffer
	writer := gzip.NewWriter(&compressed)
	if _, err := writer.Write(plain); err != nil {
		return nil, err
	}
	if err := writer.Close(); err != nil {
		return nil, err
	}
	data := compressed.Bytes()
	digest := sha512.Sum512(data)
	padded := pkcs7Pad(append(digest[:], data...), aes.BlockSize)
	keyIV := fqnovelTTKeyIV()
	block, err := aes.NewCipher(keyIV[:16])
	if err != nil {
		return nil, err
	}
	encrypted := make([]byte, len(padded))
	cipher.NewCBCEncrypter(block, keyIV[16:32]).CryptBlocks(encrypted, padded)
	out := append([]byte{0x74, 0x63, 0x05, 0x10, 0x00, 0x00}, fqnovelTTPrefix...)
	return append(out, encrypted...), nil
}

func fqnovelTTDecrypt(encoded []byte) ([]byte, error) {
	if len(encoded) <= 38 {
		return nil, errors.New("设备注册报文长度异常")
	}
	keyIV := fqnovelTTKeyIV()
	block, err := aes.NewCipher(keyIV[:16])
	if err != nil {
		return nil, err
	}
	ct := encoded[38:]
	if len(ct)%aes.BlockSize != 0 {
		return nil, errors.New("设备注册密文长度异常")
	}
	plain := make([]byte, len(ct))
	cipher.NewCBCDecrypter(block, keyIV[16:32]).CryptBlocks(plain, ct)
	plain, err = pkcs7Unpad(plain, aes.BlockSize)
	if err != nil || len(plain) < 64 {
		return nil, errors.New("设备注册报文解不开")
	}
	payload := plain[64:]
	digest := sha512.Sum512(payload)
	if !bytes.Equal(digest[:], plain[:64]) {
		return nil, errors.New("设备注册报文校验失败")
	}
	gz, err := gzip.NewReader(bytes.NewReader(payload))
	if err != nil {
		return nil, err
	}
	defer gz.Close()
	return io.ReadAll(io.LimitReader(gz, 4<<20))
}

func fqnovelHTTPClient(downloader *Downloader) *http.Client {
	if downloader != nil && downloader.client != nil {
		return downloader.client
	}
	return &http.Client{Timeout: 20 * time.Second}
}

func (downloader *Downloader) registerFqnovelTextDevice(ctx context.Context) (fqnovelTextDevice, error) {
	cdid, err := audiobookRandomUUID()
	if err != nil {
		return fqnovelTextDevice{}, err
	}
	reqID, err := audiobookRandomUUID()
	if err != nil {
		return fqnovelTextDevice{}, err
	}
	oaidID, err := audiobookRandomUUID()
	if err != nil {
		return fqnovelTextDevice{}, err
	}
	clientUDID, err := audiobookRandomUUID()
	if err != nil {
		return fqnovelTextDevice{}, err
	}
	openRaw := make([]byte, 8)
	if _, err := rand.Read(openRaw); err != nil {
		return fqnovelTextDevice{}, err
	}
	openUDID := hex.EncodeToString(openRaw)
	now := time.Now().UnixMilli()
	header := fqnovelRegisterHeader{
		DisplayName: "番茄免费小说", UpdateVersionCode: 61732, ManifestVersionCode: 61732,
		AppVersionMinor: "6.1.7.32", Aid: 1967, Channel: "xiaomi_1967_64", Package: "com.dragon.read",
		AppVersion: "6.1.7.32", VersionCode: 61732, OS: "Android", OSVersion: "14", OSAPI: 34,
		DeviceModel: "23127PN0CC", DeviceBrand: "Xiaomi", DeviceManufacturer: "Xiaomi",
		CPUABI: "arm64-v8a", Language: "zh", Timezone: 8, Access: "wifi", Region: "CN",
		TZName: "Asia/Shanghai", TZOffset: 28800, CDID: cdid, OpenUDID: openUDID, ClientUDID: clientUDID,
		IPv6List: []string{}, SIMSerialNumber: []string{},
		OAID: fqnovelOaid{
			ReqID: oaidID, HwIDVersionCode: "0", TakeMS: "6", IsTrackLimited: "false",
			QueryTimes: "1", ID: oaidID, Time: strconv.FormatInt(now-200, 10),
		},
		OAIDMaySupport: true, ReqID: reqID, DevicePlatform: "android", GuestMode: 0,
		IsSystemApp: 0, SDKFlavor: "china", DeviceID: "0", InstallID: "0",
	}
	raw, err := json.Marshal(struct {
		MagicTag string                `json:"magic_tag"`
		Header   fqnovelRegisterHeader `json:"header"`
		GenTime  int64                 `json:"_gen_time"`
	}{"ss_app_log", header, now})
	if err != nil {
		return fqnovelTextDevice{}, err
	}
	body, err := fqnovelTTEncrypt(raw)
	if err != nil {
		return fqnovelTextDevice{}, err
	}
	sum := md5.Sum(body)
	for _, host := range []string{"https://log5-applog-lq.fqnovel.com", "https://log5-applog-lf.fqnovel.com"} {
		rawURL := host + "/service/2/device_register/?req_id=" + reqID + "&tt_data=a"
		request, err := http.NewRequestWithContext(ctx, http.MethodPost, rawURL, bytes.NewReader(body))
		if err != nil {
			continue
		}
		request.Header.Set("User-Agent", fqSignUserAgent())
		request.Header.Set("Content-Type", "application/octet-stream;tt-data=a")
		request.Header.Set("log-encode-type", "gzip")
		request.Header.Set("sdk-version", "2")
		request.Header.Set("passport-sdk-version", "5051452")
		request.Header.Set("x-vc-bdturing-sdk-version", "4.0.3.cn")
		request.Header.Set("x-ss-dp", "1967")
		request.Header.Set("x-ss-req-ticket", strconv.FormatInt(now, 10))
		request.Header.Set("X-SS-STUB", strings.ToUpper(hex.EncodeToString(sum[:])))
		response, err := fqnovelHTTPClient(downloader).Do(request)
		if err != nil {
			continue
		}
		payload, readErr := io.ReadAll(io.LimitReader(response.Body, 1<<20))
		response.Body.Close()
		if readErr != nil || response.StatusCode != http.StatusOK || len(payload) == 0 {
			continue
		}
		decoder := json.NewDecoder(bytes.NewReader(payload))
		decoder.UseNumber()
		var decoded map[string]any
		if decoder.Decode(&decoded) != nil || decoded == nil {
			continue
		}
		deviceID := audiobookResponseID(decoded, "device_id")
		installID := audiobookResponseID(decoded, "install_id")
		if deviceID == "" || installID == "" {
			continue
		}
		device := fqnovelTextDevice{
			DeviceID: deviceID, Install: installID, CDID: cdid, OpenUDID: openUDID,
		}
		for _, line := range response.Header.Values("Set-Cookie") {
			first := strings.TrimSpace(strings.SplitN(line, ";", 2)[0])
			name, value, ok := strings.Cut(first, "=")
			if !ok {
				continue
			}
			switch strings.TrimSpace(name) {
			case "ttreq":
				device.Ttreq = value
			case "store-region":
				device.StoreRegion = value
			case "store-region-src":
				device.StoreRegionSrc = value
			}
		}
		return device, nil
	}
	return fqnovelTextDevice{}, errAudiobookDeviceRegister
}

func (downloader *Downloader) fqnovelTextDevice(ctx context.Context, refresh bool) (fqnovelTextDevice, error) {
	fqnovelTextState.Lock()
	cached, at := fqnovelTextState.device, fqnovelTextState.deviceAt
	fqnovelTextState.Unlock()
	if !refresh && cached.DeviceID != "" && time.Since(at) < 12*time.Hour {
		return cached, nil
	}
	device, err := downloader.registerFqnovelTextDevice(ctx)
	if err != nil {
		return fqnovelTextDevice{}, err
	}
	fqnovelTextState.Lock()
	fqnovelTextState.device = device
	fqnovelTextState.deviceAt = time.Now()
	fqnovelTextState.Unlock()
	return device, nil
}

func (device fqnovelTextDevice) cookie() string {
	return "store-region=" + device.StoreRegion + "; store-region-src=" + device.StoreRegionSrc +
		"; install_id=" + device.Install + "; ttreq=" + device.Ttreq
}

func (downloader *Downloader) fqnovelAppRequest(ctx context.Context, method, base, path string, extra []fqSignPair, body []byte, device fqnovelTextDevice) ([]byte, error) {
	pairs := append(fqSignDeviceQueryPairs(device.DeviceID, device.Install, device.CDID, device.OpenUDID), extra...)
	hasBody := method == http.MethodPost && body != nil
	nowMillis := time.Now().UnixMilli()
	query, headers := fqSignRequest(path, pairs, nowMillis, device.DeviceID, "6.1.7.32", body, hasBody, nil)
	request, err := http.NewRequestWithContext(ctx, method, base+path+"?"+query, bytes.NewReader(body))
	if err != nil {
		return nil, err
	}
	for key, value := range headers {
		if value != "" {
			request.Header.Set(key, value)
		}
	}
	request.Header.Set("User-Agent", fqSignUserAgent())
	request.Header.Set("x-ss-dp", "1967")
	request.Header.Set("lc", "101")
	request.Header.Set("Cookie", device.cookie())
	if body != nil {
		request.Header.Set("Content-Type", "application/json; charset=UTF-8")
	}
	var rnd [4]byte
	_, _ = rand.Read(rnd[:])
	request.Header.Set("x-reading-request", strconv.FormatInt(nowMillis, 10)+"-"+strconv.FormatUint(uint64(binary.BigEndian.Uint32(rnd[:])&0x7fffffff), 10))
	response, err := fqnovelHTTPClient(downloader).Do(request)
	if err != nil {
		return nil, errors.New("无法连接番茄正文接口")
	}
	defer response.Body.Close()
	payload, err := io.ReadAll(io.LimitReader(response.Body, 8<<20))
	if err != nil {
		return nil, errors.New("番茄正文读取失败")
	}
	if response.StatusCode != http.StatusOK || len(bytes.TrimSpace(payload)) == 0 {
		return nil, fmt.Errorf("番茄正文接口返回 HTTP %d", response.StatusCode)
	}
	return payload, nil
}

func fqnovelRegisterContent(deviceID string) (string, error) {
	id, err := strconv.ParseUint(deviceID, 10, 64)
	if err != nil {
		return "", errors.New("设备号无效")
	}
	plain := make([]byte, 16)
	binary.LittleEndian.PutUint64(plain[:8], id)
	iv := make([]byte, aes.BlockSize)
	if _, err := rand.Read(iv); err != nil {
		return "", err
	}
	block, err := aes.NewCipher(fqnovelRegisterKey)
	if err != nil {
		return "", err
	}
	padded := pkcs7Pad(plain, aes.BlockSize)
	encrypted := make([]byte, len(padded))
	cipher.NewCBCEncrypter(block, iv).CryptBlocks(encrypted, padded)
	return base64.StdEncoding.EncodeToString(append(iv, encrypted...)), nil
}

func fqnovelDecrypt(key []byte, encoded string) ([]byte, error) {
	if len(key) != 16 && len(key) != 32 {
		return nil, errors.New("番茄正文密钥长度异常")
	}
	raw, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil || len(raw) <= aes.BlockSize || (len(raw)-aes.BlockSize)%aes.BlockSize != 0 {
		return nil, errors.New("番茄正文密文格式异常")
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	plain := make([]byte, len(raw)-aes.BlockSize)
	cipher.NewCBCDecrypter(block, raw[:aes.BlockSize]).CryptBlocks(plain, raw[aes.BlockSize:])
	return pkcs7Unpad(plain, aes.BlockSize)
}

func (downloader *Downloader) registerFqnovelContentKey(ctx context.Context, device fqnovelTextDevice, keyver int) ([]byte, error) {
	content, err := fqnovelRegisterContent(device.DeviceID)
	if err != nil {
		return nil, err
	}
	body := []byte(`{"content":"` + content + `","keyver":` + strconv.Itoa(keyver) + `}`)
	payload, err := downloader.fqnovelAppRequest(ctx, http.MethodPost, fqnovelTextBaseA, "/reading/crypt/registerkey", nil, body, device)
	if err != nil {
		return nil, err
	}
	var decoded struct {
		Code    int    `json:"code"`
		Message string `json:"message"`
		Msg     string `json:"msg"`
		Data    struct {
			Key    string `json:"key"`
			Keyver int    `json:"keyver"`
		} `json:"data"`
	}
	if json.Unmarshal(payload, &decoded) != nil {
		return nil, errors.New("番茄正文密钥返回格式异常")
	}
	if decoded.Code != 0 || decoded.Data.Key == "" {
		msg := firstNonEmpty(decoded.Message, decoded.Msg)
		if msg != "" {
			return nil, fmt.Errorf("番茄正文密钥注册失败（code=%d：%s）", decoded.Code, msg)
		}
		return nil, fmt.Errorf("番茄正文密钥注册失败（code=%d）", decoded.Code)
	}
	key, err := fqnovelDecrypt(fqnovelRegisterKey, decoded.Data.Key)
	if err != nil || (len(key) != 16 && len(key) != 32) {
		return nil, errors.New("番茄正文密钥无法解开")
	}
	fqnovelTextState.Lock()
	fqnovelTextState.key = fqnovelKeyEntry{device: device.DeviceID, key: key, keyver: decoded.Data.Keyver, at: time.Now()}
	fqnovelTextState.Unlock()
	return key, nil
}

func (downloader *Downloader) fqnovelContentKey(ctx context.Context, device fqnovelTextDevice, version int, force bool) ([]byte, error) {
	fqnovelTextState.Lock()
	cached := fqnovelTextState.key
	fqnovelTextState.Unlock()
	if !force && len(cached.key) > 0 && cached.device == device.DeviceID &&
		(version == 0 || version == cached.keyver) && time.Since(cached.at) < 6*time.Hour {
		return cached.key, nil
	}
	key, err := downloader.registerFqnovelContentKey(ctx, device, 0)
	if err != nil && version != 0 {
		key, err = downloader.registerFqnovelContentKey(ctx, device, version)
	}
	if err != nil {
		return nil, err
	}
	return key, nil
}

type fqnovelFullResponse struct {
	Code    int    `json:"code"`
	Message string `json:"message"`
	Msg     string `json:"msg"`
	Data    struct {
		Content        string `json:"content"`
		CryptStatus    int    `json:"crypt_status"`
		CompressStatus int    `json:"compress_status"`
		KeyVersion     int    `json:"key_version"`
	} `json:"data"`
}

func (downloader *Downloader) fetchAudiobookText(ctx context.Context, bookID, itemID string) ([]AudiobookParagraph, error) {
	itemID = strings.TrimSpace(itemID)
	bookID = strings.TrimSpace(bookID)
	if !hongguoNumericID.MatchString(itemID) {
		return nil, errors.New("听书章节无效")
	}
	device, err := downloader.fqnovelTextDevice(ctx, false)
	if err != nil {
		return nil, err
	}
	extra := []fqSignPair{}
	if bookID != "" {
		extra = append(extra, fqSignPair{"book_id", bookID})
	}
	extra = append(extra, fqSignPair{"item_id", itemID})
	targets := []string{"/reading/reader/full/v", "/reading/reader/full/v1/"}
	key, err := downloader.fqnovelContentKey(ctx, device, 0, false)
	if err != nil {
		return nil, err
	}
	var lastErr error
	refreshedKey := false
	refreshedDevice := false
	for attempt := 0; attempt < 6; attempt++ {
		path := targets[0]
		if attempt%2 == 1 {
			path = targets[1]
		}
		payload, reqErr := downloader.fqnovelAppRequest(ctx, http.MethodGet, fqnovelTextBaseA, path, extra, nil, device)
		if reqErr != nil {
			lastErr = reqErr
			continue
		}
		var decoded fqnovelFullResponse
		if json.Unmarshal(payload, &decoded) != nil {
			lastErr = errors.New("番茄正文返回格式异常")
			continue
		}
		if decoded.Code != 0 {
			msg := firstNonEmpty(decoded.Message, decoded.Msg)
			if msg != "" {
				lastErr = fmt.Errorf("番茄正文接口返回错误（code=%d：%s）", decoded.Code, msg)
			} else {
				lastErr = fmt.Errorf("番茄正文接口返回错误（code=%d）", decoded.Code)
			}
			continue
		}
		if decoded.Data.CryptStatus == 2 && !refreshedKey {
			refreshedKey = true
			key, err = downloader.fqnovelContentKey(ctx, device, decoded.Data.KeyVersion, true)
			if err != nil {
				lastErr = err
				return nil, err
			}
			continue
		}
		content := decoded.Data.Content
		if content == "" || content == "Invalid" {
			lastErr = errors.New("这一章暂时没有原文")
			continue
		}
		plain, decErr := fqnovelDecrypt(key, content)
		if decErr != nil {
			lastErr = errors.New("番茄正文解密失败")
			if !refreshedKey {
				refreshedKey = true
				if nextKey, keyErr := downloader.fqnovelContentKey(ctx, device, decoded.Data.KeyVersion, true); keyErr == nil {
					key = nextKey
				}
			} else if !refreshedDevice {
				refreshedDevice = true
				refreshedKey = false
				if nextDevice, devErr := downloader.fqnovelTextDevice(ctx, true); devErr == nil {
					device = nextDevice
					if nextKey, keyErr := downloader.fqnovelContentKey(ctx, device, 0, true); keyErr == nil {
						key = nextKey
					}
				}
			}
			continue
		}
		if len(plain) >= 2 && plain[0] == 0x1f && plain[1] == 0x8b {
			if unzipped, err := gzip.NewReader(bytes.NewReader(plain)); err == nil {
				if data, err := io.ReadAll(io.LimitReader(unzipped, 8<<20)); err == nil {
					plain = data
				}
				unzipped.Close()
			}
		}
		paragraphs := parseAudiobookText(string(plain))
		if len(paragraphs) == 0 {
			lastErr = errors.New("这一章暂时没有原文")
			continue
		}
		return paragraphs, nil
	}
	if lastErr != nil {
		return nil, lastErr
	}
	return nil, errors.New("这一章暂时没有原文")
}

var (
	audiobookParagraphPattern = regexp.MustCompile(`(?s)<p\b[^>]*>(.*?)</p>`)
	audiobookSpanPattern      = regexp.MustCompile(`(?s)<span\b[^>]*?start_time=["']?(\d+)["']?[^>]*>(.*?)</span>`)
	audiobookTagPattern       = regexp.MustCompile(`(?s)<[^>]+>`)
	audiobookCommentPattern   = regexp.MustCompile(`(?s)\{!--.*?--\}|<!--.*?-->`)
)

func audiobookPlain(raw string) string {
	clean := audiobookCommentPattern.ReplaceAllString(raw, "")
	return strings.TrimSpace(html.UnescapeString(audiobookTagPattern.ReplaceAllString(clean, "")))
}

func parseAudiobookText(document string) []AudiobookParagraph {
	var paragraphs []AudiobookParagraph
	for _, match := range audiobookParagraphPattern.FindAllStringSubmatch(document, -1) {
		inner := audiobookCommentPattern.ReplaceAllString(match[1], "")
		paragraph := AudiobookParagraph{Start: -1}
		for _, span := range audiobookSpanPattern.FindAllStringSubmatch(inner, -1) {
			text := audiobookPlain(span[2])
			if text == "" {
				continue
			}
			ms, _ := strconv.ParseInt(span[1], 10, 64)
			paragraph.Segments = append(paragraph.Segments, AudiobookSegment{Text: text, Start: float64(ms) / 1000})
		}
		if len(paragraph.Segments) > 0 {
			var text strings.Builder
			for _, segment := range paragraph.Segments {
				text.WriteString(segment.Text)
			}
			paragraph.Text = text.String()
			paragraph.Start = paragraph.Segments[0].Start
		} else {
			paragraph.Text = audiobookPlain(inner)
		}
		if paragraph.Text != "" {
			paragraphs = append(paragraphs, paragraph)
		}
	}
	if len(paragraphs) == 0 {
		if plain := audiobookPlain(document); plain != "" {
			return []AudiobookParagraph{{Text: plain, Start: -1}}
		}
	}
	return paragraphs
}
