package main

import (
	"bufio"
	"bytes"
	"embed"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"image"
	"image/jpeg"
	"io"
	"io/fs"
	"log"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"duanjuapp/native/core"

	_ "github.com/nathanstitt/omnidoc/pkg/heif"
)

var (
	editionSlug = "guoapp"
	appVersion  = "dev"
	// 构建时由 scripts/build_web.py 通过 -ldflags -X 写入的官方源签名参数。
	// 本地服务版不落盘 signing.json，也不在网页上暴露密钥。
	builtInSigningID       = ""
	builtInSigningMaterial = ""
)

// 名称由 slug 推导，避免通过 -X 传入中文在 Windows 上被系统编码破坏。
// 本地服务版与 App 同名，只有一个版本，不再分「红果鉴 / 真果鉴」。
func editionName() string {
	return "小果影视"
}

//go:embed web
var webAssets embed.FS

var mediaPort atomic.Value

var localMediaAddress = regexp.MustCompile(`http://(?:127\.0\.0\.1|localhost|\[::1\]):(\d+)/`)

// 站源 ID → 显示名，同时决定 /api/sources 下拉框的顺序：红果在前，
// 与网页端 state.source 的默认站源一致。名称与 Flutter 端保持一致；后续顺序
// 不必与 SourceSite.allValues 逐一对应。
// （Flutter 端已无 SourceSite.defaultSource 这个概念，默认站源由核心的注册
// 顺序决定，别再照这个名字去找。）
var sourceNames = []struct {
	ID   string
	Name string
}{
	{"hongguo", "红果"},
	{"fanqie", "番茄"},
	{"ikanbot", "爱看机器人"},
	{"a123", "A123"},
	{"hanxiaoquan", "韩小圈"},
	{"guipian", "鬼片"},
	{"huangdou", "黄豆"},
	{"huangju", "剧果"},
	{"yeguo", "野果"},
	{"dsd", "帝果"},
	{"xchina", "XChina"},
	{"theporny", "Theporny"},
	{"huangguo-video", "黄果视频"},
	{"huangguoai", "黄果 AI"},
	{"cloudfront", "黄果旧版"},
	{"fanguo", "饭果"},
	{"huaguo", "花果"},
	{"wangguo", "网果"},
	{"jinguo", "禁果"},
	{"jinguoduanju", "禁果短剧"},
	{"beabox", "笔盒"},
	{"sorani", "青空"},
}

var lastSequence atomic.Int64

func nextSequence() int64 {
	now := time.Now().UnixNano()
	for {
		last := lastSequence.Load()
		next := now
		if next <= last {
			next = last + 1
		}
		if lastSequence.CompareAndSwap(last, next) {
			return next
		}
	}
}

func writeJSON(writer http.ResponseWriter, value any) {
	body, err := json.Marshal(value)
	if err != nil {
		http.Error(writer, "响应编码失败", http.StatusInternalServerError)
		return
	}
	writer.Header().Set("Content-Type", "application/json; charset=utf-8")
	writer.Header().Set("Cache-Control", "no-store")
	_, _ = writer.Write(body)
}

func handleRequest(writer http.ResponseWriter, request *http.Request) {
	if request.Method != http.MethodPost {
		http.Error(writer, "只接受 POST 请求", http.StatusMethodNotAllowed)
		return
	}
	body, err := io.ReadAll(io.LimitReader(request.Body, 1<<20))
	if err != nil {
		http.Error(writer, "读取请求失败", http.StatusBadRequest)
		return
	}
	decoder := json.NewDecoder(bytes.NewReader(body))
	decoder.UseNumber()
	payload := map[string]any{}
	if decoder.Decode(&payload) != nil {
		http.Error(writer, "请求不是合法 JSON", http.StatusBadRequest)
		return
	}
	// 播放解析要求 sequence 严格递增，由服务端统一分配，浏览器不需要关心。
	switch payload["action"] {
	case "resolve", "fallback", "selectRoute":
		payload["sequence"] = json.Number(strconv.FormatInt(nextSequence(), 10))
	}
	encoded, err := json.Marshal(payload)
	if err != nil {
		http.Error(writer, "请求编码失败", http.StatusBadRequest)
		return
	}
	reply := rewriteLocalMedia(core.NativeRequest(string(encoded)))
	// 顶栏「清理缓存」：核心只认识数据目录里的缓存，转码产物在系统临时目录，
	// 这里把两边合并成一份结果，避免统计永远是 0。
	switch payload["action"] {
	case "cacheInfo":
		reply = mergeTranscodeCache(reply, false)
	case "clearCache":
		reply = mergeTranscodeCache(reply, true)
	}
	writer.Header().Set("Content-Type", "application/json; charset=utf-8")
	writer.Header().Set("Cache-Control", "no-store")
	_, _ = io.WriteString(writer, reply)
}

// 本机播放服务永远在 127.0.0.1，代理设置只会碍事。
var localTransport = &http.Transport{Proxy: nil, DialContext: (&net.Dialer{Timeout: 15 * time.Second}).DialContext}

func handleMedia(writer http.ResponseWriter, request *http.Request) {
	port, _ := mediaPort.Load().(string)
	if port == "" {
		http.Error(writer, "还没有正在播放的节目", http.StatusNotFound)
		return
	}
	if request.URL.Path == "/api/media" || request.URL.Path == "/api/media/" {
		http.Error(writer, "媒体地址无效", http.StatusNotFound)
		return
	}
	proxy := &httputil.ReverseProxy{
		Transport: localTransport,
		Director: func(outgoing *http.Request) {
			outgoing.URL.Scheme = "http"
			outgoing.URL.Host = net.JoinHostPort("127.0.0.1", port)
			outgoing.URL.Path = strings.TrimPrefix(outgoing.URL.Path, "/api/media")
			outgoing.Host = outgoing.URL.Host
		},
		ModifyResponse: func(response *http.Response) error {
			if !strings.Contains(response.Header.Get("Content-Type"), "mpegurl") ||
				response.StatusCode != http.StatusOK || response.Body == nil {
				return nil
			}
			body, err := io.ReadAll(response.Body)
			_ = response.Body.Close()
			if err != nil {
				return err
			}
			// 播放列表里的地址指向本机播放服务，局域网设备无法访问，改写成经由本服务转发。
			for _, prefix := range []string{"http://127.0.0.1:" + port + "/", "http://localhost:" + port + "/"} {
				body = []byte(strings.ReplaceAll(string(body), prefix, "/api/media/"))
			}
			response.Body = io.NopCloser(bytes.NewReader(body))
			response.ContentLength = int64(len(body))
			response.Header.Set("Content-Length", strconv.Itoa(len(body)))
			response.Header.Del("Content-Encoding")
			return nil
		},
	}
	proxy.ServeHTTP(writer, request)
}

