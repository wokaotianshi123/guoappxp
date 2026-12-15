package core

import (
	"bytes"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
)

const nativeCoverMaxBytes = 20 << 20
const nativeCoverCacheBytes = 256 << 20
const nativeCoverCacheEntries = 2000
const nativeCoverTTL = 30 * 24 * time.Hour

type nativeCoverEntry struct {
	size      int64
	updatedAt time.Time
	usedAt    time.Time
}

type nativeCoverCall struct {
	done chan struct{}
	path string
	err  error
}

type nativeCoverCache struct {
	directory   string
	downloader  *Downloader
	mu          sync.Mutex
	entries     map[string]nativeCoverEntry
	pending     map[string]*nativeCoverCall
	slots       chan struct{}
	repairSlots chan struct{}
	repairs     map[string]*nativeCoverRepair
	size        int64
	limit       int64
}

func newNativeCoverCache(directory string, downloader *Downloader) *nativeCoverCache {
	cache := &nativeCoverCache{
		directory: filepath.Join(directory, "covers-v1"), downloader: downloader,
		entries: map[string]nativeCoverEntry{}, pending: map[string]*nativeCoverCall{},
		slots: make(chan struct{}, 4), limit: nativeCoverCacheBytes,
		repairSlots: make(chan struct{}, 1), repairs: map[string]*nativeCoverRepair{},
	}
	files, _ := os.ReadDir(cache.directory)
	for _, file := range files {
		if strings.HasPrefix(file.Name(), ".decode-") && !file.IsDir() {
			if info, err := file.Info(); err == nil && time.Since(info.ModTime()) > time.Hour {
				_ = os.Remove(filepath.Join(cache.directory, file.Name()))
			}
		}
		key, valid := strings.CutSuffix(file.Name(), ".img")
		if !valid || len(key) != 64 || file.IsDir() {
			continue
		}
		if _, err := hex.DecodeString(key); err != nil {
			continue
		}
		info, err := file.Info()
		if err != nil || !info.Mode().IsRegular() || info.Size() <= 0 || info.Size() > nativeCoverMaxBytes {
			continue
		}
		cache.entries[key] = nativeCoverEntry{size: info.Size(), updatedAt: info.ModTime(), usedAt: info.ModTime()}
		cache.size += info.Size()
	}
	cache.prune("")
	return cache
}

func nativeCoverReferer(downloader *Downloader, source, address string) string {
	if p, ok := downloader.provider(source); ok {
		if referer, ok := providerAs[CoverRefererProvider](p); ok {
			return referer.CoverReferer(address)
		}
	}
	// 脚本沙箱源（`js:` / `py:`）没有注册内核 provider，原来会退回 providerBaseURL 的
	// 默认值（一个跟封面站毫无关系的 cloudfront 域名）。对字节跳动 CDN 来说
	// 等于伪造 Referer，会被当成盗链返回 403/404，表现就是列表封面全白。
	// 这类源直接不带 Referer，让 CDN 按公开直链处理；其他源维持原逻辑。
	trimmed := strings.TrimSpace(source)
	if strings.HasPrefix(trimmed, "js:") || strings.HasPrefix(trimmed, "py:") {
		return ""
	}
	base := downloader.providerBaseURL(source)
	if base == "" {
		return ""
	}
	return base + "/"
}

func ValidNativeCoverURL(address *url.URL) bool {
	return address != nil && (address.Scheme == "https" || address.Scheme == "http") && address.Hostname() != "" && address.User == nil
}

