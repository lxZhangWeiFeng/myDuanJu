package core

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"testing/fstest"
	"testing/synctest"
	"time"
)

const formerOfficialRepositoryURL = "https://raw.githubusercontent.com/guoapp-modules/index/main/index.json"

func TestRepositoryRuntimeSelection(t *testing.T) {
	raw := []byte(`{"format":1,"modules":[
		{"id":"shared","name":"Python","version":"3.0.0","runtime":"python","scriptUrl":"source.py"},
		{"id":"shared","name":"JS","version":"2.0.0","packageUrl":"source.zip"}
	]}`)
	for platform, want := range map[string]string{"ios": "2.0.0", "android": "3.0.0"} {
		index, err := parseRepositoryIndexForPlatform(raw, "https://example.com/index.json", platform)
		if err != nil || len(index.items) != 1 || index.items[0].Version != want {
			t.Errorf("%s 的可用版本不符：%+v %v", platform, index, err)
		}
	}
}

func TestRepositoryDirectEntryValidation(t *testing.T) {
	type packageEntry struct {
		moduleIndexEntry
		PackageURL string `json:"packageUrl"`
	}
	good := packageEntry{moduleIndexEntry: moduleIndexEntry{ID: "demo", Name: "Demo", Version: "1.0.0", API: moduleAPIVersion}, PackageURL: "demo.zip"}
	for _, invalid := range []struct{ name, version string }{
		{"Demo", "9.0.0-beta"}, {"Demo", "9999999999.0.0"}, {strings.Repeat("a", 257), "2.0.0"},
		{"a\x00b", "2.0.0"}, {"a\nb", "2.0.0"}, {"a\r", "2.0.0"},
	} {
		bad := good
		bad.Name, bad.Version = invalid.name, invalid.version
		raw, err := json.Marshal(map[string]any{"format": 1, "modules": []packageEntry{bad, good}})
		if err != nil {
			t.Fatal(err)
		}
		index, err := parseRepositoryIndex(raw, "https://example.com/index.json")
		if err != nil || len(index.items) != 1 || index.items[0].Version != good.Version {
			t.Errorf("无效安装包条目遮蔽了有效版本：%+v %v", index, err)
		}
	}
}

func TestModuleStoreDeadlineRetainsSuccessfulAndBundled(t *testing.T) {
	previous := bundledModules
	bundledModules = fstest.MapFS{
		"local/" + moduleManifest: {Data: []byte(`{"id":"local","name":"内置","version":"1.0.0","adult":false}`)},
		"local/" + moduleEntry:    {Data: []byte("pass")},
	}
	t.Cleanup(func() { bundledModules = previous })
	synctest.Test(t, func(t *testing.T) {
		e := &nativeEngine{directory: t.TempDir(), downloader: &Downloader{client: &http.Client{Transport: roundTripFunc(func(request *http.Request) (*http.Response, error) {
			if request.URL.Path == "/slow" {
				time.Sleep(2 * time.Second)
			}
			return testHTTPResponse(request, 200, nil, `{"format":1,"modules":[{"id":"demo","name":"Demo","version":"1.0.0","packageUrl":"source.zip"}]}`), nil
		})}}}
		_, err := e.saveModuleRepositories([]ModuleRepository{
			{ID: "fast", Name: "快", URL: "https://example.com/fast", Enabled: true},
			{ID: "slow", Name: "慢", URL: "https://example.com/slow", Enabled: true},
		})
		if err != nil {
			t.Fatal(err)
		}
		ctx, cancel := context.WithTimeout(t.Context(), time.Second)
		defer cancel()
		result, err := e.moduleStore(ctx, moduleIndexOptions{})
		if err != nil || !errors.Is(ctx.Err(), context.DeadlineExceeded) {
			t.Fatalf("超时未保留结果：%v %v", err, ctx.Err())
		}
		items := result["items"].([]moduleIndexEntry)
		if len(items) != 2 || !items[0].Bundled || items[1].RepositoryID != "fast" {
			t.Fatalf("模块不完整：%+v", items)
		}
		for _, state := range result["repositories"].([]moduleRepositoryStatus) {
			if (state.LastError != "") != (state.ID == "slow") {
				t.Fatalf("超时状态不符：%+v", state)
			}
		}
		stopped, stop := context.WithCancel(t.Context())
		stop()
		if _, err := e.moduleStore(stopped, moduleIndexOptions{}); !errors.Is(err, context.Canceled) {
			t.Fatalf("主动取消未生效：%v", err)
		}
		retried, err := e.moduleStore(t.Context(), moduleIndexOptions{})
		if err != nil || len(retried["alternatives"].([]moduleIndexEntry)) != 1 {
			t.Fatalf("未能复用慢源的同步结果：%v %v", retried, err)
		}
	})
}