// rewriteLocalMedia 把核心返回的 127.0.0.1 播放地址改写成经由本服务转发的相对路径，
// 这样本机与局域网设备用的是同一个地址。
func rewriteLocalMedia(reply string) string {
	match := localMediaAddress.FindStringSubmatch(reply)
	if match == nil {
		return reply
	}
	mediaPort.Store(match[1])
	for _, prefix := range []string{
		"http://127.0.0.1:" + match[1] + "/",
		"http://localhost:" + match[1] + "/",
	} {
		reply = strings.ReplaceAll(reply, prefix, "/api/media/")
	}
	return reply
}

type playPlan struct {
	URL           string `json:"url"`
	Quality       int    `json:"quality"`
	Qualities     []int  `json:"qualities"`
	RouteIndex    int    `json:"routeIndex"`
	RouteCount    int    `json:"routeCount"`
	DecryptionKey string `json:"decryptionKey"`
	Session       string `json:"session"`
	// Verify 非空表示这一集要先用浏览器完成验证；值是短链地址。
	Verify string `json:"verify"`
}

type playReply struct {
	OK    bool     `json:"ok"`
	Error string   `json:"error"`
	Data  playPlan `json:"data"`
}

// pickQuality 默认取 480P：够清晰，转码压力也可控。
func pickQuality(qualities []int, wanted int) int {
	if len(qualities) == 0 {
		return 0
	}
	best := 0
	for _, value := range qualities {
		if value == wanted {
			return value
		}
		if best == 0 {
			best = value
			continue
		}
		if abs(value-wanted) < abs(best-wanted) {
			best = value
		}
	}
	return best
}

func abs(value int) int {
	if value < 0 {
		return -value
	}
	return value
}

// nextAvailablePort 从 start 起依次尝试监听，返回第一个可用的端口号（探测后立即释放）。
// 供「默认端口被占用」时自动顺延使用，避免直接崩溃。
func nextAvailablePort(host string, start int) (int, error) {
	for candidate := start; candidate <= 65535; candidate++ {
		listener, err := net.Listen("tcp", net.JoinHostPort(host, strconv.Itoa(candidate)))
		if err == nil {
			_ = listener.Close()
			return candidate, nil
		}
		var opErr *net.OpError
		if !errors.As(err, &opErr) {
			// 非「地址被占用」类错误（如权限不足）无从顺延，直接上抛。
			return 0, err
		}
	}
	return 0, errors.New("1-65535 范围内未找到可用端口")
}

// probeCodec 只抓文件头 64KB 判断编码/加密。多数站源的 moov 在头部即可判定；
// 取不到（moov 在尾部或源不支持 Range）就退回按「可直连」处理，加密判断另由
// resolve 带回的解密密钥兜底（红果等 CENC 源）。小数据 + 短超时，降低播放页
// 打开时的阻塞耗时。
func probeCodec(rawURL string) (encrypted bool, hevc bool) {
	return probeCodecWithHeaders(rawURL, nil)
}

// probeCodecWithHeaders 与 probeCodec 相同，额外带上脚本源要求的 UA / Referer。
// 脚本源（如红果）的 CDN 会校验 User-Agent，不带头的探测会被 403 掉，
// 从而漏判 HEVC / 加密，最终把浏览器播不了的片源当直链返回。
func probeCodecWithHeaders(rawURL string, headers map[string]string) (encrypted bool, hevc bool) {
	client := &http.Client{Transport: localTransport, Timeout: 10 * time.Second}
	request, err := http.NewRequest(http.MethodGet, rawURL, nil)
	if err != nil {
		return false, false
	}
	request.Header.Set("Range", "bytes=0-65535") // 只取前 64KB
	for name, value := range headers {
		name = strings.TrimSpace(name)
		value = strings.TrimSpace(value)
		if name == "" || value == "" {
			continue
		}
		request.Header.Set(name, value)
	}
	response, err := client.Do(request)
	if err != nil {
		return false, false
	}
	defer response.Body.Close()
	head, err := io.ReadAll(io.LimitReader(response.Body, 64<<10))
	if err != nil {
		return false, false
	}
	encrypted = bytes.Contains(head, []byte("encv")) || bytes.Contains(head, []byte("enca"))
	hevc = bytes.Contains(head, []byte("hvc1")) ||
		bytes.Contains(head, []byte("hev1")) ||
		bytes.Contains(head, []byte("hvcC"))
	return encrypted, hevc
}