func (cache *nativeCoverCache) loadAddress(ctx context.Context, drama LibraryDrama, force bool) (string, error) {
	drama.Cover = cache.downloader.repairCover(drama)
	address, err := url.Parse(drama.Cover)
	if err != nil || !ValidNativeCoverURL(address) {
		return "", errors.New("海报地址无效")
	}
	source := canonicalProviderSource(drama.Source)
	if source == "" {
		source = SourceFromDramaID(drama.ID)
	}
	referer := nativeCoverReferer(cache.downloader, source, drama.Cover)
	digest := sha256.Sum256([]byte(source + "\x00" + drama.Cover + "\x00" + referer))
	key := hex.EncodeToString(digest[:])
	path := filepath.Join(cache.directory, key+".img")
	cache.mu.Lock()
	fallback := ""
	if entry, found := cache.entries[key]; found {
		if info, err := os.Stat(path); err == nil && info.Mode().IsRegular() && info.Size() == entry.size {
			entry.usedAt = time.Now()
			cache.entries[key] = entry
			age := time.Since(entry.updatedAt)
			if !force && age >= 0 && age < nativeCoverTTL {
				cache.mu.Unlock()
				return path, nil
			}
			if !force {
				fallback = path
			}
		} else {
			delete(cache.entries, key)
			cache.size -= entry.size
		}
	}
	call := cache.pending[key]
	if call == nil {
		if len(cache.pending) >= 256 {
			cache.mu.Unlock()
			return "", errors.New("海报正在加载，请稍后重试")
		}
		call = &nativeCoverCall{done: make(chan struct{})}
		cache.pending[key] = call
		go cache.fetch(key, drama, referer, fallback, call)
	}
	cache.mu.Unlock()
	select {
	case <-ctx.Done():
		return "", ctx.Err()
	case <-call.done:
		return call.path, call.err
	}
}

func (cache *nativeCoverCache) fetch(key string, drama LibraryDrama, referer, fallback string, call *nativeCoverCall) {
	ctx, cancel := context.WithTimeout(withProxySource(context.Background(), drama.Source), 25*time.Second)
	defer cancel()
	var data []byte
	var err error
	select {
	case cache.slots <- struct{}{}:
		data, err = cache.download(ctx, drama.Source, drama.Cover, referer)
		<-cache.slots
	case <-ctx.Done():
		err = ctx.Err()
	}
	path := filepath.Join(cache.directory, key+".img")
	cache.mu.Lock()
	defer cache.mu.Unlock()
	if err == nil {
		err = writeNativeCacheFile(path, data)
		if err == nil {
			cache.size -= cache.entries[key].size
			now := time.Now()
			cache.entries[key] = nativeCoverEntry{size: int64(len(data)), updatedAt: now, usedAt: now}
			cache.size += int64(len(data))
			cache.prune(key)
			call.path = path
		}
	}
	if err != nil && fallback != "" {
		if _, statErr := os.Stat(fallback); statErr == nil {
			call.path, err = fallback, nil
		}
	}
	call.err = err
	delete(cache.pending, key)
	close(call.done)
	if err != nil {
		cache.downloader.recordDiagnostic(diagnosticEvent{Event: "cover_failed", Source: drama.Source, DramaID: drama.ID, Message: err.Error()})
	}
}

func (cache *nativeCoverCache) download(ctx context.Context, source, address, referer string) ([]byte, error) {
	request, err := http.NewRequestWithContext(context.WithValue(ctx, nativeCoverNetworkKey{}, true), http.MethodGet, address, nil)
	if err != nil {
		return nil, err
	}
	request.Header.Set("User-Agent", UserAgent)
	request.Header.Set("Referer", referer)
	request.Header.Set("Accept", "image/webp,image/jpeg,image/png,image/gif,*/*;q=0.5")
	request.Header.Set("Sec-Fetch-Mode", "no-cors")
	request.Header.Set("Sec-Fetch-Dest", "image")
	client := *cache.downloader.client
	client.CheckRedirect = func(request *http.Request, via []*http.Request) error {
		if len(via) >= 5 || !ValidNativeCoverURL(request.URL) {
			return errors.New("海报重定向地址无效")
		}
		request.Header.Set("Referer", referer)
		return nil
	}
	response, err := client.Do(request)
	if err != nil {
		return nil, err
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("海报请求失败：HTTP %d", response.StatusCode)
	}
	if response.ContentLength > nativeCoverMaxBytes {
		return nil, errors.New("海报文件过大")
	}
	data, err := io.ReadAll(io.LimitReader(response.Body, nativeCoverMaxBytes+1))
	if err != nil {
		return nil, err
	}
	if len(data) > nativeCoverMaxBytes {
		return nil, errors.New("海报文件过大")
	}
	// coverDecrypt：向声明该能力的 api:2 模块查询按地址的解密规则，
	// 先于硬编码密钥尝试，脚本规则解不开时仍回落到旧的内置算法。
	decrypts, _ := cache.coverDecryptRules(ctx, source, address)
	data = nativeDecodeCoverWith(data, decrypts)
	if !nativeIsCoverImage(data) {
		return nil, errors.New("站源未返回有效海报")
	}
	return data, nil
}

