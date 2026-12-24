package core

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"testing/fstest"
)

func TestModuleIndexInstallFallsBackAndVerifies(t *testing.T) {
	example := filepath.Join("..", "module_example", "jsexample")
	files := map[string][]byte{}
	sums := map[string]string{}
	for _, name := range []string{moduleManifest, moduleEntry} {
		data, err := os.ReadFile(filepath.Join(example, name))
		if err != nil {
			t.Fatal(err)
		}
		sum := sha256.Sum256(data)
		files[name], sums[name] = data, hex.EncodeToString(sum[:])
	}
	entry := func(id, repo string, api int, hashes map[string]string) moduleIndexEntry {
		return moduleIndexEntry{ID: id, Name: id, API: api, Repo: repo, Tag: "v1.0.0", SHA256: hashes}
	}
	wrong := map[string]string{moduleManifest: strings.Repeat("0", 64), moduleEntry: strings.Repeat("0", 64)}
	index, err := json.Marshal(map[string]any{"format": moduleIndexFormat, "modules": []moduleIndexEntry{
		entry("jsexample", "owner/jsexample", moduleAPIVersion, sums),
		entry("future", "owner/jsexample", moduleAPIVersion+1, sums),
		entry("renamed", "owner/jsexample", moduleAPIVersion, sums),
		entry("tampered", "owner/jsexample", moduleAPIVersion, wrong),
		entry("bad-repo", "../jsexample", moduleAPIVersion, sums),
	}})
	if err != nil {
		t.Fatal(err)
	}
	var rawFileHits atomic.Int32
	var staleMirror atomic.Bool
	client := &http.Client{Transport: roundTripFunc(func(request *http.Request) (*http.Response, error) {
		address := request.URL.String()
		switch address {
		case formerOfficialRepositoryURL:
			return testHTTPResponse(request, http.StatusBadGateway, nil, "down"), nil
		case "https://cdn.jsdelivr.net/gh/guoapp-modules/index@main/index.json":
			return testHTTPResponse(request, http.StatusOK, nil, string(index)), nil
		}
		if file := files[filepath.Base(request.URL.Path)]; file != nil {
			switch {
			case strings.HasPrefix(address, "https://cdn.jsdelivr.net/gh/owner/jsexample@v1.0.0/"):
				if staleMirror.Load() {
					return testHTTPResponse(request, http.StatusOK, nil, "stale"), nil
				}
				return testHTTPResponse(request, http.StatusOK, nil, string(file)), nil
			case strings.HasPrefix(address, "https://raw.githubusercontent.com/owner/jsexample/v1.0.0/"):
				rawFileHits.Add(1)
				return testHTTPResponse(request, http.StatusOK, nil, string(file)), nil
			}
		}
		return testHTTPResponse(request, http.StatusNotFound, nil, "missing"), nil
	})}
	engine := &nativeEngine{downloader: &Downloader{cfg: Config{dataDir: t.TempDir()}, client: client}, cacheDirectory: t.TempDir()}
	ctx := t.Context()
	states, err := engine.saveModuleRepository(ModuleRepository{Name: "手动添加", URL: formerOfficialRepositoryURL, Enabled: true})
	if err != nil || len(states) != 1 {
		t.Fatalf("保存原仓库链接失败：%+v，%v", states, err)
	}
	repo := states[0].ModuleRepository
	indexState, err := engine.repositoryIndex(ctx, repo, false)
	entries := indexState.items
	if err != nil || indexState.mirror != 1 || len(entries) != 3 || entries[0].ID != "jsexample" || entries[1].ID != "renamed" || entries[2].ID != "tampered" {
		t.Fatalf("index = %+v, %v", entries, err)
	}
	info, err := engine.prepareModule(ctx, "", "", "jsexample", false, repo.ID)
	if err != nil || info.ID != "jsexample" || info.Version != "1.0.0" || info.Token == "" || rawFileHits.Load() != 0 {
		t.Fatalf("准备模块未复用索引镜像：%+v，%v，原始地址请求 %d 次", info, err, rawFileHits.Load())
	}
	staleMirror.Store(true)
	if info, err := engine.prepareModule(ctx, "", "", "jsexample", false, repo.ID); err != nil || info.ID != "jsexample" || rawFileHits.Load() != 2 {
		t.Fatalf("镜像文件校验失败后未回退：%+v，%v，原始地址请求 %d 次", info, err, rawFileHits.Load())
	}
	if _, err := engine.prepareModule(ctx, "", "", "renamed", false, repo.ID); err == nil || !strings.Contains(err.Error(), "实际是模块 jsexample") {
		t.Fatalf("renamed error = %v", err)
	}
	if _, err := engine.prepareModule(ctx, "", "", "tampered", false, repo.ID); err == nil || !strings.Contains(err.Error(), "校验不符") {
		t.Fatalf("tampered error = %v", err)
	}
	if _, err := engine.prepareModule(ctx, "", "", "future", false, repo.ID); err == nil || !strings.Contains(err.Error(), "没有 future") {
		t.Fatalf("future error = %v", err)
	}

	previous := bundledModules
	bundledModules = fstest.MapFS{
		"jsexample/" + moduleManifest: {Data: []byte(strings.Replace(string(files[moduleManifest]), `"version": "1.0.0"`, `"version": "0.9.0"`, 1))},
		"jsexample/" + moduleEntry:    {Data: files[moduleEntry]},
	}
	t.Cleanup(func() { bundledModules = previous })
	store, err := engine.moduleStore(ctx, moduleIndexOptions{})
	items, _ := store["items"].([]moduleIndexEntry)
	if err != nil || len(items) != 4 || !items[0].Bundled || items[0].Version != "0.9.0" || items[1].Bundled || items[1].ID != "jsexample" {
		t.Fatalf("store with bundled and indexed copies = %+v, %v", items, err)
	}
	if info, err := engine.prepareModule(ctx, "", "", "jsexample", true); err != nil || info.Version != "0.9.0" {
		t.Fatalf("bundled prepare = %+v, %v", info, err)
	}
	if info, err := engine.prepareModule(ctx, "", "", "jsexample", false, repo.ID); err != nil || info.Version != "1.0.0" {
		t.Fatalf("indexed prepare beside bundled = %+v, %v", info, err)
	}
	if _, err := engine.prepareModule(ctx, "", "", "renamed", true); err == nil || !strings.Contains(err.Error(), "没有内置 renamed") {
		t.Fatalf("missing bundled error = %v", err)
	}
	if _, err := parseRepositoryIndex([]byte(`{"format": 2, "modules": []}`), repo.URL); err == nil || !strings.Contains(err.Error(), "更新应用") {
		t.Fatalf("format error = %v", err)
	}
}