func handlePlay(writer http.ResponseWriter, request *http.Request) {
	if request.Method != http.MethodPost {
		http.Error(writer, "只接受 POST 请求", http.StatusMethodNotAllowed)
		return
	}
	body, err := io.ReadAll(io.LimitReader(request.Body, 1<<20))
	if err != nil {
		http.Error(writer, "读取请求失败", http.StatusBadRequest)
		return
	}
	payload := map[string]any{}
	if json.Unmarshal(body, &payload) != nil {
		http.Error(writer, "请求不是合法 JSON", http.StatusBadRequest)
		return
	}
	dramaID, _ := payload["id"].(string)
	if dramaID == "" {
		if nested, ok := payload["drama"].(map[string]any); ok {
			dramaID, _ = nested["id"].(string)
		}
	}
	index := 0
	if value, ok := payload["index"].(float64); ok {
		index = int(value)
	}
	quality := 0
	if value, ok := payload["quality"].(float64); ok {
		quality = int(value)
	}
	route := 0
	if value, ok := payload["route"].(float64); ok {
		route = int(value)
	}
	force, _ := payload["force"].(bool)
	if quality <= 0 {
		quality = 480
	}
	if route < 0 {
		route = 0
	}

	// 先按默认画质探一次，拿到可选画质后再挑目标画质重新解析。
	probe := map[string]any{}
	for key, value := range payload {
		if key == "quality" || key == "route" || key == "force" || key == "action" {
			continue
		}
		probe[key] = value
	}
	probe["action"] = "resolve"
	probe["route"] = route
	probe["sequence"] = json.Number(strconv.FormatInt(nextSequence(), 10))
	encoded, err := json.Marshal(probe)
	if err != nil {
		http.Error(writer, "请求编码失败", http.StatusBadRequest)
		return
	}
	first := playReply{}
	if err := json.Unmarshal([]byte(core.NativeRequest(string(encoded))), &first); err != nil || !first.OK {
		message := first.Error
		if message == "" {
			message = "解析播放地址失败"
		}
		writeJSON(writer, map[string]any{"ok": false, "error": message})
		return
	}
	// 需要浏览器验证时直接回给前端：本地服务版跑在浏览器里，由前端开窗口
	// 走完挑战，再把落地地址带回重新解析。这里不做画质探测与编码嗅探。
	if first.Data.Verify != "" {
		writeJSON(writer, map[string]any{"ok": true, "data": map[string]any{
			"verify": first.Data.Verify, "mode": "verify",
		}})
		return
	}
	wanted := pickQuality(first.Data.Qualities, quality)
	// 并发探测：拿到首次 resolve 的媒体 URL 后立刻起一个后台 goroutine 预探编码
	// （64KB、10s），与下方「可能的二次画质解析」重叠执行，避免把嗅探串行堆在
	// 播放页关键路径上。结果走带缓冲 channel，即使最终 URL 变了被丢弃也不泄漏、
	// 不阻塞；加密与否另有 resolve 带回的解密密钥（CENCKey）兜底。
	type codecProbe struct {
		enc  bool
		hevc bool
	}
	probedURL := first.Data.URL
	probeCh := make(chan codecProbe, 1)
	go func() {
		enc, hevc := probeCodec(probedURL)
		probeCh <- codecProbe{enc, hevc}
	}()
	if wanted != 0 && wanted != first.Data.Quality {
		probe["quality"] = wanted
		probe["sequence"] = json.Number(strconv.FormatInt(nextSequence(), 10))
		if encoded, err = json.Marshal(probe); err == nil {
			var second playReply
			if json.Unmarshal([]byte(core.NativeRequest(string(encoded))), &second) == nil && second.OK {
				first = second
			}
		}
	}

	plan := first.Data
	rawURL := plan.URL
	mediaURL := rewriteLocalMedia(rawURL)
	encryptedKey := plan.DecryptionKey
	var detectedEncrypted, hevc bool
	if rawURL != probedURL {
		// 最终 URL 与预探 URL 不同（换了画质）：直接对最终 URL 再探一次（廉价 64KB）。
		// 后台那次结果留在缓冲里丢弃即可，无需等待。
		detectedEncrypted, hevc = probeCodec(rawURL)
	} else {
		// 复用与二次解析并行的那次预探结果。
		result := <-probeCh
		detectedEncrypted, hevc = result.enc, result.hevc
	}
	encrypted := encryptedKey != "" || detectedEncrypted

	answer := map[string]any{
		"url":        mediaURL,
		"quality":    plan.Quality,
		"qualities":  plan.Qualities,
		"routeIndex": plan.RouteIndex,
		"routeCount": plan.RouteCount,
		"encrypted":  encrypted,
		"hevc":       hevc,
		"ffmpeg":     ffmpegPath() != "",
		"mode":       "direct",
	}
	binary := ffmpegPath()
	if binary != "" && (encrypted || hevc || force) {
		key := jobKey(dramaID, strconv.Itoa(index), strconv.Itoa(wanted), strconv.Itoa(route), encryptedKey)
		job, err := transcoder.start(key, rawURL, encryptedKey)
		if err == nil {
			ready, failure := transcoder.wait(job)
			if ready {
				answer["mode"] = "hls"
				answer["url"] = "/api/live/" + key + "/index.m3u8"
				answer["transcoding"] = !job.isFinished()
			} else if failure != "" {
				answer["message"] = "转码失败：" + failure
			} else {
				// ffmpeg 还在准备第一个分片，让播放器自己重试。
				answer["mode"] = "hls"
				answer["url"] = "/api/live/" + key + "/index.m3u8"
				answer["transcoding"] = true
			}
		} else {
			answer["message"] = err.Error()
		}
	} else if binary == "" && (encrypted || hevc) {
		answer["message"] = "需要 ffmpeg 转码"
	}
	writeJSON(writer, map[string]any{"ok": true, "data": answer})
}

// livePlaylistWait 是 /api/live 清单请求最多等转码产出的时长。播放器
// （hls.js）只请求一次就会判死，这里替它等，等不到再报错。
var livePlaylistWait = 45 * time.Second

func handleLive(writer http.ResponseWriter, request *http.Request) {
	rest := strings.Trim(strings.TrimPrefix(request.URL.Path, "/api/live/"), "/")
	parts := strings.SplitN(rest, "/", 2)
	if len(parts) != 2 || parts[0] == "" || parts[1] == "" {
		http.NotFound(writer, request)
		return
	}
	job := transcoder.get(parts[0])
	if job == nil {
		http.NotFound(writer, request)
		return
	}
	// 转码刚启动时清单还没写出来：长轮询等一会儿再回，别让 hls.js 拿到
	// 404（manifestLoadError）或空清单（levelEmptyError）。红果这类加密片源
	// 首包常要一两秒，播放器一次拿不到内容就判播放失败。
	if strings.HasSuffix(strings.ToLower(parts[1]), ".m3u8") {
		deadline := time.Now().Add(livePlaylistWait)
		for !job.ready() && !job.isFinished() && time.Now().Before(deadline) {
			time.Sleep(250 * time.Millisecond)
		}
		if !job.ready() {
			if job.isFinished() {
				http.Error(writer, "转码失败", http.StatusBadGateway)
			} else {
				http.Error(writer, "转码未就绪", http.StatusGatewayTimeout)
			}
			return
		}
	}
	target := filepath.Clean(filepath.Join(job.dir, filepath.FromSlash(parts[1])))
	if target != job.dir && !strings.HasPrefix(target, job.dir+string(filepath.Separator)) {
		http.NotFound(writer, request)
		return
	}
	// 明确给出类型，免得依赖系统 mime 表（.ts 在部分系统上会被识别错）。
	switch strings.ToLower(filepath.Ext(target)) {
	case ".m3u8":
		writer.Header().Set("Content-Type", "application/vnd.apple.mpegurl")
	case ".ts", ".m4s":
		writer.Header().Set("Content-Type", "video/mp2t")
	case ".mp4":
		writer.Header().Set("Content-Type", "video/mp4")
	}
	writer.Header().Set("Cache-Control", "no-store")
	http.ServeFile(writer, request, target)
}

// 封面转换串行执行：单张转换只需几十毫秒，串行足以撑住本地页面的并发。
var coverConvert sync.Mutex

