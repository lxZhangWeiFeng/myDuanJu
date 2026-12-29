package core

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"testing/synctest"
	"time"
)

func TestMoveLegacyNativeCache(t *testing.T) {
	directory, cache := t.TempDir(), t.TempDir()
	write := func(root, name, body string) {
		t.Helper()
		path := filepath.Join(root, name)
		if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(body), 0600); err != nil {
			t.Fatal(err)
		}
	}
	write(directory, "catalogs.json", "legacy")
	write(directory, "covers-v1/a.img", "cover")
	write(directory, "rankings.json", "legacy")
	write(cache, "rankings.json", "current")
	write(directory, "resource-settings.json", "settings")

	moveLegacyNativeCache(directory, cache)

	for name, want := range map[string]string{"catalogs.json": "legacy", "covers-v1/a.img": "cover", "rankings.json": "current"} {
		if body, err := os.ReadFile(filepath.Join(cache, name)); err != nil || string(body) != want {
			t.Fatalf("%s = %q, %v; want %q", name, body, err, want)
		}
	}
	for _, name := range []string{"catalogs.json", "covers-v1", "rankings.json"} {
		if _, err := os.Lstat(filepath.Join(directory, name)); !os.IsNotExist(err) {
			t.Fatalf("%s 仍留在数据目录: %v", name, err)
		}
	}
	if _, err := os.Stat(filepath.Join(directory, "resource-settings.json")); err != nil {
		t.Fatal(err)
	}

	write(cache, "catalogs.json", "kept")
	moveLegacyNativeCache(cache, cache)
	if body, _ := os.ReadFile(filepath.Join(cache, "catalogs.json")); string(body) != "kept" {
		t.Fatal("数据目录与缓存目录相同时不应删除缓存")
	}
}

func TestCatalogFlushCoalescesAndRespectsModeAndClear(t *testing.T) {
	directory, cache := t.TempDir(), t.TempDir()
	synctest.Test(t, func(t *testing.T) {
		engine := &nativeEngine{
			directory: directory, cacheDirectory: cache, downloader: &Downloader{},
			downloads: &nativeDownloads{root: filepath.Join(directory, "downloads")},
			covers:    &nativeCoverCache{directory: filepath.Join(cache, "covers-v1")},
		}
		path := nativeCatalogShardPath(cache, "hongguo")
		remember := func(name string) {
			engine.rememberCategories(t.Context(), "hongguo", "1", []Category{{Name: name}})
		}
		readDisk := func() string {
			t.Helper()
			body, err := os.ReadFile(path)
			if err != nil {
				t.Fatal(err)
			}
			return string(body)
		}
		advance := func() {
			time.Sleep(nativeCatalogFlushDelay)
			synctest.Wait()
		}
		pendingFlush := func() *time.Timer {
			engine.mu.Lock()
			defer engine.mu.Unlock()
			return engine.catalogFlush
		}
		remember("first")
		timer := pendingFlush()
		remember("latest")
		if timer == nil || pendingFlush() != timer {
			t.Fatal("category updates did not share the flush")
		}
		advance()
		public := readDisk()
		if !strings.Contains(public, "latest") || strings.Contains(public, "first") {
			t.Fatalf("unexpected saved categories: %s", public)
		}
		remember("pending")
		engine.syncIncognito("all", false)
		remember("private")
		advance()
		if body := readDisk(); body != public {
			t.Fatalf("incognito changed the saved catalog: %s", body)
		}
		engine.syncIncognito("off", true)
		remember("clear")
		if err := engine.clearCache(); err != nil {
			t.Fatal(err)
		}
		advance()
		if _, err := os.Stat(path); !os.IsNotExist(err) {
			t.Fatalf("catalog was recreated after clearing: %v", err)
		}
	})
}