func TestModuleRepositoryNormalizationAndPersistence(t *testing.T) {
	for input, want := range map[string]string{
		" https://GitHub.com/owner/sources.git/ ":                          "https://raw.githubusercontent.com/owner/sources/HEAD/index.json",
		"https://github.com/owner/sources/blob/main/dir/index.json#L1":     "https://raw.githubusercontent.com/owner/sources/main/dir/index.json",
		"https://github.com/owner/sources/raw/feature%2Fbranch/index.json": "https://raw.githubusercontent.com/owner/sources/feature%2Fbranch/index.json",
		"http://EXAMPLE.com:80/a/index.json?build=2#top":                   "http://example.com/a/index.json?build=2",
		"https://GITHUB.COM:443/owner/repo":                                "https://raw.githubusercontent.com/owner/repo/HEAD/index.json",
		"http://WWW.GITHUB.COM:80/owner/repo/raw/main/index.json":          "https://raw.githubusercontent.com/owner/repo/main/index.json",
		"HTTPS://EXAMPLE.COM:443/index.json?build=2#top":                   "https://example.com/index.json?build=2",
		"http://EXAMPLE.COM:0080/index.json":                               "http://example.com/index.json",
		"https://GITHUB.COM:08443/owner/repo":                              "https://github.com:8443/owner/repo",
		"https://[2001:DB8::A]:443/index.json":                             "https://[2001:db8::a]/index.json",
	} {
		got, err := normalizeRepositoryURL(input)
		if err != nil || got != want {
			t.Errorf("normalize %s = %s, %v", input, got, err)
		}
	}
	for _, bad := range []string{
		"file:///index.json", "https://", "https://user:pass@example.com/index.json", "https://@example.com/index.json",
		"https://github.com:/o/r", "https://example.com:0/index.json", "https://example.com:65536/index.json",
		"https://github.com/o/r/issues", "http://example.com/a b", "https://x/" + strings.Repeat("a", 2048),
	} {
		if _, err := normalizeRepositoryURL(bad); err == nil {
			t.Errorf("accepted %s", bad)
		}
	}
	e := &nativeEngine{directory: t.TempDir()}
	if initial := e.moduleRepositoryStatuses(); initial == nil || len(initial) != 0 {
		t.Fatalf("初始订阅源应为空列表：%+v", initial)
	}
	var repo ModuleRepository
	if err := json.Unmarshal([]byte(`{"name":"第三方","url":"https://github.com/o/repo","note":" 备注 ","priority":10}`), &repo); err != nil {
		t.Fatal(err)
	}
	saved, err := e.saveModuleRepository(repo)
	if err != nil || len(saved) != 1 || !strings.HasPrefix(saved[0].ID, "repo_") || !saved[0].Enabled || !saved[0].AutoUpdate || saved[0].Note != "备注" {
		t.Fatalf("save = %+v, %v", saved, err)
	}
	id := saved[0].ID
	if _, err := e.saveModuleRepository(repo); err == nil {
		t.Fatal("accepted duplicate URL")
	}
	repo = saved[0].ModuleRepository
	repo.Enabled = false
	if _, err := e.saveModuleRepository(repo); err != nil {
		t.Fatal(err)
	}
	reopened := &nativeEngine{directory: e.directory}
	loaded := reopened.moduleRepositoryStatuses()
	if len(loaded) != 1 || loaded[0].ID != id || loaded[0].Enabled || loaded[0].URL != "https://raw.githubusercontent.com/o/repo/HEAD/index.json" {
		t.Fatalf("reload = %+v", loaded)
	}
	if items, err := reopened.deleteModuleRepository(id); err != nil || items == nil || len(items) != 0 {
		t.Fatalf("delete = %+v, %v", items, err)
	}
	if raw, err := os.ReadFile(reopened.repositoryConfigPath()); err != nil || string(raw) != "[]" {
		t.Fatalf("删除最后一个订阅源后配置为 %q，错误为 %v", raw, err)
	}
}