// convertHEIC 把核心缓存的 HEIC 封面转码为浏览器可显示的 JPEG，
// 结果与 Flutter 端 CoverDecoder 一样缓存在 covers 目录的 compatible-v1 下。
func convertHEIC(path string) (string, error) {
	info, err := os.Stat(path)
	if err != nil || !info.Mode().IsRegular() {
		return "", errors.New("封面缓存文件不存在")
	}
	base := strings.TrimSuffix(filepath.Base(path), filepath.Ext(path))
	directory := filepath.Join(filepath.Dir(path), "compatible-v1")
	target := filepath.Join(directory, fmt.Sprintf("%s-%d-%d.jpg", base, info.ModTime().UnixNano(), info.Size()))
	if stat, err := os.Stat(target); err == nil && stat.Mode().IsRegular() && stat.Size() > 4 {
		return target, nil
	}
	coverConvert.Lock()
	defer coverConvert.Unlock()
	if stat, err := os.Stat(target); err == nil && stat.Mode().IsRegular() && stat.Size() > 4 {
		return target, nil
	}
	source, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer source.Close()
	// 解码器遇到异常数据可能 panic，兜底成普通错误让页面回退到占位图。
	defer func() {
		if recover() != nil {
			err = errors.New("封面解码失败")
		}
	}()
	decoded, _, err := image.Decode(source)
	if err != nil {
		return "", err
	}
	buffered := new(bytes.Buffer)
	if err := jpeg.Encode(buffered, decoded, &jpeg.Options{Quality: 82}); err != nil {
		return "", err
	}
	if err := os.MkdirAll(directory, 0o755); err != nil {
		return "", err
	}
	part := target + ".part"
	if err := os.WriteFile(part, buffered.Bytes(), 0o644); err != nil {
		return "", err
	}
	if err := os.Rename(part, target); err != nil {
		_ = os.Remove(part)
		return "", err
	}
	return target, nil
}

func handleCover(writer http.ResponseWriter, request *http.Request) {
	id := strings.TrimSpace(request.URL.Query().Get("id"))
	if id == "" {
		http.Error(writer, "缺少剧集 id", http.StatusBadRequest)
		return
	}
	drama := map[string]any{"id": id}
	if source := strings.TrimSpace(request.URL.Query().Get("source")); source != "" {
		drama["source"] = source
	}
	if cover := strings.TrimSpace(request.URL.Query().Get("u")); cover != "" {
		parsed, err := url.Parse(cover)
		if err != nil || (parsed.Scheme != "http" && parsed.Scheme != "https") {
			http.Error(writer, "封面地址无效", http.StatusBadRequest)
			return
		}
		drama["cover"] = cover
	}
	encoded, err := json.Marshal(map[string]any{"action": "cover", "drama": drama})
	if err != nil {
		http.Error(writer, "请求编码失败", http.StatusInternalServerError)
		return
	}
	reply := struct {
		OK   bool `json:"ok"`
		Data struct {
			Path string `json:"path"`
			HEIC bool   `json:"heic"`
		} `json:"data"`
		Error string `json:"error"`
	}{}
	if err := json.Unmarshal([]byte(core.NativeRequest(string(encoded))), &reply); err != nil || !reply.OK || reply.Data.Path == "" {
		http.Error(writer, "封面暂不可用", http.StatusNotFound)
		return
	}
	path := reply.Data.Path
	if reply.Data.HEIC {
		converted, err := convertHEIC(path)
		if err == nil {
			path = converted
		}
	}
	file, err := os.Open(path)
	if err != nil {
		http.Error(writer, "封面暂不可用", http.StatusNotFound)
		return
	}
	defer file.Close()
	head := make([]byte, 512)
	count, _ := io.ReadFull(file, head)
	contentType := "application/octet-stream"
	if count > 0 {
		if detected := http.DetectContentType(head[:count]); detected != "" {
			contentType = detected
		}
	}
	writer.Header().Set("Content-Type", contentType)
	writer.Header().Set("Cache-Control", "public, max-age=86400")
	if _, err := file.Seek(0, io.SeekStart); err == nil {
		_, _ = io.Copy(writer, file)
	} else {
		_, _ = writer.Write(head[:count])
	}
}

func handleSources(writer http.ResponseWriter, request *http.Request) {
	// 返回全部可用站源并附带 visible 标记：首页下拉框只显示开启的站源，
	// 但前端仍保留完整站源名称映射，供收藏夹/播放记录标注隐藏站源的条目。
	items := []map[string]any{}
	for _, source := range sourceNames {
		if sourceAvailable(source.ID) {
			group, groupName := sourceGroupOf(source.ID)
			items = append(items, map[string]any{
				"id": source.ID, "name": source.Name, "visible": !isSourceHidden(source.ID),
				"group": group, "groupName": groupName,
			})
		}
	}
	// 并入以新契约（core.Register）编入、但未列进静态表的站源：
	// 以后新增外置源不必逐个改 sourceNames，注册了就能出现在下拉框。
	// 站源模块也走这条路注册，但它们由下面统一的模块分支加入，这里先跳过，
	// 否则同一个源会出现两条。
	moduleSources := moduleSourceNames()
	known := map[string]bool{}
	for _, source := range sourceNames {
		known[source.ID] = true
	}
	for _, descriptor := range core.RegisteredSources() {
		if descriptor.ID == "" || known[descriptor.ID] {
			continue
		}
		if _, isModule := moduleSources[descriptor.ID]; isModule {
			continue
		}
		known[descriptor.ID] = true
		if !sourceAvailable(descriptor.ID) {
			continue
		}
		name := descriptor.Name
		if name == "" {
			name = descriptor.ID
		}
		items = append(items, map[string]any{
			"id": descriptor.ID, "name": name, "visible": !isSourceHidden(descriptor.ID),
			"group": descriptor.Group, "groupName": descriptor.GroupName,
		})
	}
	// 并入用户自定义的 maccms 站源，使其出现在站源下拉框。
	// 核心返回的是 {"ok":true,"data":{"items":[...]}} 信封，必须从 data 里取。
	var customReply struct {
		OK   bool `json:"ok"`
		Data struct {
			Items []map[string]string `json:"items"`
		} `json:"data"`
	}
	if json.Unmarshal([]byte(core.NativeRequest(`{"action":"customSources"}`)), &customReply) == nil && customReply.OK {
		for _, custom := range customReply.Data.Items {
			if sourceAvailable(custom["id"]) {
				items = append(items, map[string]any{
					"id": custom["id"], "name": custom["name"], "visible": !isSourceHidden(custom["id"]),
				})
			}
		}
	}
	// 并入站源模块提供的站源，使装上的模块也能在下拉框里切换。
	//
	// 模块注册的站源 ID 就是模块标识，很可能与静态表里的 id 同一个（模块商店里
	// 的 hongguo、ikanbot 之类就是照这些 id 命名的）。那种情况上面的静态表循环
	// 已经把它加进来了，而且用的是表里的规范名，这里必须跳过，否则同一个源会
	// 出现两条。表里没有的 id 才用模块自己声明的名字。
	for source, name := range moduleSources {
		if known[source] {
			continue
		}
		if sourceAvailable(source) {
			items = append(items, map[string]any{
				"id": source, "name": name, "visible": !isSourceHidden(source),
			})
		}
	}
	// 统一按「先中文（拼音序）后字母序」排列，供前端下拉框与源显示列表展示。
	sort.SliceStable(items, func(i, j int) bool {
		return core.CompareSourceNames(items[i]["name"].(string), items[j]["name"].(string)) < 0
	})
	writeJSON(writer, map[string]any{"items": items})
}

