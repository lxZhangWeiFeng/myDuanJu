package core

import (
	"context"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"testing/fstest"
)

func TestBundledModulesInstallRespectRemovalAndVersions(t *testing.T) {
	example := filepath.Join("..", "module_example", "jsexample")
	manifest, err := os.ReadFile(filepath.Join(example, moduleManifest))
	if err != nil {
		t.Fatal(err)
	}
	code, err := os.ReadFile(filepath.Join(example, moduleEntry))
	if err != nil {
		t.Fatal(err)
	}
	withVersion := func(version string) []byte {
		return []byte(strings.Replace(string(manifest), `"version": "1.0.0"`, `"version": "`+version+`"`, 1))
	}
	if string(withVersion("9.9.9")) == string(manifest) {
		t.Fatal("example manifest format changed")
	}
	previous := bundledModules
	bundledModules = fstest.MapFS{
		"jsexample/" + moduleManifest: {Data: withVersion("1.2.0")},
		"jsexample/" + moduleEntry:    {Data: code},
	}
	t.Cleanup(func() { bundledModules = previous })

	client := &http.Client{Transport: roundTripFunc(func(request *http.Request) (*http.Response, error) {
		return testHTTPResponse(request, http.StatusBadGateway, nil, "down"), nil
	})}
	engine := &nativeEngine{downloader: &Downloader{cfg: Config{dataDir: t.TempDir()}, client: client}, cacheDirectory: t.TempDir()}
	if _, err := engine.saveModuleRepository(ModuleRepository{Name: "离线订阅源", URL: "https://example.com/index.json", Enabled: true}); err != nil {
		t.Fatal(err)
	}
	d := engine.downloader
	t.Cleanup(func() {
		if _, err := engine.uninstallModule("jsexample"); err != nil {
			t.Fatal(err)
		}
	})
	installedVersion := func() string {
		module, err := readModule(filepath.Join(d.moduleRoot(), "jsexample"))
		if err != nil {
			return ""
		}
		return module.manifest.Version
	}

	d.loadModules()
	if installedVersion() != "1.2.0" || !nativeSourceAvailable("jsexample") {
		t.Fatalf("first launch installed %q", installedVersion())
	}

	if _, err := engine.uninstallModule("jsexample"); err != nil {
		t.Fatal(err)
	}
	d.loadModules()
	if installedVersion() != "" || nativeSourceAvailable("jsexample") {
		t.Fatal("removed bundled module came back on launch")
	}

	store, err := engine.moduleStore(context.Background(), moduleIndexOptions{})
	items, _ := store["items"].([]moduleIndexEntry)
	states, _ := store["repositories"].([]moduleRepositoryStatus)
	if err != nil || len(items) != 1 || !items[0].Bundled || items[0].Version != "1.2.0" || len(states) != 1 || states[0].LastError == "" || store["warning"] != nil {
		t.Fatalf("store = %+v, %v", store, err)
	}
	prepared, err := engine.prepareModule(context.Background(), "", "", "jsexample", true)
	if err != nil || prepared.Version != "1.2.0" {
		t.Fatalf("prepare bundled = %+v, %v", prepared, err)
	}
	if _, err := engine.installModule(prepared.Token); err != nil {
		t.Fatal(err)
	}
	if d.removedBundledModules()["jsexample"] {
		t.Fatal("reinstall did not clear the removal mark")
	}

	loadedModules.Lock()
	err = d.writeModuleLocked("jsexample", withVersion("2.0.0"), code)
	loadedModules.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	d.loadModules()
	if installedVersion() != "2.0.0" {
		t.Fatalf("newer user install was replaced by %q", installedVersion())
	}

	loadedModules.Lock()
	err = d.writeModuleLocked("jsexample", withVersion("1.1.0"), code)
	loadedModules.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	d.loadModules()
	if installedVersion() != "1.2.0" {
		t.Fatalf("older install was not upgraded, got %q", installedVersion())
	}
}

func TestNewerModuleVersion(t *testing.T) {
	cases := []struct {
		candidate, current string
		newer              bool
	}{
		{"1.0.1", "1.0.0", true},
		{"1.10.0", "1.9.9", true},
		{"1.0.0", "1.0.0", false},
		{"1.0.0", "1.0.1", false},
		{"1.0.0", "dev", false},
		{"latest", "1.0.0", false},
	}
	for _, item := range cases {
		if got := newerModuleVersion(item.candidate, item.current); got != item.newer {
			t.Errorf("newerModuleVersion(%q, %q) = %v", item.candidate, item.current, got)
		}
	}
}

func TestInstallBundledModulesDoesNotCompileInstalledJavaScript(t *testing.T) {
	id := "lazycompiletest"
	manifest := []byte(`{"id":"lazycompiletest","name":"懒编译测试","version":"1.0.0","runtime":"js","api":1,"adult":false,"hosts":["lazy.example.invalid"],"baseUrl":"https://lazy.example.invalid"}`)
	code := []byte("module.exports = {};")
	previous := bundledModules
	bundledModules = fstest.MapFS{
		id + "/" + moduleManifest: {Data: manifest},
		id + "/" + moduleEntry:    {Data: code},
	}
	t.Cleanup(func() { bundledModules = previous })

	root := t.TempDir()
	installed := filepath.Join(root, moduleDirectory, id)
	if err := os.MkdirAll(installed, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(installed, moduleManifest), manifest, 0o600); err != nil {
		t.Fatal(err)
	}
	invalidJavaScript := []byte("module.exports = {")
	if err := os.WriteFile(filepath.Join(installed, moduleEntry), invalidJavaScript, 0o600); err != nil {
		t.Fatal(err)
	}
	d := &Downloader{cfg: Config{dataDir: root}}
	d.installBundledModulesLocked()
	actual, err := os.ReadFile(filepath.Join(installed, moduleEntry))
	if err != nil {
		t.Fatal(err)
	}
	if string(actual) != string(invalidJavaScript) {
		t.Fatalf("检查已安装版本时编译了 JS 并替换模块：%s", actual)
	}
}
