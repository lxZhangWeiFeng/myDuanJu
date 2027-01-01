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
		return moduleIndexEntry{ID: id, Name: id, API: api, Repo: repo, Tag: "v1.1.0", SHA256: hashes}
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
			case strings.HasPrefix(address, "https://cdn.jsdelivr.net/gh/owner/jsexample@v1.1.0/"):
				if staleMirror.Load() {
					return testHTTPResponse(request, http.StatusOK, nil, "stale"), nil
				}
				return testHTTPResponse(request, http.StatusOK, nil, string(file)), nil
			case strings.HasPrefix(address, "https://raw.githubusercontent.com/owner/jsexample/v1.1.0/"):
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
	if err != nil || info.ID != "jsexample" || info.Version != "1.1.0" || info.Token == "" || rawFileHits.Load() != 0 {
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
		"jsexample/" + moduleManifest: {Data: []byte(strings.Replace(string(files[moduleManifest]), `"version": "1.1.0"`, `"version": "0.9.0"`, 1))},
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
	if info, err := engine.prepareModule(ctx, "", "", "jsexample", false, repo.ID); err != nil || info.Version != "1.1.0" {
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

func TestModuleIndexDirectEntriesIgnorePath(t *testing.T) {
	for _, test := range []struct{ name, assets string }{
		{"package", `"packageUrl":"demo.zip"`},
		{"package_alias", `"url":"demo.zip"`},
		{"files", `"manifestUrl":"manifest.json","entryUrl":"main.js"`},
	} {
		t.Run(test.name, func(t *testing.T) {
			raw := []byte(`{"format":1,"modules":[{"id":"demo","name":"Demo","version":"1.1.0","path":"group/demo",` + test.assets + `}]}`)
			index, err := parseRepositoryIndex(raw, "https://example.com/index.json")
			if err != nil || len(index.items) != 1 || index.items[0].ID != "demo" || index.items[0].Version != "1.1.0" || index.items[0].Path != "" {
				t.Fatalf("direct entry = %+v, err = %v", index.items, err)
			}
		})
	}
}

func TestModuleIndexRepositoryEntryVersions(t *testing.T) {
	for _, test := range []struct{ name, version, tag, want string }{
		{"from_tag", "", "v1.1.0", "1.1.0"},
		{"explicit", "1.2.0", "v1.1.0", "1.2.0"},
		{"prefixed", "v1.1.0", "v1.1.0", ""},
		{"incomplete", "1.1", "v1.1.0", ""},
		{"newline", "1.1.0\n", "v1.1.0", ""},
		{"too_long", "1234567890.1.0", "v1.1.0", ""},
		{"from_tag_too_long", "", "v1234567890.1.0", ""},
	} {
		t.Run(test.name, func(t *testing.T) {
			entry := moduleIndexEntry{
				ID: "demo", Name: "Demo", Version: test.version, API: moduleAPIVersion,
				Repo: "owner/demo", Tag: test.tag, Path: "group/demo",
				SHA256: map[string]string{moduleManifest: strings.Repeat("0", 64), moduleEntry: strings.Repeat("0", 64)},
			}
			raw, err := json.Marshal(map[string]any{"format": moduleIndexFormat, "modules": []moduleIndexEntry{entry}})
			if err != nil {
				t.Fatal(err)
			}
			index, err := parseRepositoryIndex(raw, "https://example.com/index.json")
			if err != nil {
				t.Fatal(err)
			}
			if test.want == "" {
				if len(index.items) != 0 {
					t.Fatalf("invalid version was not filtered: %+v", index.items)
				}
				return
			}
			if len(index.items) != 1 || index.items[0].Version != test.want {
				t.Fatalf("entries = %+v, want version %q", index.items, test.want)
			}
		})
	}
}

func TestValidModuleIndexPath(t *testing.T) {
	for _, test := range []struct {
		name, value string
		want        bool
	}{
		{"empty", "", true},
		{"single", "demo", true},
		{"nested", "Group-1/demo_2.3", true},
		{"max_length", strings.Repeat("a", 127) + "/" + strings.Repeat("b", 128), true},
		{"too_long", strings.Repeat("a", 257), false},
		{"dot", ".", false},
		{"parent", "..", false},
		{"parent_segment", "a/../b", false},
		{"dot_segment", "a/./b", false},
		{"absolute", "/a", false},
		{"trailing_slash", "a/", false},
		{"empty_segment", "a//b", false},
		{"fragment", "a#frag", false},
		{"space", "a b", false},
		{"encoded_slash", "a%2fb", false},
		{"query", "a?x=1", false},
		{"backslash", `a\b`, false},
	} {
		t.Run(test.name, func(t *testing.T) {
			if got := validModuleIndexPath(test.value); got != test.want {
				t.Fatalf("validModuleIndexPath(%q) = %v, want %v", test.value, got, test.want)
			}
		})
	}
}

func TestModuleIndexSubdirectoryPathInstallAndValidation(t *testing.T) {
	example := filepath.Join("..", "module_example", "jsexample")
	manifest, err := os.ReadFile(filepath.Join(example, moduleManifest))
	if err != nil {
		t.Fatal(err)
	}
	code, err := os.ReadFile(filepath.Join(example, moduleEntry))
	if err != nil {
		t.Fatal(err)
	}
	nestedManifest := []byte(strings.Replace(string(manifest), `"jsexample"`, `"nested"`, 1))
	hashOf := func(data []byte) string {
		sum := sha256.Sum256(data)
		return hex.EncodeToString(sum[:])
	}
	baseSums := map[string]string{moduleManifest: hashOf(manifest), moduleEntry: hashOf(code)}
	nestedSums := map[string]string{moduleManifest: hashOf(nestedManifest), moduleEntry: hashOf(code)}
	entry := func(id, version, path string, hashes map[string]string) moduleIndexEntry {
		return moduleIndexEntry{
			ID:      id,
			Name:    id,
			Version: version,
			API:     moduleAPIVersion,
			Repo:    "owner/pack",
			Tag:     "v2.0.0",
			Path:    path,
			SHA256:  hashes,
		}
	}
	index, err := json.Marshal(map[string]any{"format": moduleIndexFormat, "modules": []moduleIndexEntry{
		entry("jsexample", "1.1.0", "jsexample", baseSums),
		entry("nested", "1.1.0", "group/nested", nestedSums),
		entry("escape", "1.1.0", "../escape", baseSums),
		entry("abs", "1.1.0", "/abs", baseSums),
		entry("trailing", "1.1.0", "trailing/", baseSums),
		entry("empty_seg", "1.1.0", "a//b", baseSums),
		entry("dot_seg", "1.1.0", "a/./b", baseSums),
		entry("query_seg", "1.1.0", "a?x=1", baseSums),
		entry("backslash", "1.1.0", `a\b`, baseSums),
		entry("too_long", "1.1.0", strings.Repeat("a", 257), baseSums),
	}})
	if err != nil {
		t.Fatal(err)
	}
	files := map[string][]byte{
		"jsexample/" + moduleManifest:    manifest,
		"jsexample/" + moduleEntry:       code,
		"group/nested/" + moduleManifest: nestedManifest,
		"group/nested/" + moduleEntry:    code,
	}
	var rawHits atomic.Int32
	var staleMirror atomic.Bool
	client := &http.Client{Transport: roundTripFunc(func(request *http.Request) (*http.Response, error) {
		address := request.URL.String()
		switch address {
		case formerOfficialRepositoryURL:
			return testHTTPResponse(request, http.StatusBadGateway, nil, "down"), nil
		case "https://cdn.jsdelivr.net/gh/guoapp-modules/index@main/index.json":
			return testHTTPResponse(request, http.StatusOK, nil, string(index)), nil
		}
		for prefix, isRaw := range map[string]bool{
			"https://cdn.jsdelivr.net/gh/owner/pack@v2.0.0/":       false,
			"https://raw.githubusercontent.com/owner/pack/v2.0.0/": true,
		} {
			if rel, ok := strings.CutPrefix(address, prefix); ok {
				data := files[rel]
				if data == nil {
					return testHTTPResponse(request, http.StatusNotFound, nil, "missing"), nil
				}
				if !isRaw && staleMirror.Load() {
					return testHTTPResponse(request, http.StatusOK, nil, "stale"), nil
				}
				if isRaw {
					rawHits.Add(1)
				}
				return testHTTPResponse(request, http.StatusOK, nil, string(data)), nil
			}
		}
		return testHTTPResponse(request, http.StatusNotFound, nil, "missing"), nil
	})}
	engine := &nativeEngine{downloader: &Downloader{cfg: Config{dataDir: t.TempDir()}, client: client}, cacheDirectory: t.TempDir()}
	ctx := t.Context()
	states, err := engine.saveModuleRepository(ModuleRepository{Name: "合集仓库", URL: formerOfficialRepositoryURL, Enabled: true})
	if err != nil || len(states) != 1 {
		t.Fatalf("保存订阅源失败：%+v，%v", states, err)
	}
	repo := states[0].ModuleRepository
	parsed, err := engine.repositoryIndex(ctx, repo, false)
	if err != nil || len(parsed.items) != 2 || parsed.items[0].ID != "jsexample" || parsed.items[0].Path != "jsexample" ||
		parsed.items[1].ID != "nested" || parsed.items[1].Path != "group/nested" {
		t.Fatalf("parsed = %+v, err = %v", parsed.items, err)
	}
	if info, err := engine.prepareModule(ctx, "", "", "jsexample", false, repo.ID); err != nil || info.ID != "jsexample" || info.Version != "1.1.0" || rawHits.Load() != 0 {
		t.Fatalf("单层子目录模块准备失败：%+v，%v，原始地址请求 %d 次", info, err, rawHits.Load())
	}
	staleMirror.Store(true)
	if info, err := engine.prepareModule(ctx, "", "", "nested", false, repo.ID); err != nil || info.ID != "nested" || info.Version != "1.1.0" || rawHits.Load() != 2 {
		t.Fatalf("多层子目录模块镜像回退失败：%+v，%v，原始地址请求 %d 次", info, err, rawHits.Load())
	}
	for _, rejected := range []string{"escape", "abs", "trailing", "empty_seg", "dot_seg", "query_seg", "backslash", "too_long"} {
		if _, err := engine.prepareModule(ctx, "", "", rejected, false, repo.ID); err == nil || !strings.Contains(err.Error(), "没有 "+rejected) {
			t.Fatalf("非法路径 %s 未被过滤：%v", rejected, err)
		}
	}
}
