package core

import (
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"testing/fstest"
)

func TestBundledHongguoModuleCloudUpdate(t *testing.T) {
	manifest, err := os.ReadFile(filepath.Join("..", "..", "modules", "hongguo", "manifest.json"))
	if err != nil {
		t.Fatal(err)
	}
	code, err := os.ReadFile(filepath.Join("..", "..", "modules", "hongguo", "main.js"))
	if err != nil {
		t.Fatal(err)
	}
	versioned := func(version string) []byte {
		var value map[string]any
		if err := json.Unmarshal(manifest, &value); err != nil {
			t.Fatal(err)
		}
		value["version"] = version
		raw, err := json.Marshal(value)
		if err != nil {
			t.Fatal(err)
		}
		return raw
	}
	publicKey, privateKey, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	release := func(version string, key ed25519.PrivateKey) ([]byte, managedModuleRelease) {
		pkg, err := zipModuleFiles(versioned(version), code)
		if err != nil {
			t.Fatal(err)
		}
		sum := sha256.Sum256(pkg)
		return pkg, managedModuleRelease{
			Version: version,
			SHA256:  hex.EncodeToString(sum[:]),
			Sig:     base64.StdEncoding.EncodeToString(ed25519.Sign(key, pkg)),
			Path:    "hongguo-" + version + ".zip",
		}
	}
	pkg117, rel117 := release("1.0.17", privateKey)
	latest, err := json.Marshal(managedModuleManifest{
		Format: managedModuleFormat,
		APIs:   map[string]managedModuleRelease{"1": rel117},
	})
	if err != nil {
		t.Fatal(err)
	}
	server := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		switch request.URL.Path {
		case "/v1/modules/hongguo/latest.json":
			_, _ = writer.Write(latest)
		case "/v1/modules/hongguo/" + rel117.Path:
			_, _ = writer.Write(pkg117)
		default:
			http.NotFound(writer, request)
		}
	}))
	t.Cleanup(server.Close)

	previousBundled := bundledModules
	bundledModules = fstest.MapFS{
		"hongguo/manifest.json": {Data: manifest},
		"hongguo/main.js":       {Data: code},
	}
	t.Cleanup(func() { bundledModules = previousBundled })
	previousServer, previousKey := nativeModuleUpdateServer, nativeModuleUpdatePublicKey
	nativeModuleUpdateServer = server.URL
	nativeModuleUpdatePublicKey = base64.StdEncoding.EncodeToString(publicKey)
	t.Cleanup(func() {
		nativeModuleUpdateServer = previousServer
		nativeModuleUpdatePublicKey = previousKey
	})

	dataDir := t.TempDir()
	engine := &nativeEngine{
		downloader: &Downloader{
			cfg:         Config{dataDir: dataDir},
			client:      server.Client(),
			diagnostics: newDiagnosticLog(dataDir),
		},
		cacheDirectory: t.TempDir(),
	}
	d := engine.downloader
	t.Cleanup(func() {
		_, _ = engine.uninstallModule(managedModuleID)
	})
	d.loadModules()

	result, err := engine.updateBundledModules(context.Background())
	if err != nil || !result.Updated || result.ID != managedModuleID || result.Version != "1.0.17" {
		t.Fatalf("update = %+v, %v", result, err)
	}
	installed, err := readModule(filepath.Join(d.moduleRoot(), managedModuleID))
	if err != nil || installed.manifest.Version != "1.0.17" {
		t.Fatalf("installed version = %v, %v", installed, err)
	}
	repeat, err := engine.updateBundledModules(context.Background())
	if err != nil || repeat.Updated {
		t.Fatalf("same version triggered update: %+v, %v", repeat, err)
	}

	_, otherPrivateKey, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	pkg118, rel118 := release("1.0.18", otherPrivateKey)
	badLatest, err := json.Marshal(managedModuleManifest{
		Format: managedModuleFormat,
		APIs:   map[string]managedModuleRelease{"1": rel118},
	})
	if err != nil {
		t.Fatal(err)
	}
	badServer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		switch request.URL.Path {
		case "/v1/modules/hongguo/latest.json":
			_, _ = writer.Write(badLatest)
		case "/v1/modules/hongguo/" + rel118.Path:
			_, _ = writer.Write(pkg118)
		default:
			http.NotFound(writer, request)
		}
	}))
	t.Cleanup(badServer.Close)
	nativeModuleUpdateServer = badServer.URL
	rejected, err := engine.updateBundledModules(context.Background())
	if err != nil || rejected.Updated {
		t.Fatalf("tampered signature accepted: %+v, %v", rejected, err)
	}
	installed, err = readModule(filepath.Join(d.moduleRoot(), managedModuleID))
	if err != nil || installed.manifest.Version != "1.0.17" {
		t.Fatalf("installed version changed after bad signature: %v, %v", installed, err)
	}
}
