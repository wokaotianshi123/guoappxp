package core

import (
	"context"
	"os"
	"path/filepath"
	"testing"
)

func TestSourceDevicesPersistsAcrossEngineRestart(t *testing.T) {
	const source = "devicepersist"
	dataDir := t.TempDir()
	moduleDir := filepath.Join(dataDir, "modules", source)
	if err := os.MkdirAll(moduleDir, 0o700); err != nil {
		t.Fatal(err)
	}
	manifest := `{"id":"devicepersist","name":"设备持久化","version":"1.0.0","runtime":"js","api":1,"adult":false,"capabilities":["catalog","detail","devices","catalogState"]}`
	code := `
const key = "state";
function read() {
  const raw = host.cacheGet(key);
  return raw === null ? null : JSON.parse(raw);
}
module.exports = {
  categories() { return []; },
  catalogPage() { return { items: [], hasMore: false }; },
  detail() { return { drama: { sourceId: "x", title: "x" }, chapters: [] }; },
  devices(register) {
    let state = read() || {};
    if (register) {
      state.ready = true;
      host.cacheSet(key, JSON.stringify(state), 0);
    }
    return state.ready === true;
  },
  catalogState() { return read() || { ready: false }; },
  restoreCatalogState(raw) {
    host.cacheSet(key, JSON.stringify(raw || {}), 0);
    return null;
  }
};`
	if err := os.WriteFile(filepath.Join(moduleDir, moduleManifest), []byte(manifest), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(moduleDir, moduleEntry), []byte(code), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		Unregister(source)
		loadedModules.Lock()
		delete(loadedModules.ids, source)
		loadedModules.Unlock()
	})
	newEngine := func() *nativeEngine {
		downloader := &Downloader{cfg: Config{dataDir: dataDir}}
		downloader.loadModules()
		return &nativeEngine{
			downloader:     downloader,
			directory:      dataDir,
			cacheDirectory: t.TempDir(),
		}
	}
	readiness := func(engine *nativeEngine, register bool) bool {
		result, err := engine.sourceDevices(context.Background(), source, register)
		if err != nil {
			t.Fatal(err)
		}
		ready, _ := result["ready"].(bool)
		return ready
	}

	first := newEngine()
	if readiness(first, false) {
		t.Fatal("fresh provider should not be registered")
	}
	if !readiness(first, true) {
		t.Fatal("registration did not complete")
	}
	restarted := newEngine()
	restarted.loadCatalogCache()
	if !readiness(restarted, false) {
		t.Fatal("registered device state was not restored after restart")
	}
}