func TestCatalogAdultSwitchKeepsPublicTimerAndPreviousShard(t *testing.T) {
	cache := t.TempDir()
	synctest.Test(t, func(t *testing.T) {
		newEngine := func() *nativeEngine {
			return &nativeEngine{cacheDirectory: cache, downloader: &Downloader{providers: map[string]Provider{
				"adult1": &incognitoTestProvider{descriptor: SourceDescriptor{ID: "adult1", Adult: true}},
			}}}
		}
		engine := newEngine()
		remember := func(source, name string) {
			engine.rememberCategories(t.Context(), source, "1", []Category{{Name: name}})
		}
		advance := func() {
			time.Sleep(nativeCatalogFlushDelay)
			synctest.Wait()
		}
		remember("adult1", "previous")
		advance()
		remember("adult1", "pending")
		remember("public", "latest")
		engine.syncIncognito("adult", false)
		remember("adult1", "private")
		advance()
		if _, err := os.Stat(nativeCatalogShardPath(cache, "public")); err != nil {
			t.Fatal("adult mode cancelled the public flush", err)
		}
		engine.syncIncognito("off", true)
		remember("adult1", "pending again")
		engine.syncIncognito("adult", false)
		remember("adult1", "secret")
		engine.syncIncognito("off", true)
		remember("public", "next")
		advance()
		if err := engine.writeCatalogDisk(t.Context()); err != nil {
			t.Fatal(err)
		}
		reopened := newEngine()
		reopened.loadCatalogShards()
		for source, want := range map[string]string{"public": "next", "adult1": "previous"} {
			if got := reopened.categoryOptions[source]; len(got) != 1 || got[0].Name != want {
				t.Fatalf("%s reopened as %v, want %s", source, got, want)
			}
		}
	})
}

func TestCatalogShardErrorsAreIsolatedAndDoNotLoop(t *testing.T) {
	for _, mode := range []string{"limit", "disk"} {
		t.Run(mode, func(t *testing.T) {
			cache := t.TempDir()
			engine := &nativeEngine{cacheDirectory: cache, downloader: &Downloader{}, catalogs: map[string][]LibraryDrama{}, catalogStates: map[string]nativeCatalogState{}}
			badPath := nativeCatalogShardPath(cache, "bad")
			if mode == "disk" {
				if err := os.MkdirAll(badPath, 0700); err != nil {
					t.Fatal(err)
				}
			}
			for _, source := range []string{"good", "bad|genre"} {
				engine.catalogs[source] = []LibraryDrama{{ID: source, Title: "title"}}
				engine.catalogStates[source] = nativeCatalogState{UpdatedAt: time.Now()}
				engine.markCatalogDirtyLocked(source)
			}
			if mode == "limit" {
				engine.catalogs["bad|genre"][0].Description = strings.Repeat("x", nativeCatalogMaxBytes)
			}
			if err := engine.writeCatalogDisk(t.Context()); err == nil || (mode == "limit" && !errors.Is(err, errNativeCatalogLimit)) {
				t.Fatalf("expected %s failure: %v", mode, err)
			}
			if got := engine.nativeCached("good"); !got.Fresh || got.Warning != "" || got.saveError != nil {
				t.Fatalf("good polluted: %+v", got)
			}
			if got := engine.nativeCached("bad|genre"); got.Fresh || got.Warning == "" || got.saveError == nil {
				t.Fatal("bad shard warning missing")
			}
			if retried, _ := engine.retryCatalogSave(t.Context(), "good"); retried {
				t.Fatal("healthy source retried failed shard")
			}
			if len(engine.catalogDirty) != 0 || engine.catalogFlush != nil || len(engine.takeCatalogSnapshotLocked().shards) != 0 {
				t.Fatal("unchanged shards scheduled for automatic rewrite")
			}
			before, err := os.Stat(nativeCatalogShardPath(cache, "good"))
			if err != nil {
				t.Fatal(err)
			}
			if mode == "disk" {
				if err := os.Remove(badPath); err != nil {
					t.Fatal(err)
				}
				if retried, err := engine.retryCatalogSave(t.Context(), "bad"); !retried || err != nil {
					t.Fatalf("retry: %v, %v", retried, err)
				}
			} else {
				attempt := engine.catalogWriteAttempt
				if _, err := engine.retryCatalogSave(t.Context(), "bad"); !errors.Is(err, errNativeCatalogLimit) || attempt != engine.catalogWriteAttempt {
					t.Fatal("retried unchanged oversized shard")
				}
				engine.catalogs["bad|genre"][0].Description = "fixed"
				engine.markCatalogDirtyLocked("bad")
				if err := engine.writeCatalogDisk(t.Context()); err != nil {
					t.Fatal(err)
				}
			}
			after, err := os.Stat(nativeCatalogShardPath(cache, "good"))
			if err != nil || !os.SameFile(before, after) {
				t.Fatal("healthy shard rewritten")
			}
			if !engine.nativeCached("bad|genre").Fresh {
				t.Fatal("failure not cleared after successful save")
			}
			reopened := &nativeEngine{cacheDirectory: cache, downloader: &Downloader{}}
			reopened.loadCatalogShards()
			if !reopened.nativeCached("good").Fresh || !reopened.nativeCached("bad|genre").Fresh {
				t.Fatal("failed to reload both shards")
			}
		})
	}
}

