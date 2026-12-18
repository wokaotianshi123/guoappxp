package core

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestLxMusicEngineInitRequestAndHostApi(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(response http.ResponseWriter, request *http.Request) {
		response.Header().Set("Content-Type", "application/json")
		_, _ = response.Write([]byte(`{"url":"https://music.example/song"}`))
	}))
	defer server.Close()

	script := fmt.Sprintf(`
/**
 * @name 测试音源
 * @version 1.2.3
 * @author tester
 */
lx.on('request', ({source, action, info}) => {
  if (action === 'musicUrl') {
    return new Promise((resolve, reject) => {
      lx.request(%q, {}, (error, response) => {
        if (error) { reject(error); return; }
        resolve(response.body.url + '?s=' + source + '&h=' + info.musicInfo.hash +
          '&m=' + lx.utils.crypto.md5('abc'));
      });
    });
  }
  return null;
});
lx.send('inited', {sources: ['kw']});
`, server.URL)

	engine := &nativeEngine{downloader: &Downloader{client: http.DefaultClient}}
	initialized, err := engine.nativeLxInit(context.Background(), nativeInput{
		LxScriptID: "test-source",
		LxScript:   script,
	})
	if err != nil {
		t.Fatalf("lx init failed: %v", err)
	}
	initMap, ok := initialized.(map[string]any)
	if !ok {
		t.Fatalf("unexpected init result: %T", initialized)
	}
	if initMap["inited"] == nil {
		t.Fatalf("missing inited result: %#v", initMap)
	}

	request, err := engine.nativeLxRequest(context.Background(), nativeInput{
		LxScriptID: "test-source",
		LxScript:   script,
		LxPlatform: "kw",
		LxAction:   "musicUrl",
		LxInfo:     json.RawMessage(`{"type":"128k","musicInfo":{"hash":"abc"}}`),
	})
	if err != nil {
		t.Fatalf("lx request failed: %v", err)
	}
	result, ok := request.(map[string]any)
	if !ok {
		t.Fatalf("unexpected request result: %T", request)
	}
	value, _ := result["value"].(string)
	if !strings.HasPrefix(value, "https://music.example/song?") {
		t.Fatalf("unexpected url: %q", value)
	}
	if !strings.Contains(value, "h=abc") || !strings.Contains(value, "m=900150983cd24fb0d6963f7d28e17f72") {
		t.Fatalf("music info or md5 missing: %q", value)
	}
}

func TestLxMusicDelayedInitAndAesHost(t *testing.T) {
	script := `
setTimeout(function () {
  lx.send('inited', {sources: ['tx']});
}, 10);
lx.on('request', function ({action}) {
  if (action === 'musicUrl') {
    return lx.utils.crypto.aesEncrypt(
      'abc',
      'aes-128-cbc',
      '1234567890123456',
      '1234567890123456'
    ).toString('hex');
  }
  return null;
});
`
	engine := &nativeEngine{downloader: &Downloader{client: http.DefaultClient}}
	initialized, err := engine.nativeLxInit(context.Background(), nativeInput{
		LxScriptID: "delayed-source",
		LxScript:   script,
	})
	if err != nil {
		t.Fatalf("lx init failed: %v", err)
	}
	initMap, ok := initialized.(map[string]any)
	if !ok || initMap["inited"] == nil {
		t.Fatalf("missing delayed inited result: %#v", initialized)
	}
	request, err := engine.nativeLxRequest(context.Background(), nativeInput{
		LxScriptID: "delayed-source",
		LxScript:   script,
		LxPlatform: "tx",
		LxAction:   "musicUrl",
		LxInfo:     json.RawMessage(`{"type":"128k","musicInfo":{}}`),
	})
	if err != nil {
		t.Fatalf("lx request failed: %v", err)
	}
	result, _ := request.(map[string]any)
	if value, _ := result["value"].(string); value != "f479efae2d41d23227f61e675fced95c" {
		t.Fatalf("unexpected aes result: %q", value)
	}
}
