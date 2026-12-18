package core

import (
	"bytes"
	"context"
	"crypto/rsa"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"math/big"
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

func TestLxMusicOfficialInitedObjectAndPromiseEvents(t *testing.T) {
	script := `
const ready = lx.send('inited', {
  openDevTools: false,
  sources: {
    kw: {name: '酷我音乐', type: 'music', actions: ['musicUrl'], qualitys: ['128k']},
    tx: {name: 'QQ音乐', type: 'music', actions: ['musicUrl'], qualitys: ['128k']},
    video: {name: '音乐视频', type: 'video', actions: [], qualitys: []},
  },
});
if (!ready || typeof ready.then !== 'function') {
  throw new Error('lx.send must return a Promise');
}
const listening = lx.on('request', function ({source, action, info}) {
  if (action === 'musicUrl') {
    return lx.utils.crypto.aesEncrypt(
      '0123456789abcdef',
      'aes-128-ecb',
      '0123456789abcdef'
    ).toString('hex');
  }
  return Promise.reject(new Error('unsupported'));
});
if (!listening || typeof listening.then !== 'function') {
  throw new Error('lx.on must return a Promise');
}
`
	engine := &nativeEngine{downloader: &Downloader{client: http.DefaultClient}}
	initialized, err := engine.nativeLxInit(context.Background(), nativeInput{
		LxScriptID: "official-source",
		LxScript:   script,
	})
	if err != nil {
		t.Fatalf("lx init failed: %v", err)
	}
	initMap, _ := initialized.(map[string]any)
	inited, _ := initMap["inited"].(map[string]any)
	sources, _ := inited["sources"].(map[string]any)
	if _, ok := sources["kw"]; !ok {
		t.Fatalf("missing kw in inited sources: %#v", inited)
	}
	request, err := engine.nativeLxRequest(context.Background(), nativeInput{
		LxScriptID: "official-source",
		LxScript:   script,
		LxPlatform: "kw",
		LxAction:   "musicUrl",
		LxInfo:     json.RawMessage(`{"type":"128k","musicInfo":{}}`),
	})
	if err != nil {
		t.Fatalf("lx request failed: %v", err)
	}
	result, _ := request.(map[string]any)
	if value, _ := result["value"].(string); value != "72727e881edcfd0100a718687909b565" {
		t.Fatalf("unexpected no-padding ECB result: %q", value)
	}
}

func TestLxHostAesEcbRejectsPartialBlock(t *testing.T) {
	if _, err := lxAesEncrypt(
		[]byte("short"),
		"aes-128-ecb",
		[]byte("0123456789abcdef"),
		nil,
	); err == nil {
		t.Fatal("expected partial AES ECB block to be rejected")
	}
}

func TestLxRsaEncryptNoPadding(t *testing.T) {
	modulus, ok := new(big.Int).SetString("CAB08BDDF530895A120427BD99CB0BBE0918AE662FD018E0741C871CC63D9872DD34AE2E37FA0DF36A5F04ABBF0D379B7265B6A1C32F225E3E2912B2814C3DE363A5A640554F46B044B1D664B0D363EAB48A7F9FE0DE9791B18548089A4C3E21FA416EA19A93D9FBBEA1B024EF2A5394A46CE2B099FFCE6AD290C53F21EBDE6F", 16)
	if !ok {
		t.Fatal("invalid RSA modulus")
	}
	data, _ := hex.DecodeString("0102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f404142434445464748494a4b4c4d4e4f505152535455565758595a5b5c5d5e5f606162636465666768696a6b6c6d6e6f707172737475767778797a7b7c7d7e7f80")
	want, _ := hex.DecodeString("b9a9e1eea6a1b2fed73dcbd6694d07e7f5e7b7a715e3a47a4f6b5e15702cc3c3e660bb819e52b479276a63318cacbdee526a83ef68a6f9304b32eca57df5cd3219854832bfe7f0d65118ebb66655b2dcc58caeec9656b61273a4f3c64033e9e477cf6fc5b8b03f046d0b501023f4c599f4b4fdb511c96f9b3891c6cf9c326480")
	got, err := lxRSAEncryptRaw(&rsa.PublicKey{N: modulus, E: 65537}, data)
	if err != nil {
		t.Fatalf("rsa encrypt: %v", err)
	}
	if !bytes.Equal(got, want) {
		t.Fatalf("unexpected no-padding RSA ciphertext: %x", got)
	}
}