type delayedCatalogTestProvider struct {
	registryTestProvider
	started chan struct{}
	release chan struct{}
}

func (p *delayedCatalogTestProvider) CatalogPage(ctx context.Context, _ int, _ string) ([]Drama, bool, error) {
	close(p.started)
	select {
	case <-p.release:
		return []Drama{{ID: ProviderDramaID(p.descriptor.ID, "1"), Title: "清理前发起"}}, false, nil
	case <-ctx.Done():
		return nil, false, ctx.Err()
	}
}

func TestClearCacheInvalidatesCatalogAndRankingWrites(t *testing.T) {
	source := "clear-catalog-test"
	provider := &delayedCatalogTestProvider{
		registryTestProvider: registryTestProvider{descriptor: SourceDescriptor{ID: source}},
		started:              make(chan struct{}), release: make(chan struct{}),
	}
	Register(provider.Descriptor(), func(Host) Provider { return provider })
	t.Cleanup(func() { Unregister(source) })
	engine := newResponseCacheEngine(t, nil)
	engine.catalogStates = map[string]nativeCatalogState{}

	engine.rememberCategories(t.Context(), source, "1", []Category{{Name: "待写分类"}})
	engine.mu.Lock()
	catalog := engine.takeCatalogSnapshotLocked()
	engine.scheduleCatalogFlushLocked(source)
	engine.mu.Unlock()
	rankings := &engine.downloader.rankings
	rankings.mu.Lock()
	ranking := engine.downloader.snapshotRankingCacheLocked()
	rankings.mu.Unlock()
	result := make(chan error, 1)
	go func() {
		_, err := engine.nativeCatalog(t.Context(), nativeInput{Source: source, Force: true})
		result <- err
	}()
	select {
	case <-provider.started:
	case <-time.After(time.Second):
		t.Fatal("剧库请求未启动")
	}
	if err := engine.clearCache(); err != nil {
		t.Fatal(err)
	}
	if err := engine.saveCatalogSnapshot(catalog); err != nil {
		t.Fatal(err)
	}
	engine.downloader.writeRankingCache(ranking)
	close(provider.release)
	if err := <-result; err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"catalogs.json", "rankings.json"} {
		if _, err := os.Stat(filepath.Join(engine.cacheDirectory, name)); !os.IsNotExist(err) {
			t.Fatalf("清理前的写盘重建了 %s：%v", name, err)
		}
	}
	engine.mu.Lock()
	defer engine.mu.Unlock()
	if len(engine.catalogs[source]) > 0 || engine.catalogFlush != nil {
		t.Fatal("清理前启动的剧库请求重新填充了待写数据")
	}
}