// coverDecryptRules 从 guoappxpx (#348) 移植：查询站源模块声明的封面解密规则。
// 没有模块、模块未声明该能力或查询失败时返回 nil，调用方照旧回落内置算法。
func (cache *nativeCoverCache) coverDecryptRules(ctx context.Context, source, address string) ([]CoverDecrypt, error) {
	if cache.downloader == nil || source == "" {
		return nil, nil
	}
	provider, ok := cache.downloader.provider(source)
	if !ok {
		return nil, nil
	}
	decryptor, ok := providerAs[CoverDecryptProvider](provider)
	if !ok {
		return nil, nil
	}
	return decryptor.CoverDecrypt(ctx, address)
}

func nativeDecodeCover(data []byte) []byte {
	return nativeDecodeCoverWith(data, nil)
}

// nativeDecodeCoverWith 先尝试模块声明的解密规则，再回落历史内置算法。
func nativeDecodeCoverWith(data []byte, decrypts []CoverDecrypt) []byte {
	if nativeIsCoverImage(data) {
		return data
	}
	for index := range decrypts {
		if image, ok := nativeDecodeDeclaredCover(data, &decrypts[index]); ok {
			return image
		}
	}
	return nativeDecodeCoverLegacy(data)
}

// ---- 声明式封面解密（从 guoappxpx #348 移植）----

func nativeDecodeDeclaredCover(data []byte, decrypt *CoverDecrypt) ([]byte, bool) {
	if decrypt == nil || len(data) == 0 {
		return nil, false
	}
	rule := decrypt
	if (rule.Type == "aes-cbc" || rule.Type == "aes-ecb") && rule.block == nil ||
		(rule.Type == "xor" || rule.Type == "text-xor") && len(rule.keyBytes) == 0 {
		local := *rule
		if err := prepareCoverDecrypt(&local); err != nil {
			return nil, false
		}
		rule = &local
	}
	switch rule.Type {
	case "aes-cbc":
		return nativeDecodeDeclaredAESCBC(data, rule)
	case "aes-ecb":
		return nativeDecodeDeclaredAESECB(data, rule)
	case "xor":
		return nativeDecodeDeclaredXOR(data, rule)
	case "text-xor":
		return nativeDecodeDeclaredTextXOR(data, rule)
	default:
		return nil, false
	}
}