// sourceGroupOf 返回静态站源表里某个源的分组。与 App 端 SourceSite 的分组一致：
// 黄果系三个源归到 huangguo 组，其余各自独立（返回空串表示不分组）。
func sourceGroupOf(id string) (string, string) {
	switch id {
	case "huangguo-video", "huangguoai", "cloudfront":
		return "huangguo", "黄果"
	}
	return "", ""
}

func sourceAvailable(source string) bool { // 自定义源（custom: 前缀）不在注册表里，问 core 会得到「不可用」。能出现在
	// customSources 列表里的自定义源本身就已经登记成功，这里直接放行。
	if strings.HasPrefix(strings.ToLower(strings.TrimSpace(source)), "custom:") {
		return true
	}
	// 其余站源问核心的 sourceStatus：授权阶段用 nativeSourceAvailable 卡过一道，
	// 未编入当前构建的源会返回 ok=false，可用时 ok=true。
	encoded, err := json.Marshal(map[string]any{"action": "sourceStatus", "source": source})
	if err != nil {
		return false
	}
	answer := struct {
		OK bool `json:"ok"`
	}{}
	return json.Unmarshal([]byte(core.NativeRequest(string(encoded))), &answer) == nil && answer.OK
}

// customSourceRecords 返回引擎中全部自定义 maccms 站源。
// 核心响应是 {"ok":true,"data":{"items":[...]}} 信封，必须从 data 里取 items。
func customSourceRecords() []map[string]any {
	var reply struct {
		OK   bool `json:"ok"`
		Data struct {
			Items []map[string]any `json:"items"`
		} `json:"data"`
	}
	if json.Unmarshal([]byte(core.NativeRequest(`{"action":"customSources"}`)), &reply) != nil || !reply.OK {
		return []map[string]any{}
	}
	return reply.Data.Items
}

// customSourceAction 新增或更新自定义源。核心记录放在 data 字段；失败时
// 返回核心的真实错误（如"该网址已存在"），供前端原样展示而不是被当成乱码。
// kind 为源类型：web / json / 空=自动（核心侧据此走直连 API 或先探测再兜底）。
func customSourceAction(action, id, name, base, rule, kind string) (map[string]any, error) {
	payload := map[string]any{"action": action, "name": name, "base": base, "rule": rule}
	if kind != "" {
		payload["kind"] = kind
	}
	if id != "" {
		payload["source"] = id
	}
	encoded, err := json.Marshal(payload)
	if err != nil {
		return nil, err
	}
	var reply struct {
		OK    bool           `json:"ok"`
		Data  map[string]any `json:"data"`
		Error string         `json:"error"`
	}
	if err := json.Unmarshal([]byte(core.NativeRequest(string(encoded))), &reply); err != nil {
		return nil, errors.New("核心响应无法解析")
	}
	if !reply.OK || reply.Data == nil || reply.Data["id"] == nil {
		message := strings.TrimSpace(reply.Error)
		if message == "" {
			message = "操作失败"
		}
		return nil, errors.New(message)
	}
	return reply.Data, nil
}

// customSourceDelete 删除自定义源，返回核心的真实错误信息。
func customSourceDelete(id string) error {
	var reply struct {
		OK    bool   `json:"ok"`
		Error string `json:"error"`
	}
	if err := json.Unmarshal([]byte(core.NativeRequest(`{"action":"removeCustomSource","source":`+quoteJSON(id)+`}`)), &reply); err != nil {
		return errors.New("核心响应无法解析")
	}
	if !reply.OK {
		message := strings.TrimSpace(reply.Error)
		if message == "" {
			message = "删除失败"
		}
		return errors.New(message)
	}
	return nil
}

func quoteJSON(value string) string {
	encoded, _ := json.Marshal(value)
	return string(encoded)
}

// customSourceExport 导出自定义源为 JSON 文本（含 XBPQ 规则原文）。
// ids 为空表示导出全部；非空时只导出这些源（本地服务版的「单条导出」）。
func customSourceExport(ids []string) (string, string, error) {
	var reply struct {
		OK   bool `json:"ok"`
		Data struct {
			Content  string `json:"content"`
			Filename string `json:"filename"`
		} `json:"data"`
		Error string `json:"error"`
	}
	request, err := json.Marshal(map[string]any{"action": "exportCustomSources", "ids": ids})
	if err != nil {
		return "", "", err
	}
	if err := json.Unmarshal([]byte(core.NativeRequest(string(request))), &reply); err != nil || !reply.OK {
		message := strings.TrimSpace(reply.Error)
		if message == "" {
			message = "导出失败"
		}
		return "", "", errors.New(message)
	}
	filename := strings.TrimSpace(reply.Data.Filename)
	if filename == "" {
		filename = "duanju-custom-sources.json"
	}
	return reply.Data.Content, filename, nil
}

// customSourceExportIDs 从查询串里取出要导出的标识：
// 支持 `?id=a` 与 `?ids=a,b`（逗号/空白分隔），都为空表示导出全部。
func customSourceExportIDs(query url.Values) []string {
	ids := []string{}
	seen := map[string]bool{}
	add := func(value string) {
		for _, part := range strings.FieldsFunc(value, func(char rune) bool {
			switch char {
			case ',', '，', ';', '；', ' ', '\t', '\n':
				return true
			}
			return false
		}) {
			if part = strings.TrimSpace(part); part != "" && !seen[part] {
				seen[part] = true
				ids = append(ids, part)
			}
		}
	}
	add(query.Get("id"))
	add(query.Get("ids"))
	return ids
}

// contentDispositionAttachment 拼下载头。源名多为中文，直接写进 filename=
// 浏览器会按 Latin-1 解码成乱码，所以 ASCII 兜底 + RFC 5987 的 filename* 各写一份。
func contentDispositionAttachment(filename string) string {
	ascii := strings.Map(func(char rune) rune {
		if char < 0x20 || char > 0x7e || char == '"' || char == '\\' {
			return '-'
		}
		return char
	}, filename)
	if strings.Trim(ascii, "-") == "" {
		ascii = "download.json"
	}
	return `attachment; filename="` + ascii + `"; filename*=UTF-8''` + url.PathEscape(filename)
}

