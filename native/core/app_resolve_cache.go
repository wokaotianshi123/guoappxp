package core

import (
	"context"
	"strconv"
	"time"
)

// 取流结果缓存（对应 iDuanJu 的 EpisodeCache.resolve）。
//
// 播放链路里同一集会被问多次：页面预热、预打开下一集、起播、播放器重建。
// 每次重新调用站源/插件 play() 都会签发一条新地址，旧地址可能立即失效，
// 表现为「重复取流、越取越失败」。这里做一个短 TTL 的合并缓存：
//   - 同一集同一画质在 TTL 内只真正解析一次；
//   - 并发请求合并到第一次解析上等待；
//   - 显式 force（恢复播放、手动刷新）绕过缓存。

const nativeResolveCacheTTL = 45 * time.Second

type nativeResolveEntry struct {
	media   ProviderMedia
	expires time.Time
	ready   chan struct{}
}

func nativeResolveKey(input nativeInput) string {
	adBlock := ""
	if input.AdBlock != nil {
		adBlock = strconv.FormatBool(*input.AdBlock)
	}
	return input.Drama.ID + "\x00" + input.Chapter.ID + "\x00" + input.Chapter.VideoURL + "\x00" +
		strconv.Itoa(input.Quality) + "\x00" + adBlock + "\x00" + input.Chapter.Referer
}

// nativeResolveCached 返回这一集的媒体信息；load 只会在缓存未命中时执行。
func (engine *nativeEngine) nativeResolveCached(ctx context.Context, key string, force bool, load func() (ProviderMedia, error)) (ProviderMedia, error) {
	if force {
		return load()
	}
	engine.resolveMu.Lock()
	if engine.resolves == nil {
		engine.resolves = map[string]*nativeResolveEntry{}
	}
	now := time.Now()
	if entry := engine.resolves[key]; entry != nil {
		ready := entry.ready
		valid := ready == nil && (entry.expires.IsZero() || entry.expires.After(now))
		if valid {
			media := entry.media
			engine.resolveMu.Unlock()
			return media, nil
		}
		if ready != nil {
			engine.resolveMu.Unlock()
			select {
			case <-ready:
			case <-ctx.Done():
				return ProviderMedia{}, ctx.Err()
			}
			// 第一次解析已经结束：命中就复用，失败则重新走一轮。
			engine.resolveMu.Lock()
			if entry = engine.resolves[key]; entry != nil && entry.ready == nil && entry.media.URL != "" {
				media := entry.media
				engine.resolveMu.Unlock()
				return media, nil
			}
			engine.resolveMu.Unlock()
			return engine.nativeResolveCached(ctx, key, false, load)
		}
	}
	created := &nativeResolveEntry{ready: make(chan struct{})}
	ready := created.ready
	engine.resolves[key] = created
	engine.resolveMu.Unlock()

	media, err := load()

	engine.resolveMu.Lock()
	if err != nil || media.URL == "" {
		delete(engine.resolves, key)
		engine.resolveMu.Unlock()
		close(ready)
		return media, err
	}
	ttl := nativeResolveCacheTTL
	if media.Credentials != nil && !media.Credentials.Expires.IsZero() {
		// 签名地址到期前就失效缓存，避免复用已过期的 URL。
		if until := time.Until(media.Credentials.Expires) - 5*time.Second; until < ttl {
			ttl = until
		}
	}
	if ttl <= 0 {
		ttl = time.Second
	}
	created.media = media
	created.expires = time.Now().Add(ttl)
	created.ready = nil
	// 顺手清掉过期项，缓存键不会无限增长。
	for existingKey, entry := range engine.resolves {
		if entry.ready == nil && !entry.expires.IsZero() && !entry.expires.After(time.Now()) {
			delete(engine.resolves, existingKey)
		}
	}
	engine.resolveMu.Unlock()
	close(ready)
	return media, nil
}