func nativeDecodeDeclaredAESCBC(data []byte, decrypt *CoverDecrypt) ([]byte, bool) {
	if decrypt.block == nil || len(decrypt.ivBytes) != aes.BlockSize {
		return nil, false
	}
	encrypted := data
	if bytes.HasPrefix(encrypted, []byte("Salted__")) && len(encrypted) > 16 {
		encrypted = encrypted[16:]
	}
	if len(encrypted) == 0 {
		return nil, false
	}
	if decrypt.Padding == "none" && len(encrypted)%aes.BlockSize != 0 {
		return nil, false
	}
	aligned := (len(encrypted) + aes.BlockSize - 1) / aes.BlockSize * aes.BlockSize
	var probeBuf [256]byte
	probeAligned := min(aligned, len(probeBuf))
	probeSrc := min(len(encrypted), probeAligned)
	copy(probeBuf[:probeSrc], encrypted[:probeSrc])
	cipher.NewCBCDecrypter(decrypt.block, decrypt.ivBytes).CryptBlocks(probeBuf[:probeAligned], probeBuf[:probeAligned])
	probeSlice := probeBuf[:probeSrc]
	if len(encrypted) <= len(probeBuf) {
		if decrypt.Padding != "none" {
			if unpadded, err := Pkcs7Unpad(probeSlice, aes.BlockSize); err == nil {
				probeSlice = unpadded
			}
		}
		if nativeIsCoverImage(probeSlice) {
			return append([]byte(nil), probeSlice...), true
		}
		return nil, false
	}
	if !nativeIsCoverImage(probeSlice) {
		return nil, false
	}
	plain := make([]byte, aligned)
	copy(plain[:probeAligned], probeBuf[:probeAligned])
	copy(plain[probeAligned:], encrypted[probeAligned:])
	cipher.NewCBCDecrypter(decrypt.block, encrypted[probeAligned-aes.BlockSize:probeAligned]).CryptBlocks(plain[probeAligned:], plain[probeAligned:])
	plain = plain[:len(encrypted)]
	if decrypt.Padding != "none" {
		if unpadded, err := Pkcs7Unpad(plain, aes.BlockSize); err == nil {
			plain = unpadded
		}
	}
	if !nativeIsCoverImage(plain) {
		return nil, false
	}
	return plain, true
}

func nativeDecodeDeclaredAESECB(data []byte, decrypt *CoverDecrypt) ([]byte, bool) {
	if decrypt.block == nil || len(data) == 0 || len(data)%aes.BlockSize != 0 {
		return nil, false
	}
	var probeBuf [256]byte
	probeLen := min(len(probeBuf), len(data))
	for offset := 0; offset < probeLen; offset += aes.BlockSize {
		decrypt.block.Decrypt(probeBuf[offset:offset+aes.BlockSize], data[offset:offset+aes.BlockSize])
	}
	if len(data) == probeLen {
		probeSlice := probeBuf[:probeLen]
		if decrypt.Padding == "pkcs7" {
			if unpadded, err := Pkcs7Unpad(probeSlice, aes.BlockSize); err == nil {
				probeSlice = unpadded
			}
		}
		if nativeIsCoverImage(probeSlice) {
			return append([]byte(nil), probeSlice...), true
		}
		return nil, false
	}
	if !nativeIsCoverImage(probeBuf[:probeLen]) {
		return nil, false
	}
	plain := make([]byte, len(data))
	copy(plain[:probeLen], probeBuf[:probeLen])
	for offset := probeLen; offset < len(data); offset += aes.BlockSize {
		decrypt.block.Decrypt(plain[offset:offset+aes.BlockSize], data[offset:offset+aes.BlockSize])
	}
	if decrypt.Padding == "pkcs7" {
		if unpadded, err := Pkcs7Unpad(plain, aes.BlockSize); err == nil {
			plain = unpadded
		}
	}
	if !nativeIsCoverImage(plain) {
		return nil, false
	}
	return plain, true
}