// customSourceImport 导入 JSON 文本，返回核心给出的逐条结果。
func customSourceImport(content string) (map[string]any, error) {
	payload, err := json.Marshal(map[string]any{"action": "importCustomSources", "content": content})
	if err != nil {
		return nil, err
	}
	var reply struct {
		OK    bool           `json:"ok"`
		Data  map[string]any `json:"data"`
		Error string         `json:"error"`
	}
	if err := json.Unmarshal([]byte(core.NativeRequest(string(payload))), &reply); err != nil {
		return nil, errors.New("核心响应无法解析")
	}
	if !reply.OK || reply.Data == nil {
		message := strings.TrimSpace(reply.Error)
		if message == "" {
			message = "导入失败"
		}
		return nil, errors.New(message)
	}
	return reply.Data, nil
}

// customSourceAnalyze 调用核心的站点分析器：抓首页 / 分类页 / 搜索接口 / 详情页，
// 反推出分类、列表、搜索、详情、播放等 XBPQ 字段。核心只在内存里组装，不写盘。
func customSourceAnalyze(base string) (map[string]any, error) {
	payload, err := json.Marshal(map[string]any{"action": "analyzeCustomSourceSite", "base": base})
	if err != nil {
		return nil, err
	}
	var reply struct {
		OK    bool           `json:"ok"`
		Data  map[string]any `json:"data"`
		Error string         `json:"error"`
	}
	if err := json.Unmarshal([]byte(core.NativeRequest(string(payload))), &reply); err != nil {
		return nil, errors.New("核心响应无法解析")
	}
	if !reply.OK || reply.Data == nil {
		message := strings.TrimSpace(reply.Error)
		if message == "" {
			message = "自动识别失败"
		}
		return nil, errors.New(message)
	}
	return reply.Data, nil
}

// customSourceReset 清空全部自定义源，恢复默认内置源状态。
func customSourceReset() (int, error) {
	var reply struct {
		OK   bool `json:"ok"`
		Data struct {
			Removed int `json:"removed"`
		} `json:"data"`
		Error string `json:"error"`
	}
	if err := json.Unmarshal([]byte(core.NativeRequest(`{"action":"resetCustomSources"}`)), &reply); err != nil || !reply.OK {
		message := strings.TrimSpace(reply.Error)
		if message == "" {
			message = "恢复默认失败"
		}
		return 0, errors.New(message)
	}
	return reply.Data.Removed, nil
}

// customSourceError 把失败写成前端可解析的 JSON，前端据此显示真实的错误原因。
func customSourceError(writer http.ResponseWriter, message string) {
	writeJSON(writer, map[string]any{"ok": false, "error": message})
}

// 自定义 maccms 源管理：GET 列表 / POST 新增 / PUT {id} 更新 / DELETE {id} 删除；
// 以及 GET export 导出文件、POST import 批量导入（JSON / TVBox / 纯文本清单）。
func handleCustomSources(writer http.ResponseWriter, request *http.Request) {
	if request.URL.Path == "/api/custom-sources/export" {
		if request.Method != http.MethodGet {
			customSourceError(writer, "导出不支持该请求方法")
			return
		}
		// `id` / `ids` 为空表示导出全部；给出标识时只导出这些源，
		// 让自定义源列表能像模块页那样逐条导出。
		content, filename, err := customSourceExport(customSourceExportIDs(request.URL.Query()))
		if err != nil {
			customSourceError(writer, err.Error())
			return
		}
		writer.Header().Set("Content-Type", "application/json; charset=utf-8")
		writer.Header().Set("Content-Disposition", contentDispositionAttachment(filename))
		_, _ = writer.Write([]byte(content))
		return
	}
	if request.URL.Path == "/api/custom-sources/import" {
		if request.Method != http.MethodPost {
			customSourceError(writer, "导入不支持该请求方法")
			return
		}
		body, err := io.ReadAll(io.LimitReader(request.Body, 8<<20))
		if err != nil {
			customSourceError(writer, "读取导入文件失败")
			return
		}
		// 允许三种请求体：① {"url":"https://…/config.json"} 远程地址导入
		// ② {"content":"…"} 包装 ③ 直接上传文件体
		content := string(body)
		var wrapped struct {
			Content string `json:"content"`
			URL     string `json:"url"`
		}
		if json.Unmarshal(body, &wrapped) == nil {
			if strings.TrimSpace(wrapped.URL) != "" {
				content = strings.TrimSpace(wrapped.URL)
			} else if strings.TrimSpace(wrapped.Content) != "" && strings.TrimSpace(content)[0] == '{' {
				var probe map[string]any
				if json.Unmarshal(body, &probe) == nil && probe["content"] != nil {
					content = wrapped.Content
				}
			}
		}
		result, err := customSourceImport(content)
		if err != nil {
			customSourceError(writer, err.Error())
			return
		}
		writeJSON(writer, map[string]any{"ok": true, "result": result})
		return
	}
	if request.URL.Path == "/api/custom-sources/reset" {
		if request.Method != http.MethodPost {
			customSourceError(writer, "恢复默认不支持该请求方法")
			return
		}
		removed, err := customSourceReset()
		if err != nil {
			customSourceError(writer, err.Error())
			return
		}
		writeJSON(writer, map[string]any{"ok": true, "removed": removed})
		return
	}
	// 自动识别：输入站点网址，由 Go 核心抓取网页 HTML 反推 XBPQ 规则。
	// 只返回规则文本与诊断说明，不写盘；保存仍走上面的 POST/PUT。
	if request.URL.Path == "/api/custom-sources/analyze" {
		if request.Method != http.MethodPost {
			customSourceError(writer, "自动识别不支持该请求方法")
			return
		}
		body, err := io.ReadAll(io.LimitReader(request.Body, 64<<10))
		if err != nil {
			customSourceError(writer, "读取请求失败")
			return
		}
		var payload struct {
			Base string `json:"base"`
		}
		if json.Unmarshal(body, &payload) != nil || strings.TrimSpace(payload.Base) == "" {
			customSourceError(writer, "请提供要识别的源网址")
			return
		}
		result, err := customSourceAnalyze(strings.TrimSpace(payload.Base))
		if err != nil {
			customSourceError(writer, err.Error())
			return
		}
		writeJSON(writer, map[string]any{"ok": true, "data": result})
		return
	}
	switch request.Method {
	case http.MethodGet:
		writeJSON(writer, map[string]any{"items": customSourceRecords()})
		return
	case http.MethodPost:
		body, err := io.ReadAll(io.LimitReader(request.Body, 1<<20))
		if err != nil {
			customSourceError(writer, "读取请求失败")
			return
		}
		payload := struct {
			Name string `json:"name"`
			Base string `json:"base"`
			Rule string `json:"rule"`
			Kind string `json:"kind"`
		}{}
		if json.Unmarshal(body, &payload) != nil {
			customSourceError(writer, "请求不是合法 JSON")
			return
		}
		record, err := customSourceAction("addCustomSource", "", payload.Name, payload.Base, payload.Rule, payload.Kind)
		if err != nil {
			customSourceError(writer, err.Error())
			return
		}
		writeJSON(writer, record)
		return
	}
	id := strings.TrimPrefix(strings.TrimSuffix(request.URL.Path, "/"), "/api/custom-sources/")
	if id == "" {
		customSourceError(writer, "缺少自定义源标识")
		return
	}
	switch request.Method {
	case http.MethodPut:
		body, err := io.ReadAll(io.LimitReader(request.Body, 1<<20))
		if err != nil {
			customSourceError(writer, "读取请求失败")
			return
		}
		payload := struct {
			Name string `json:"name"`
			Base string `json:"base"`
			Rule string `json:"rule"`
			Kind string `json:"kind"`
		}{}
		if json.Unmarshal(body, &payload) != nil {
			customSourceError(writer, "请求不是合法 JSON")
			return
		}
		record, err := customSourceAction("updateCustomSource", id, payload.Name, payload.Base, payload.Rule, payload.Kind)
		if err != nil {
			customSourceError(writer, err.Error())
			return
		}
		writeJSON(writer, record)
		return
	case http.MethodDelete:
		if err := customSourceDelete(id); err != nil {
			customSourceError(writer, err.Error())
			return
		}
		writeJSON(writer, map[string]any{"ok": true})
		return
	}
	customSourceError(writer, "不支持的方法")
}

