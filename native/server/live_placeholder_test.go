package main

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// 转码刚启动时清单还没落盘：/api/live 要长轮询等一会儿，不能回 404 或空清单，
// 否则 hls.js 会报 manifestLoadError / levelEmptyError（本地服务版官方免费短剧
// 黑屏就是这个原因）。
func TestHandleLiveWaitsForTranscodePlaylist(t *testing.T) {
	const key = "test-live-wait"
	dir := t.TempDir()
	job := &transcodeJob{dir: dir, done: make(chan struct{}), lastUsed: time.Now()}
	transcoder.mu.Lock()
	transcoder.jobs[key] = job
	transcoder.mu.Unlock()
	defer func() {
		transcoder.mu.Lock()
		delete(transcoder.jobs, key)
		transcoder.mu.Unlock()
	}()

	previous := livePlaylistWait
	livePlaylistWait = 2 * time.Second
	defer func() { livePlaylistWait = previous }()

	// 300ms 后 ffmpeg 产出清单，请求应等到它然后返回真清单。
	go func() {
		time.Sleep(300 * time.Millisecond)
		_ = os.WriteFile(filepath.Join(dir, "index.m3u8"),
			[]byte("#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXTINF:4,\nseg_00000.ts\n"), 0o600)
	}()

	recorder := httptest.NewRecorder()
	started := time.Now()
	handleLive(recorder, httptest.NewRequest(http.MethodGet, "/api/live/"+key+"/index.m3u8", nil))
	if recorder.Code != http.StatusOK {
		t.Fatalf("状态码 = %d，期望 200", recorder.Code)
	}
	if elapsed := time.Since(started); elapsed < 250*time.Millisecond {
		t.Fatalf("没有等待转码：耗时 %v", elapsed)
	}
	body := recorder.Body.String()
	if !strings.Contains(body, "#EXTINF") || !strings.Contains(body, "seg_00000.ts") {
		t.Fatalf("返回的不是真实清单：%q", body)
	}

	// ffmpeg 已退出且没有清单：真失败，返回 502 让前端能区分。
	_ = os.Remove(filepath.Join(dir, "index.m3u8"))
	job.mu.Lock()
	job.finished = true
	job.mu.Unlock()
	failed := httptest.NewRecorder()
	handleLive(failed, httptest.NewRequest(http.MethodGet, "/api/live/"+key+"/index.m3u8", nil))
	if failed.Code != http.StatusBadGateway {
		t.Fatalf("转码失败时状态码 = %d，期望 502", failed.Code)
	}
}
