package core

import (
	"encoding/json"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"
)

// 模块级 Cookie 罐（iDuanJu 插件需要跨进程保留登录态）。
//
// 原来的实现挂在 net/http/cookiejar 上，进程退出就丢；红果、爱果这类插件
// 用 Cookie 表示登录态，重启应用后必须还在。这里用自己的存储：
//   - 域名 / 路径 / 过期时间按 cookie 规则匹配；
//   - 每次变化后落盘到模块状态（`module-<id>-cookies`），写入做节流；
//   - 支持 permissions.cookieShare：把登录站点的 Cookie 共享给播放 API 域名。
type moduleCookieStore struct {
	id   string
	host Host

	mu       sync.Mutex
	loaded   bool
	entries  map[string]storedCookie
	dirty    bool
	lastSave time.Time
}

type storedCookie struct {
	Domain   string `json:"domain"`
	Path     string `json:"path"`
	Name     string `json:"name"`
	Value    string `json:"value"`
	Secure   bool   `json:"secure,omitempty"`
	HTTPOnly bool   `json:"httpOnly,omitempty"`
	Expires  int64  `json:"expires,omitempty"` // Unix 秒；0 表示会话 Cookie
	HostOnly bool   `json:"hostOnly,omitempty"`
}

var moduleCookieStores sync.Map // moduleID -> *moduleCookieStore

func moduleCookies(id string, host Host) *moduleCookieStore {
	if existing, ok := moduleCookieStores.Load(id); ok {
		store := existing.(*moduleCookieStore)
		if store.host == nil && host != nil {
			store.host = host
		}
		return store
	}
	store := &moduleCookieStore{id: id, host: host, entries: map[string]storedCookie{}}
	actual, _ := moduleCookieStores.LoadOrStore(id, store)
	return actual.(*moduleCookieStore)
}

func cookieKey(cookie storedCookie) string {
	return cookie.Domain + "\x00" + cookie.Path + "\x00" + cookie.Name
}

func cookieDomainMatches(host, domain string) bool {
	host = strings.ToLower(strings.TrimSuffix(host, "."))
	domain = strings.ToLower(strings.TrimSuffix(domain, "."))
	domain = strings.TrimPrefix(strings.TrimPrefix(domain, "*."), ".")
	if domain == "" {
		return false
	}
	return host == domain || strings.HasSuffix(host, "."+domain)
}

func cookiePathMatches(requestPath, cookiePath string) bool {
	if cookiePath == "" {
		cookiePath = "/"
	}
	if requestPath == cookiePath {
		return true
	}
	if !strings.HasPrefix(requestPath, cookiePath) {
		return false
	}
	return strings.HasSuffix(cookiePath, "/") || requestPath[len(cookiePath)] == '/'
}

func (s *moduleCookieStore) load() {
	if s.loaded {
		return
	}
	s.loaded = true
	if s.host == nil {
		return
	}
	raw, err := s.host.LoadState(moduleStatePrefix + s.id + "-cookies")
	if err != nil || len(raw) == 0 {
		return
	}
	var entries []storedCookie
	if json.Unmarshal(raw, &entries) != nil {
		return
	}
	now := time.Now().Unix()
	for _, entry := range entries {
		if entry.Name == "" || entry.Domain == "" {
			continue
		}
		if entry.Expires > 0 && entry.Expires <= now {
			continue
		}
		s.entries[cookieKey(entry)] = entry
	}
}

// Cookies 返回该地址可用的 Cookie（跳过过期项）。
func (s *moduleCookieStore) Cookies(address *url.URL) []*http.Cookie {
	if address == nil {
		return nil
	}
	s.mu.Lock()
	s.load()
	now := time.Now().Unix()
	out := make([]*http.Cookie, 0, len(s.entries))
	for key, entry := range s.entries {
		if entry.Expires > 0 && entry.Expires <= now {
			delete(s.entries, key)
			s.dirty = true
			continue
		}
		host := strings.ToLower(address.Hostname())
		domainOK := cookieDomainMatches(host, entry.Domain)
		if entry.HostOnly && host != strings.ToLower(strings.TrimPrefix(entry.Domain, ".")) {
			domainOK = false
		}
		if !domainOK || !cookiePathMatches(address.EscapedPath(), entry.Path) {
			continue
		}
		out = append(out, &http.Cookie{Name: entry.Name, Value: entry.Value, Path: entry.Path, Domain: entry.Domain, Secure: entry.Secure, HttpOnly: entry.HTTPOnly})
	}
	dirty := s.dirty
	s.mu.Unlock()
	if dirty {
		s.persistIfDue()
	}
	return out
}