func lanAddresses(port int) []string {
	addresses := []string{fmt.Sprintf("127.0.0.1:%d", port)}
	interfaces, err := net.Interfaces()
	if err != nil {
		return addresses
	}
	for _, item := range interfaces {
		if item.Flags&net.FlagUp == 0 || item.Flags&net.FlagLoopback != 0 {
			continue
		}
		values, err := item.Addrs()
		if err != nil {
			continue
		}
		for _, value := range values {
			address, ok := value.(*net.IPNet)
			if !ok || address.IP.To4() == nil || !address.IP.IsPrivate() {
				continue
			}
			addresses = append(addresses, fmt.Sprintf("%s:%d", address.IP.String(), port))
		}
	}
	return addresses
}

func openBrowser(target string) {
	var command *exec.Cmd
	switch runtime.GOOS {
	case "windows":
		command = exec.Command("rundll32", "url.dll,FileProtocolHandler", target)
	case "darwin":
		command = exec.Command("open", target)
	default:
		command = exec.Command("xdg-open", target)
	}
	_ = command.Start()
}

func main() {
	port := flag.Int("port", 8000, "监听端口")
	host := flag.String("host", "0.0.0.0", "监听地址")
	data := flag.String("data", "", "数据目录")
	open := flag.Bool("open", false, "启动后打开浏览器")
	flag.Parse()

	directory := *data
	if directory == "" {
		if executable, err := os.Executable(); err == nil {
			directory = filepath.Join(filepath.Dir(executable), editionSlug+"-data")
		} else {
			directory = filepath.Join(".", editionSlug+"-data")
		}
	}
	// 核心要求数据目录是绝对路径，-data 传相对路径时先归一化。
	if !filepath.IsAbs(directory) {
		if absolute, err := filepath.Abs(directory); err == nil {
			directory = absolute
		}
	}
	if err := os.MkdirAll(directory, 0o755); err != nil {
		log.Fatalf("无法创建数据目录 %s：%v", directory, err)
	}
	// 播放记录与收藏跟着数据目录走，删掉数据目录即可一并清空。
	setLibraryDirectory(directory)
	setVisibilityDirectory(directory)
	setLiveWebDirectory(directory)
	// JS 沙箱的脚本目录：与播放记录一样跟着数据目录走。
	setJsSourceDirectory(directory)
	// 核心要求缓存目录也是绝对路径，缺了会直接报「应用缓存目录无效」进不去。
	// 服务版没有系统级缓存目录，跟便携版一致放到数据目录下的 cache，
	// 删数据目录时一并带走。
	cacheDirectory := filepath.Join(directory, "cache")
	encoded, err := json.Marshal(map[string]any{
		"action":    "initialize",
		"directory": directory,
		"cache":     cacheDirectory,
	})
	if err != nil {
		log.Fatalf("初始化请求编码失败：%v", err)
	}
	answer := struct {
		OK    bool   `json:"ok"`
		Error string `json:"error"`
	}{}
	if err := json.Unmarshal([]byte(core.NativeRequest(string(encoded))), &answer); err != nil || !answer.OK {
		log.Fatalf("本地核心初始化失败：%s", answer.Error)
	}
	// 本地服务版只编入红果站源，不带番茄，因此不再拉起番茄内容引擎。

	site, err := fs.Sub(webAssets, "web")
	if err != nil {
		log.Fatalf("读取内置网页失败：%v", err)
	}
	// 首次启动把内置的官方脚本源写进沙箱目录，开箱即可播。
	ensureJsPreset(func(name string) ([]byte, error) { return fs.ReadFile(site, name) })
	mux := http.NewServeMux()
	mux.HandleFunc("/", func(writer http.ResponseWriter, request *http.Request) {
		http.Redirect(writer, request, "/web/", http.StatusFound)
	})
	mux.Handle("/web/", http.StripPrefix("/web/", http.FileServer(http.FS(site))))
	mux.HandleFunc("/api/request", handleRequest)
	mux.HandleFunc("/api/play", handlePlay)
	mux.HandleFunc("/api/media/", handleMedia)
	mux.HandleFunc("/api/live/", handleLive)
	mux.HandleFunc("/api/livestream/sources", handleLiveSources)
	mux.HandleFunc("/api/livestream/custom-sources", handleLiveCustomSources)
	mux.HandleFunc("/api/livestream/platforms", handleLivePlatforms)
	mux.HandleFunc("/api/livestream/channels", handleLiveChannels)
	mux.HandleFunc("/api/livestream/play", handleLivePlay)
	mux.HandleFunc("/api/livestream/stream", handleLivestreamStream)
	mux.HandleFunc("/api/audiobook/library", handleAudiobookLibrary)
	mux.HandleFunc("/api/audiobook/ranks", handleAudiobookRanks)
	mux.HandleFunc("/api/audiobook/search", handleAudiobookSearch)
	mux.HandleFunc("/api/audiobook/chapters", handleAudiobookChapters)
	mux.HandleFunc("/api/audiobook/text", handleAudiobookText)
	mux.HandleFunc("/api/audiobook/media", handleAudiobookMedia)
	mux.HandleFunc("/api/audiobook/stream", handleAudiobookStream)
	mux.HandleFunc("/api/cover", handleCover)
	mux.HandleFunc("/api/sources", handleSources)
	mux.HandleFunc("/api/source-visibility", handleSourceVisibility)
	mux.HandleFunc("/api/custom-sources", handleCustomSources)
	mux.HandleFunc("/api/custom-sources/", handleCustomSources)
	mux.HandleFunc("/api/js/sources", handleJsSources)
	mux.HandleFunc("/api/js/source", handleJsSourceScript)
	mux.HandleFunc("/api/js/active", handleJsActive)
	mux.HandleFunc("/api/js/signing", handleJsSigning)
	mux.HandleFunc("/api/js/fetch", handleJsFetch)
	mux.HandleFunc("/api/js/stream", handleJsStream)
	mux.HandleFunc("/api/js/playback", handleJsPlayback)
	mux.HandleFunc("/api/modules", handleModules)
	mux.HandleFunc("/api/modules/", handleModules)
	mux.HandleFunc("/api/netdisk/", handleNetdisk)
	mux.HandleFunc("/api/tvbox/", handleTVBox)
	mux.HandleFunc("/api/webview/bridge", handleWebViewBridge)
	mux.HandleFunc("/api/webview/challenge", handleSourceChallenge)
	mux.HandleFunc("/api/library", handleLibrary)
	mux.HandleFunc("/api/info", func(writer http.ResponseWriter, request *http.Request) {
		writeJSON(writer, map[string]any{
			"name":    editionName(),
			"slug":    editionSlug,
			"version": appVersion,
			"port":    *port,
			"ffmpeg":  ffmpegPath(),
		})
	})
	go func() {
		ticker := time.NewTicker(5 * time.Minute)
		defer ticker.Stop()
		for range ticker.C {
			transcoder.sweep()
		}
	}()

	// 绑定成功不等于「主页真的能打开」：Windows 上 0.0.0.0:<port> 绑定成功，
	// 但 127.0.0.1:<port> 完全可能已被别的程序占着（如 WorkBuddy 占了 8000），
	// 此时浏览器打开 http://127.0.0.1:<port>/web/ 会被那个程序接走、主页打不开。
	// 所以下面先起服务、再真正发一次请求自检验证，验证不过就提示更换端口。
	probeHost := *host
	if probeHost == "" || probeHost == "0.0.0.0" || probeHost == "::" {
		probeHost = "127.0.0.1"
	}
	probeClient := &http.Client{Transport: &http.Transport{Proxy: nil}, Timeout: 5 * time.Second}
	probeHome := func(portNumber int) bool {
		response, err := probeClient.Get("http://" + net.JoinHostPort(probeHost, strconv.Itoa(portNumber)) + "/web/")
		if err != nil {
			return false
		}
		defer response.Body.Close()
		if response.StatusCode != http.StatusOK {
			return false
		}
		body, readErr := io.ReadAll(io.LimitReader(response.Body, 4096))
		// 必须确认拿到的是本服务的页面（含 <main id="view">），
		// 而不是另一个程序在同一端口上返回的内容。
		return readErr == nil && strings.Contains(string(body), `id="view"`)
	}
	choosePort := func(startFrom int) int {
		chosen := 0
		fmt.Print("请输入要使用的端口（直接回车将自动选择可用端口）：")
		if line, readErr := bufio.NewReader(os.Stdin).ReadString('\n'); readErr == nil {
			trimmed := strings.TrimSpace(line)
			if parsed, parseErr := strconv.Atoi(trimmed); parseErr == nil && parsed > 0 && parsed <= 65535 {
				chosen = parsed
			} else if trimmed != "" {
				fmt.Printf("端口 %q 无效，改为自动选择。\n", trimmed)
			}
		}
		if chosen == 0 {
			probed, probeErr := nextAvailablePort(*host, startFrom)
			if probeErr != nil {
				log.Fatalf("无法在 %s 上找到可用端口：%v", *host, startFrom)
			}
			chosen = probed
			fmt.Printf("自动选择可用端口 %d。\n", chosen)
		}
		return chosen
	}

	portNumber := *port
	for {
		address := net.JoinHostPort(*host, strconv.Itoa(portNumber))
		listener, err := net.Listen("tcp", address)
		if err != nil {
			// 端口被占用（如默认 8000 已被别的程序占用）时不直接崩溃：
			// 交互式启动提示用户输入新端口；无标准输入（双击 exe / 服务方式）时
			// 输入流立即结束，自动顺延探测可用端口，让本地服务总能起来。
			fmt.Printf("\n端口 %d 无法监听（%v），可能已被占用，请更换端口。\n", portNumber, err)
			portNumber = choosePort(portNumber + 1)
			*port = portNumber
			continue
		}
		server := &http.Server{Handler: mux, ReadHeaderTimeout: 10 * time.Second, IdleTimeout: 2 * time.Minute}
		serveErr := make(chan error, 1)
		go func() {
			serveErr <- server.Serve(listener)
		}()
		if !probeHome(portNumber) {
			_ = server.Close()
			_ = listener.Close()
			fmt.Printf("\n端口 %d 已启动，但主页无法访问（http://%s/web/）：\n", portNumber, net.JoinHostPort(probeHost, strconv.Itoa(portNumber)))
			fmt.Printf("%s:%d 很可能被别的程序占用，浏览器会被它接走，请更换端口。\n", probeHost, portNumber)
			portNumber = choosePort(portNumber + 1)
			*port = portNumber
			continue
		}
		*port = portNumber
		fmt.Println()
		fmt.Printf("%s %s 本地服务已启动\n", editionName(), appVersion)
		fmt.Println("浏览器打开下面任一地址即可使用：")
		for _, item := range lanAddresses(*port) {
			fmt.Printf("  http://%s/web/\n", item)
		}
		fmt.Printf("数据目录：%s\n", directory)
		// 加密的 H.265 站源（如红果）必须靠 ffmpeg 转码才能在浏览器里播放。
		if binary := ffmpegPath(); binary != "" {
			fmt.Printf("已检测到 ffmpeg：%s（加密/HEVC 站源将自动转码播放）\n", binary)
		} else {
			fmt.Println("未检测到 ffmpeg：红果等加密站源无法在浏览器播放，")
			fmt.Println("  安装 ffmpeg 后放到本目录或加入 PATH 并重启即可，其余站源不受影响。")
		}
		fmt.Println("关闭本窗口或按 Ctrl+C 停止服务。")
		fmt.Println()
		if *open {
			openBrowser(fmt.Sprintf("http://127.0.0.1:%d/web/", *port))
		}
		if err := <-serveErr; err != nil && !errors.Is(err, http.ErrServerClosed) {
			log.Fatalf("本地服务已停止：%v", err)
		}
		return
	}
}