func TestModuleRepositoriesIgnoreLegacyOfficialConfig(t *testing.T) {
	engine := &nativeEngine{directory: t.TempDir()}
	file := filepath.Join(engine.directory, moduleRepositoriesFile)
	legacy := ModuleRepository{ID: "official", Priority: 10000, URL: formerOfficialRepositoryURL}
	manual := ModuleRepository{ID: "manual", Name: "手动添加", URL: formerOfficialRepositoryURL, Enabled: true}
	previous, err := json.Marshal([]ModuleRepository{legacy, manual})
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(file, previous, 0o600); err != nil {
		t.Fatal(err)
	}
	if states := engine.moduleRepositoryStatuses(); len(states) != 1 || states[0].ModuleRepository != manual {
		t.Fatalf("旧配置应只保留手动添加的订阅源：%+v", states)
	}
	if raw, err := os.ReadFile(file); err != nil || string(raw) != string(previous) {
		t.Fatalf("读取旧配置时改写了文件：%q，%v", raw, err)
	}

	repos := []ModuleRepository{legacy, manual}
	for i := 1; i <= customRepositoryLimit; i++ {
		repos = append(repos, ModuleRepository{ID: fmt.Sprintf("repo_%d", i), Name: "源", URL: fmt.Sprintf("https://example.com/%d", i)})
	}
	if saved, err := engine.saveModuleRepositories(repos[:len(repos)-1]); err != nil || len(saved) != customRepositoryLimit {
		t.Fatalf("旧条目不应计入订阅源上限：%+v，%v", saved, err)
	}
	if _, err := engine.saveModuleRepositories(repos); err == nil {
		t.Fatal("允许保存超过上限的订阅源")
	}
	if raw, err := os.ReadFile(file); err != nil || strings.Contains(string(raw), `"id":"official"`) {
		t.Fatalf("保存时保留了旧条目：%q，%v", raw, err)
	}
}

func TestModuleRepositoriesParallelCacheAndSelection(t *testing.T) {
	const origin = "https://example.com"
	var fastHits, slowHits, badHits, offHits atomic.Int32
	slowStarted, fastStarted, release := make(chan struct{}), make(chan struct{}), make(chan struct{})
	var slowOnce, fastOnce, releaseOnce sync.Once
	unblock := func() { releaseOnce.Do(func() { close(release) }) }
	client := &http.Client{Transport: roundTripFunc(func(request *http.Request) (*http.Response, error) {
		switch request.URL.Path {
		case "/slow":
			slowHits.Add(1)
			slowOnce.Do(func() { close(slowStarted) })
			<-release
		case "/fast":
			fastHits.Add(1)
			fastOnce.Do(func() { close(fastStarted) })
		case "/off":
			offHits.Add(1)
		case "/bad":
			badHits.Add(1)
			return testHTTPResponse(request, http.StatusServiceUnavailable, nil, "down"), nil
		default:
			return testHTTPResponse(request, http.StatusNotFound, nil, "missing"), nil
		}
		return testHTTPResponse(request, http.StatusOK, nil, `{"format":1,"name":"推荐名","modules":[{"id":"shared","name":"Shared","version":"2.0.0","packageUrl":"mod.zip"}]}`), nil
	})}
	defer unblock()
	e := &nativeEngine{directory: t.TempDir(), downloader: &Downloader{client: client}}
	repos := []ModuleRepository{
		{ID: "fast", Name: "高", URL: origin + "/fast", Enabled: true, Priority: 20},
		{ID: "slow", Name: "低", URL: origin + "/slow", Enabled: true, AutoUpdate: true},
		{ID: "bad", Name: "故障", URL: origin + "/bad", Enabled: true},
		{ID: "off", Name: "关闭", URL: origin + "/off", AutoUpdate: true},
	}
	if _, err := e.saveModuleRepositories(repos); err != nil {
		t.Fatal(err)
	}
	type result struct {
		data map[string]any
		err  error
	}
	fetch := func(options moduleIndexOptions) <-chan result {
		ch := make(chan result, 1)
		go func() { data, err := e.moduleStore(t.Context(), options); ch <- result{data, err} }()
		return ch
	}
	one := fetch(moduleIndexOptions{})
	for _, started := range []<-chan struct{}{slowStarted, fastStarted} {
		select {
		case <-started:
		case <-time.After(2 * time.Second):
			t.Fatal("repositories did not fetch concurrently")
		}
	}
	two := fetch(moduleIndexOptions{})
	unblock()
	for _, ch := range []<-chan result{one, two} {
		res := <-ch
		if res.err != nil {
			t.Fatal(res.err)
		}
		items := res.data["items"].([]moduleIndexEntry)
		alts := res.data["alternatives"].([]moduleIndexEntry)
		states := res.data["repositories"].([]moduleRepositoryStatus)
		if len(items) != 1 || items[0].RepositoryID != "fast" || len(alts) != 1 || alts[0].RepositoryID != "slow" || states[0].LastSyncedAt == 0 || states[0].ModuleCount != 1 {
			t.Fatalf("store = %+v", res.data)
		}
		for _, r := range states {
			if r.ID == "bad" && !strings.Contains(r.LastError, "503") {
				t.Fatalf("failure not isolated: %+v", r)
			}
		}
	}
	if slowHits.Load() != 1 || fastHits.Load() != 1 || badHits.Load() != 1 || offHits.Load() != 0 {
		t.Fatal("cache missed or disabled repo fetched")
	}
	updates := <-fetch(moduleIndexOptions{updatesOnly: true})
	if updates.err != nil || updates.data["items"].([]moduleIndexEntry)[0].RepositoryID != "slow" {
		t.Fatalf("updates = %+v", updates)
	}
	forced := <-fetch(moduleIndexOptions{force: true, repositoryID: "fast"})
	if forced.err != nil || fastHits.Load() != 2 || slowHits.Load() != 1 {
		t.Fatalf("force = %+v, hits %d %d", forced, fastHits.Load(), slowHits.Load())
	}
	if probe, err := e.testModuleRepository(t.Context(), origin+"/fast"); err != nil || probe.Name != "推荐名" || probe.ModuleCount != 1 || len(e.moduleRepositoryStatuses()) != 4 {
		t.Fatalf("probe = %+v %v", probe, err)
	}
	repos[0].URL = origin + "/renamed"
	if _, err := e.saveModuleRepository(repos[0]); err != nil {
		t.Fatal(err)
	}
	newer := <-fetch(moduleIndexOptions{})
	if newer.err != nil || newer.data["items"].([]moduleIndexEntry)[0].RepositoryID != "slow" {
		t.Fatalf("old URL index reused: %+v", newer)
	}
}