func nativeDecodeDeclaredXOR(data []byte, decrypt *CoverDecrypt) ([]byte, bool) {
	key := decrypt.keyBytes
	if len(key) == 0 || len(data) == 0 {
		return nil, false
	}
	xorTotal := len(data)
	if decrypt.Limit > 0 {
		xorTotal = min(xorTotal, decrypt.Limit)
	}
	var probeBuf [256]byte
	probeLen := min(len(probeBuf), len(data))
	probeXOR := min(probeLen, xorTotal)
	for index := 0; index < probeXOR; index++ {
		probeBuf[index] = data[index] ^ key[index%len(key)]
	}
	if probeXOR < probeLen {
		copy(probeBuf[probeXOR:probeLen], data[probeXOR:probeLen])
	}
	if !nativeIsCoverImage(probeBuf[:probeLen]) {
		return nil, false
	}
	if len(data) == probeLen {
		return append([]byte(nil), probeBuf[:probeLen]...), true
	}
	plain := make([]byte, len(data))
	copy(plain[:probeLen], probeBuf[:probeLen])
	for index := probeLen; index < xorTotal; index++ {
		plain[index] = data[index] ^ key[index%len(key)]
	}
	tailStart := max(probeLen, xorTotal)
	if tailStart < len(data) {
		copy(plain[tailStart:], data[tailStart:])
	}
	return plain, true
}

func nativeDecodeDeclaredTextXOR(data []byte, decrypt *CoverDecrypt) ([]byte, bool) {
	if len(data) < 16 || len(decrypt.keyBytes) != 1 {
		return nil, false
	}
	mask := decrypt.keyBytes[0]
	for index, char := range []byte("data:") {
		if data[index]^mask != char {
			return nil, false
		}
	}
	limit := decrypt.Limit
	if limit <= 0 {
		limit = coverDecryptDefaultText
	}
	decoded := append([]byte(nil), data...)
	for index := 0; index < min(limit, len(decoded)); index++ {
		decoded[index] ^= mask
	}
	text := string(decoded)
	comma := strings.IndexByte(text, ',')
	if comma < 0 {
		return nil, false
	}
	header := strings.ToLower(text[:comma])
	if !strings.HasPrefix(header, "data:image/") || !strings.HasSuffix(header, ";base64") {
		return nil, false
	}
	payload := strings.Map(func(char rune) rune {
		switch char {
		case ' ', '\t', '\r', '\n':
			return -1
		}
		return char
	}, text[comma+1:])
	image, err := base64.StdEncoding.DecodeString(payload)
	if err != nil {
		image, err = base64.RawStdEncoding.DecodeString(payload)
	}
	if err != nil || !nativeIsCoverImage(image) {
		return nil, false
	}
	return image, true
}

// nativeDecodeCoverLegacy 是 guoappxp 原有的硬编码封面解密逻辑（保留作兜底）。
func nativeDecodeCoverLegacy(data []byte) []byte {
	if nativeIsCoverImage(data) {
		return data
	}
	if image, ok := nativeDecodeTextCover(data); ok {
		return image
	}
	encrypted := data
	if bytes.HasPrefix(encrypted, []byte("Salted__")) && len(encrypted) > 16 {
		encrypted = encrypted[16:]
	}
	if len(encrypted) > 0 {
		block, err := aes.NewCipher([]byte("f5d965df75336270"))
		if err == nil {
			plain := make([]byte, (len(encrypted)+aes.BlockSize-1)/aes.BlockSize*aes.BlockSize)
			copy(plain, encrypted)
			cipher.NewCBCDecrypter(block, []byte("97b60394abc2fbe1")).CryptBlocks(plain, plain)
			plain = plain[:len(encrypted)]
			if unpadded, err := Pkcs7Unpad(plain, aes.BlockSize); err == nil {
				plain = unpadded
			}
			if nativeIsCoverImage(plain) {
				return plain
			}
		}
	}
	plain := append([]byte(nil), data...)
	key := []byte("2019ysapp7527")
	for index := 0; index < min(100, len(plain)); index++ {
		plain[index] ^= key[index%len(key)]
	}
	if nativeIsCoverImage(plain) {
		return plain
	}
	// 有些站源用「首字节当密钥」的单字节 XOR 加密封面：第一个字节是 key，
	// 剩下整段按位异或。固定密钥那套解不出来，这里补一条兜底（#325）。
	if image, ok := nativeDecodeSingleByteXORCover(data); ok {
		return image
	}
	return data
}