func TestModuleIndexMirrorsMatchFilePatterns(t *testing.T) {
	addresses := repositoryAddresses("https://raw.githubusercontent.com/owner/repo/main/index.json")
	if len(addresses) != len(moduleFileAddresses) {
		t.Fatalf("index mirrors (%d) != file mirrors (%d)", len(addresses), len(moduleFileAddresses))
	}
}

func TestModuleIndexWithoutRepositoriesSkipsNetwork(t *testing.T) {
	example := filepath.Join("..", "module_example", "jsexample")
	manifest, err := os.ReadFile(filepath.Join(example, moduleManifest))
	if err != nil {
		t.Fatal(err)
	}
	code, err := os.ReadFile(filepath.Join(example, moduleEntry))
	if err != nil {
		t.Fatal(err)
	}

	var hits atomic.Int32
	client := &http.Client{Transport: roundTripFunc(func(request *http.Request) (*http.Response, error) {
		hits.Add(1)
		return testHTTPResponse(request, http.StatusInternalServerError, nil, "这里不应收到请求"), nil
	})}

	previousBundled := bundledModules
	bundledModules = fstest.MapFS{
		"jsexample/" + moduleManifest: {Data: manifest},
		"jsexample/" + moduleEntry:    {Data: code},
	}
	t.Cleanup(func() { bundledModules = previousBundled })

	engine := &nativeEngine{downloader: &Downloader{cfg: Config{dataDir: t.TempDir()}, client: client}, cacheDirectory: t.TempDir()}
	ctx := t.Context()

	store, err := engine.moduleStore(ctx, moduleIndexOptions{})
	if err != nil {
		t.Fatalf("moduleStore error = %v", err)
	}
	items, _ := store["items"].([]moduleIndexEntry)
	if len(items) != 1 || !items[0].Bundled || items[0].ID != "jsexample" {
		t.Fatalf("store items = %+v", items)
	}
	repositories := store["repositories"].([]moduleRepositoryStatus)
	alternatives := store["alternatives"].([]moduleIndexEntry)
	if repositories == nil || len(repositories) != 0 || alternatives == nil || len(alternatives) != 0 {
		t.Fatalf("无订阅源时应返回两个空列表：%+v", store)
	}
	if info, err := engine.prepareModule(ctx, "", "", "jsexample", true); err != nil || info.ID != "jsexample" {
		t.Fatalf("bundled prepare = %+v, %v", info, err)
	}
	if _, err := engine.prepareModule(ctx, "", "", "jsexample", false); err == nil || !strings.Contains(err.Error(), "未指定订阅源") {
		t.Fatalf("online prepare error = %v", err)
	}
	if hits.Load() != 0 {
		t.Fatalf("expected 0 online index requests, got %d", hits.Load())
	}
}