func TestModuleStorePrefersVersionThenRepositoryPriorityThenAPI(t *testing.T) {
	for _, tc := range []struct {
		name, secondVersion string
		firstPriority       int
		winner              string
	}{
		{"版本优先于订阅源优先级", "2.0.0", 10, "second"},
		{"同版本优先选择高优先级订阅源", "1.0.0", 10, "first"},
		{"同版本同优先级选择更高 API", "1.0.0", 0, "second"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			engine := &nativeEngine{directory: t.TempDir(), downloader: &Downloader{client: &http.Client{Transport: roundTripFunc(func(request *http.Request) (*http.Response, error) {
				version, api := "1.0.0", moduleMinAPIVersion
				if request.URL.Path == "/second" {
					version, api = tc.secondVersion, moduleAPIVersion
				}
				body := fmt.Sprintf(`{"format":1,"modules":[{"id":"shared","name":"Shared","version":%q,"api":%d,"packageUrl":"module.zip"}]}`, version, api)
				return testHTTPResponse(request, 200, nil, body), nil
			})}}}
			if _, err := engine.saveModuleRepositories([]ModuleRepository{
				{ID: "first", Name: "一", URL: "https://example.com/first", Enabled: true, Priority: tc.firstPriority},
				{ID: "second", Name: "二", URL: "https://example.com/second", Enabled: true},
			}); err != nil {
				t.Fatal(err)
			}
			store, err := engine.moduleStore(t.Context(), moduleIndexOptions{})
			if err != nil {
				t.Fatal(err)
			}
			items := store["items"].([]moduleIndexEntry)
			alts := store["alternatives"].([]moduleIndexEntry)
			if len(items) == 0 || items[len(items)-1].RepositoryID != tc.winner || len(alts) != 1 || alts[0].RepositoryID == tc.winner {
				t.Fatalf("同标识模块合并结果不符：%+v", store)
			}
		})
	}
}