// nativeDecodeSingleByteXORCover 解「首字节为密钥」的单字节 XOR 封面。
// 先用前 256 字节试解，认出图片头再整段解，避免对每个请求都全量算一遍。
func nativeDecodeSingleByteXORCover(data []byte) ([]byte, bool) {
	if len(data) <= 16 {
		return nil, false
	}
	key := data[0]
	payload := data[1:]
	var header [256]byte
	probeLen := min(len(header), len(payload))
	for index := 0; index < probeLen; index++ {
		header[index] = payload[index] ^ key
	}
	if !nativeIsCoverImage(header[:probeLen]) {
		return nil, false
	}
	plain := make([]byte, len(payload))
	copy(plain, header[:probeLen])
	for index := probeLen; index < len(payload); index++ {
		plain[index] = payload[index] ^ key
	}
	return plain, true
}

func nativeDecodeTextCover(data []byte) ([]byte, bool) {
	if len(data) < 16 {
		return nil, false
	}
	for index, char := range []byte("data:") {
		if data[index]^18 != char {
			return nil, false
		}
	}
	decoded := append([]byte(nil), data...)
	for index := 0; index < min(4096, len(decoded)); index++ {
		decoded[index] ^= 18
	}
	text := string(decoded)
	comma := strings.IndexByte(text, ',')
	if comma < 0 {
		return nil, false
	}
	header := strings.ToLower(text[:comma])
	if !strings.HasPrefix(header, "data:image/") || !strings.HasSuffix(header, ";base64") {
		return nil, false
	}
	payload := strings.Map(func(char rune) rune {
		switch char {
		case ' ', '\t', '\r', '\n':
			return -1
		}
		return char
	}, text[comma+1:])
	image, err := base64.StdEncoding.DecodeString(payload)
	if err != nil {
		image, err = base64.RawStdEncoding.DecodeString(payload)
	}
	if err != nil || !nativeIsCoverImage(image) {
		return nil, false
	}
	return image, true
}

func nativeIsCoverImage(data []byte) bool {
	if isHEICImage(data) {
		return true
	}
	if bytes.HasPrefix(data, []byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'}) ||
		bytes.HasPrefix(data, []byte{0xff, 0xd8, 0xff}) || bytes.HasPrefix(data, []byte("GIF87a")) || bytes.HasPrefix(data, []byte("GIF89a")) {
		return true
	}
	if len(data) >= 12 && string(data[:4]) == "RIFF" && string(data[8:12]) == "WEBP" {
		return true
	}
	if len(data) >= 16 && string(data[4:8]) == "ftyp" {
		switch string(data[8:12]) {
		case "avif", "avis", "heic", "heix", "hevc", "hevx", "mif1":
			return true
		}
	}
	return false
}

// clearMemory 清掉内存里的封面目录（无痕退出时用）。
// 磁盘上的缓存文件不动——它们是无痕之前下载的。
func (cache *nativeCoverCache) clearMemory() {
	if cache == nil {
		return
	}
	cache.mu.Lock()
	clear(cache.entries)
	cache.size = 0
	cache.mu.Unlock()
}

func (cache *nativeCoverCache) prune(keep string) {
	if cache.size <= cache.limit && len(cache.entries) <= nativeCoverCacheEntries {
		return
	}
	keys := make([]string, 0, len(cache.entries))
	for key := range cache.entries {
		if key != keep {
			keys = append(keys, key)
		}
	}
	sort.Slice(keys, func(i, j int) bool { return cache.entries[keys[i]].usedAt.Before(cache.entries[keys[j]].usedAt) })
	for _, key := range keys {
		if cache.size <= cache.limit && len(cache.entries) <= nativeCoverCacheEntries {
			break
		}
		if err := os.Remove(filepath.Join(cache.directory, key+".img")); err == nil || errors.Is(err, os.ErrNotExist) {
			cache.size -= cache.entries[key].size
			delete(cache.entries, key)
		}
	}
}