// SetCookies 写入响应里的 Cookie；同名同域同路径覆盖，已过期的当作删除。
func (s *moduleCookieStore) SetCookies(address *url.URL, cookies []*http.Cookie) {
	if address == nil || len(cookies) == 0 {
		return
	}
	s.mu.Lock()
	s.load()
	changed := false
	for _, cookie := range cookies {
		if cookie == nil || cookie.Name == "" {
			continue
		}
		domain := strings.ToLower(strings.TrimSpace(cookie.Domain))
		hostOnly := domain == ""
		if hostOnly {
			domain = strings.ToLower(address.Hostname())
		}
		path := cookie.Path
		if path == "" {
			path = "/"
		}
		if path[0] != '/' {
			path = "/"
		}
		entry := storedCookie{
			Domain: domain, Path: path, Name: cookie.Name, Value: cookie.Value,
			Secure: cookie.Secure, HTTPOnly: cookie.HttpOnly, HostOnly: hostOnly,
		}
		if !cookie.Expires.IsZero() {
			entry.Expires = cookie.Expires.Unix()
		}
		key := cookieKey(entry)
		if cookie.MaxAge < 0 || (entry.Expires > 0 && entry.Expires <= time.Now().Unix()) {
			if _, exists := s.entries[key]; exists {
				delete(s.entries, key)
				changed = true
			}
			continue
		}
		previous, exists := s.entries[key]
		if !exists || previous.Value != entry.Value || previous.Expires != entry.Expires {
			s.entries[key] = entry
			changed = true
		}
	}
	if changed {
		s.dirty = true
	}
	s.mu.Unlock()
	if changed {
		s.persistIfDue()
	}
}

// persistIfDue 在节流窗口内只标脏，窗口外的第一次变化立即落盘。
func (s *moduleCookieStore) persistIfDue() {
	if s.host == nil {
		return
	}
	s.mu.Lock()
	if !s.dirty || time.Since(s.lastSave) < 3*time.Second {
		s.mu.Unlock()
		return
	}
	s.lastSave = time.Now()
	s.dirty = false
	entries := make([]storedCookie, 0, len(s.entries))
	for _, entry := range s.entries {
		entries = append(entries, entry)
	}
	s.mu.Unlock()
	s.save(entries)
}

func (s *moduleCookieStore) save(entries []storedCookie) {
	if s.host == nil {
		return
	}
	var raw []byte
	if len(entries) > 0 {
		raw, _ = json.Marshal(entries)
	}
	_ = s.host.SaveState(moduleStatePrefix+s.id+"-cookies", raw)
}

// Flush 立即把待写 Cookie 落盘（登录、退出后调用）。
func (s *moduleCookieStore) Flush() {
	s.mu.Lock()
	if !s.dirty || s.host == nil {
		s.mu.Unlock()
		return
	}
	entries := make([]storedCookie, 0, len(s.entries))
	for _, entry := range s.entries {
		entries = append(entries, entry)
	}
	s.dirty = false
	s.lastSave = time.Now()
	s.mu.Unlock()
	var raw []byte
	if len(entries) > 0 {
		raw, _ = json.Marshal(entries)
	}
	_ = s.host.SaveState(moduleStatePrefix+s.id+"-cookies", raw)
}

// Clear 清空该模块的 Cookie（退出登录时调用）。
func (s *moduleCookieStore) Clear() {
	s.mu.Lock()
	s.entries = map[string]storedCookie{}
	s.loaded = true
	s.dirty = true
	s.lastSave = time.Now()
	s.mu.Unlock()
	if s.host != nil {
		_ = s.host.SaveState(moduleStatePrefix+s.id+"-cookies", nil)
	}
}

// SharedHeader 按 permissions.cookieShare 给目标域名拼 Cookie 头。
//
// 插件登录在 hongguoduanju.com，播放/列表 API 却在 fqnovel.com 的域名上，
// cookieShare 就是允许把登录站点的指定 Cookie 带过去。没有规则时返回空串。
func (s *moduleCookieStore) SharedHeader(manifest ModuleManifest, target *url.URL) string {
	if target == nil || len(manifest.IDJCookieShare) == 0 {
		return ""
	}
	host := strings.ToLower(target.Hostname())
	var wanted []string
	for _, rule := range manifest.IDJCookieShare {
		matched := false
		for _, candidate := range rule.To {
			if cookieDomainMatches(host, candidate) {
				matched = true
				break
			}
		}
		if !matched {
			continue
		}
		wanted = append(wanted, rule.Names...)
	}
	if len(wanted) == 0 {
		return ""
	}
	names := make(map[string]bool, len(wanted))
	for _, name := range wanted {
		names[name] = true
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	s.load()
	now := time.Now().Unix()
	parts := make([]string, 0, len(s.entries))
	for _, entry := range s.entries {
		if !names[entry.Name] || (entry.Expires > 0 && entry.Expires <= now) {
			continue
		}
		parts = append(parts, entry.Name+"="+entry.Value)
	}
	return strings.Join(parts, "; ")
}