func TestModuleRepositoryGitHubMirrorUsesOriginalBase(t *testing.T) {
	head, err := normalizeRepositoryURL("https://github.com/owner/example")
	if err != nil {
		t.Fatal(err)
	}
	if addresses := repositoryAddresses(head); !slices.Equal(addresses, append([]string{head}, githubMirrors(head)...)) {
		t.Fatalf("默认分支镜像不符：%v", addresses)
	}
	const raw = "https://raw.githubusercontent.com/owner/example/main/path/index.json"
	const mirror = "https://cdn.jsdelivr.net/gh/owner/example@main/path/index.json"
	if addresses := repositoryAddresses(raw); len(addresses) != len(moduleFileAddresses) || addresses[1] != mirror {
		t.Fatalf("mirror order = %v", addresses)
	}
	if len(repositoryAddresses(raw+"?token=private")) != 1 {
		t.Fatal("index credentials should not be sent to a mirror")
	}
	calls := []string{}
	e := &nativeEngine{downloader: &Downloader{client: &http.Client{Transport: roundTripFunc(func(request *http.Request) (*http.Response, error) {
		address := request.URL.String()
		calls = append(calls, address)
		if address == raw {
			return testHTTPResponse(request, 503, nil, "unavailable"), nil
		}
		return testHTTPResponse(request, 200, nil, `{"format":1,"modules":[{"id":"demo","name":"Demo","version":"1.0.0","packageUrl":"demo.zip"}]}`), nil
	})}}}
	index, err := e.fetchRepositoryIndex(t.Context(), ModuleRepository{URL: raw})
	if err != nil || len(calls) != 2 || calls[1] != mirror || len(index.items) != 1 ||
		index.items[0].packageURL != "https://raw.githubusercontent.com/owner/example/main/path/demo.zip" {
		t.Fatalf("resolved index = %+v, requests = %v, error = %v", index, calls, err)
	}
}

func TestRepositoryIndexProbeReachesProxyAfterStalledMirrors(t *testing.T) {
	const raw = "https://raw.githubusercontent.com/owner/example/main/path/index.json"
	synctest.Test(t, func(t *testing.T) {
		started := time.Now()
		addresses := repositoryAddresses(raw)
		var calls []string
		e := &nativeEngine{directory: t.TempDir(), downloader: &Downloader{client: &http.Client{Transport: roundTripFunc(func(request *http.Request) (*http.Response, error) {
			calls = append(calls, request.URL.String())
			if len(calls) < len(addresses) {
				<-request.Context().Done()
				return nil, request.Context().Err()
			}
			deadline, ok := request.Context().Deadline()
			if !ok || deadline.Sub(started) != 18*time.Second {
				t.Fatalf("index deadline = %v, present = %t", deadline.Sub(started), ok)
			}
			time.Sleep(200 * time.Millisecond)
			return testHTTPResponse(request, 200, nil, `{"format":1,"name":"Mirror","modules":[]}`), nil
		})}}}
		probe, err := e.testModuleRepository(t.Context(), raw)
		if err != nil || probe.Name != "Mirror" || probe.URL != raw || !slices.Equal(calls, addresses) {
			t.Fatalf("probe = %+v, requests = %v, error = %v", probe, calls, err)
		}
		if elapsed := time.Since(started); elapsed != time.Duration(len(addresses)-1)*2500*time.Millisecond+200*time.Millisecond {
			t.Fatalf("probe elapsed = %v", elapsed)
		}
	})
}

func TestModuleRepositoryConcurrencyLimit(t *testing.T) {
	const total = repositoryConcurrency + 3
	started := make(chan struct{}, total)
	release := make(chan struct{})
	var once sync.Once
	unblock := func() { once.Do(func() { close(release) }) }
	client := &http.Client{Transport: roundTripFunc(func(request *http.Request) (*http.Response, error) {
		started <- struct{}{}
		<-release
		return testHTTPResponse(request, http.StatusOK, nil, `{"format":1,"modules":[]}`), nil
	})}
	defer unblock()
	e := &nativeEngine{directory: t.TempDir(), downloader: &Downloader{client: client}}
	repos := make([]ModuleRepository, 0, total)
	for i := range total {
		repos = append(repos, ModuleRepository{ID: fmt.Sprintf("r%d", i), Name: "Source", URL: fmt.Sprintf("https://example.com/%d", i), Enabled: true})
	}
	if _, err := e.saveModuleRepositories(repos); err != nil {
		t.Fatal(err)
	}
	done := make(chan error, 1)
	go func() { _, err := e.moduleStore(t.Context(), moduleIndexOptions{}); done <- err }()
	for range repositoryConcurrency {
		select {
		case <-started:
		case <-time.After(2 * time.Second):
			t.Fatal("parallel fetch slots not filled")
		}
	}
	select {
	case <-started:
		t.Fatal("fetch limit exceeded")
	case <-time.After(30 * time.Millisecond):
	}
	unblock()
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	if len(started) != total-repositoryConcurrency {
		t.Fatal("queued repositories were not fetched")
	}
}