func TestSkippedCatalogSnapshotRetainsLatestWriteFailure(t *testing.T) {
	engine := &nativeEngine{downloader: &Downloader{}, cacheDirectory: t.TempDir()}
	path := nativeCatalogShardPath(engine.cacheDirectory, "test")
	if err := os.MkdirAll(path, 0700); err != nil {
		t.Fatal(err)
	}
	engine.mu.Lock()
	engine.markCatalogDirtyLocked("test")
	older := engine.takeCatalogSnapshotLocked()
	newer := engine.takeCatalogSnapshotLocked()
	engine.mu.Unlock()
	latestErr := engine.saveCatalogSnapshot(newer)
	if latestErr == nil {
		t.Fatal("预期最新快照写盘失败")
	}
	if err := engine.saveCatalogSnapshot(older); err == nil || err.Error() != latestErr.Error() {
		t.Fatalf("旧快照掩盖了最新错误：%v", err)
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if err := engine.writeCatalogDisk(t.Context()); err != nil || len(engine.catalogSaveErrors) != 0 {
		t.Fatalf("后续写入未清除失败状态：%v / %v", err, engine.catalogSaveErrors)
	}
}

type statefulTestProvider struct {
	Provider
	state json.RawMessage
}

func (p *statefulTestProvider) Descriptor() SourceDescriptor            { return SourceDescriptor{ID: "hongguo"} }
func (p *statefulTestProvider) CatalogState() json.RawMessage           { return p.state }
func (p *statefulTestProvider) RestoreCatalogState(raw json.RawMessage) { p.state = raw }

func TestProviderStatesSavedSnapshotAvoidsRewrite(t *testing.T) {
	directory, cacheDirectory := t.TempDir(), t.TempDir()
	engine := &nativeEngine{
		directory: directory, cacheDirectory: cacheDirectory,
		downloader:     &Downloader{},
		providerStates: map[string]json.RawMessage{"state-test": json.RawMessage(`{"token":"value"}`)},
	}
	if err := engine.writeCatalogDisk(t.Context()); err != nil {
		t.Fatal(err)
	}
	expected := []byte(`{"state-test":{"token":"value"}}`)
	if !bytes.Equal(engine.providerStatesSaved, expected) {
		t.Fatalf("providerStatesSaved = %s, want %s", engine.providerStatesSaved, expected)
	}
	path := filepath.Join(directory, nativeProviderStatesFile)
	before, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if err := engine.writeCatalogDisk(t.Context()); err != nil {
		t.Fatal(err)
	}
	after, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if !os.SameFile(before, after) {
		t.Fatal("未变化的 provider-states.json 被重复原子替换")
	}
}

func TestProviderStatesSurviveCacheRemoval(t *testing.T) {
	directory, cache := t.TempDir(), t.TempDir()
	start := func() (*nativeEngine, *statefulTestProvider) {
		provider := &statefulTestProvider{}
		engine := &nativeEngine{directory: directory, cacheDirectory: cache,
			downloader: &Downloader{providers: map[string]Provider{"hongguo": provider}},
			catalogs:   map[string][]LibraryDrama{}, catalogStates: map[string]nativeCatalogState{}}
		engine.loadCatalogCache()
		return engine, provider
	}
	legacy := `{"version":3,"catalogs":{},"states":{},"providerStates":{"hongguo":{"deviceId":"1"}}}`
	if err := os.WriteFile(filepath.Join(cache, "catalogs.json"), []byte(legacy), 0600); err != nil {
		t.Fatal(err)
	}
	if _, provider := start(); string(provider.state) != `{"deviceId":"1"}` {
		t.Fatalf("旧剧库缓存里的设备没有恢复: %s", provider.state)
	}
	if err := os.Remove(filepath.Join(cache, "catalogs.json")); err != nil {
		t.Fatal(err)
	}
	engine, provider := start()
	if string(provider.state) != `{"deviceId":"1"}` {
		t.Fatalf("清掉缓存后设备丢失: %s", provider.state)
	}
	provider.state = json.RawMessage(`{"deviceId":"2"}`)
	engine.commitProviderStateLocked("hongguo")
	if err := engine.writeCatalogDisk(t.Context()); err != nil {
		t.Fatal(err)
	}
	if body, _ := os.ReadFile(filepath.Join(cache, "catalogs.json")); strings.Contains(string(body), "deviceId") {
		t.Fatalf("设备仍写进剧库缓存: %s", body)
	}
	if err := os.RemoveAll(cache); err != nil {
		t.Fatal(err)
	}
	if _, provider := start(); string(provider.state) != `{"deviceId":"2"}` {
		t.Fatalf("更新后的设备没有保存到数据目录: %s", provider.state)
	}
}
