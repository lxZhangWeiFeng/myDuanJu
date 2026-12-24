package core

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

const responseCacheTestSource = "responsecachetest"

type responseCacheTestProvider struct {
	descriptor   SourceDescriptor
	detailCalls  atomic.Int32
	seasonCalls  atomic.Int32
	accountCalls atomic.Int32
	detail       func(context.Context, string) (Drama, []Chapter, error)
	seasons      func(context.Context, string) ([]Season, error)
}

func (provider *responseCacheTestProvider) Descriptor() SourceDescriptor { return provider.descriptor }
func (provider *responseCacheTestProvider) Categories(context.Context, bool) ([]Category, error) {
	return nil, nil
}
func (provider *responseCacheTestProvider) CatalogPage(context.Context, int, string) ([]Drama, bool, error) {
	return nil, false, nil
}
func (provider *responseCacheTestProvider) Detail(ctx context.Context, sourceID string) (Drama, []Chapter, error) {
	provider.detailCalls.Add(1)
	if provider.detail != nil {
		return provider.detail(ctx, sourceID)
	}
	return Drama{ID: ProviderDramaID(provider.descriptor.ID, sourceID), Title: "缓存详情"},
		[]Chapter{{ID: ProviderChapterID(provider.descriptor.ID, sourceID, "1"), Title: "第一集"}}, nil
}
func (provider *responseCacheTestProvider) ResolveMedia(context.Context, Task) (ProviderMedia, error) {
	return ProviderMedia{}, errors.New("not implemented")
}
func (provider *responseCacheTestProvider) Seasons(ctx context.Context, sourceID string) ([]Season, error) {
	provider.seasonCalls.Add(1)
	if provider.seasons != nil {
		return provider.seasons(ctx, sourceID)
	}
	return []Season{
		{Number: 1, Drama: Drama{ID: ProviderDramaID(provider.descriptor.ID, sourceID), Title: "第一季"}},
		{Number: 2, Drama: Drama{ID: ProviderDramaID(provider.descriptor.ID, sourceID+"-2"), Title: "第二季"}},
	}, nil
}
func (provider *responseCacheTestProvider) Account(context.Context, string, json.RawMessage) (any, error) {
	provider.accountCalls.Add(1)
	return true, nil
}

func registerResponseCacheProvider(t *testing.T, provider *responseCacheTestProvider) {
	t.Helper()
	Unregister(provider.descriptor.ID)
	Register(provider.descriptor, func(Host) Provider { return provider })
	t.Cleanup(func() { Unregister(provider.descriptor.ID) })
}

func newResponseCacheEngine(t *testing.T, provider *responseCacheTestProvider) *nativeEngine {
	t.Helper()
	data, cache, downloads := t.TempDir(), t.TempDir(), t.TempDir()
	d := &Downloader{cfg: Config{dataDir: data, cacheDir: cache}}
	return &nativeEngine{downloader: d, directory: data, cacheDirectory: cache,
		downloads: &nativeDownloads{root: downloads}, covers: newNativeCoverCache(cache, d),
		catalogs: map[string][]LibraryDrama{}}
}

func responseCacheDrama(source, id string) LibraryDrama {
	return LibraryDrama{MetadataSchema: 1, ID: ProviderDramaID(source, id), Source: source, SourceID: id, Title: "请求标题"}
}

func awaitResponseWaiters[T any](t *testing.T, cache *nativeResponseCache[T], key nativeResponseKey, count int) {
	t.Helper()
	deadline := time.Now().Add(time.Second)
	for time.Now().Before(deadline) {
		cache.mu.Lock()
		call := cache.pending[key]
		waiters := 0
		if call != nil {
			waiters = call.waiters
		}
		cache.mu.Unlock()
		if waiters == count {
			return
		}
		time.Sleep(time.Millisecond)
	}
	t.Fatalf("请求等待者未达到 %d", count)
}

func TestResponseCacheClonesNestedChapterAndRankingValues(t *testing.T) {
	vertical := true
	detail := nativeDetailValue{Chapters: []Chapter{{
		CurrentEpisode: json.RawMessage("1"), Vertical: &vertical,
		Python: &pythonEpisode{Backups: []pythonRoute{{Flag: "backup", Token: "original"}}},
	}}}
	clonedDetail := cloneNativeDetail(detail)
	clonedDetail.Chapters[0].CurrentEpisode[0] = '2'
	*clonedDetail.Chapters[0].Vertical = false
	clonedDetail.Chapters[0].Python.Backups[0].Token = "changed"
	original := detail.Chapters[0]
	if string(original.CurrentEpisode) != "1" || !*original.Vertical || original.Python.Backups[0].Token != "original" {
		t.Fatalf("详情副本共享了原始章节数据：%+v", original)
	}

	page := RankingPage{Items: []RankingItem{{Rank: 1, Drama: Drama{ID: "ranking:1", Cover: map[string]any{
		"url":      "poster",
		"metadata": map[string]any{"sizes": []any{map[string]any{"values": []string{"small"}}}},
	}}}}}
	clonedPage := cloneRankingPageDeep(page)
	item := clonedPage.Items[0]
	if item.Rank != 1 || item.Drama.ID != "ranking:1" {
		t.Fatalf("榜单快照丢失了原始数据：%+v", item)
	}
	cover := item.Drama.Cover.(map[string]any)
	cover["url"] = "changed"
	cover["metadata"].(map[string]any)["sizes"].([]any)[0].(map[string]any)["values"].([]string)[0] = "changed"
	originalCover := page.Items[0].Drama.Cover.(map[string]any)
	if originalCover["url"] != "poster" || originalCover["metadata"].(map[string]any)["sizes"].([]any)[0].(map[string]any)["values"].([]string)[0] != "small" {
		t.Fatal("榜单快照共享了原始封面数据")
	}
}

func TestNativeDetailAndSeasonsResponseCaches(t *testing.T) {
	provider := &responseCacheTestProvider{descriptor: SourceDescriptor{ID: responseCacheTestSource, Name: "响应缓存测试"}}
	registerResponseCacheProvider(t, provider)
	engine := newResponseCacheEngine(t, provider)
	drama := responseCacheDrama(responseCacheTestSource, "1")

	first, err := engine.nativeDetail(context.Background(), drama)
	if err != nil {
		t.Fatal(err)
	}
	firstResult := first.(map[string]any)
	firstResult["chapters"].([]Chapter)[0].Title = "外部修改"
	modifiedDrama := firstResult["drama"].(LibraryDrama)
	modifiedDrama.Tags = []string{"污染"}
	firstResult["drama"] = modifiedDrama
	second, err := engine.nativeDetail(context.Background(), drama)
	if err != nil || provider.detailCalls.Load() != 1 {
		t.Fatalf("详情缓存未命中：calls=%d err=%v", provider.detailCalls.Load(), err)
	}
	secondResult := second.(map[string]any)
	if secondResult["chapters"].([]Chapter)[0].Title != "第一集" || len(secondResult["drama"].(LibraryDrama).Tags) != 0 {
		t.Fatalf("调用方修改污染了缓存：%+v", secondResult)
	}
	if _, err := engine.nativeDetail(context.Background(), drama, true); err != nil || provider.detailCalls.Load() != 2 {
		t.Fatalf("Force 未刷新详情：calls=%d err=%v", provider.detailCalls.Load(), err)
	}

	if _, err := engine.nativeSeasons(context.Background(), drama); err != nil {
		t.Fatal(err)
	}
	if _, err := engine.nativeSeasons(context.Background(), drama); err != nil || provider.seasonCalls.Load() != 1 {
		t.Fatalf("多季缓存未命中：calls=%d err=%v", provider.seasonCalls.Load(), err)
	}
	if _, err := engine.nativeSeasons(context.Background(), drama, true); err != nil || provider.seasonCalls.Load() != 2 {
		t.Fatalf("Force 未刷新多季：calls=%d err=%v", provider.seasonCalls.Load(), err)
	}

	engine.clearDramaCaches(responseCacheTestSource)
	if _, err := engine.nativeDetail(context.Background(), drama); err != nil || provider.detailCalls.Load() != 3 {
		t.Fatalf("清除 source 缓存后仍命中旧详情：calls=%d err=%v", provider.detailCalls.Load(), err)
	}
	if _, err := engine.sourceAccount(context.Background(), responseCacheTestSource, "logout", []byte(`{}`)); err != nil {
		t.Fatal(err)
	}
	if _, err := engine.nativeDetail(context.Background(), drama); err != nil || provider.detailCalls.Load() != 4 {
		t.Fatalf("账号变化后仍命中旧详情：calls=%d err=%v", provider.detailCalls.Load(), err)
	}
	if _, err := engine.uninstallModule(responseCacheTestSource); err != nil {
		t.Fatal(err)
	}
	if _, err := engine.nativeDetail(context.Background(), drama); err != nil || provider.detailCalls.Load() != 5 {
		t.Fatalf("模块卸载后仍命中旧详情：calls=%d err=%v", provider.detailCalls.Load(), err)
	}
	if err := engine.clearCache(); err != nil {
		t.Fatal(err)
	}
	if _, err := engine.nativeDetail(context.Background(), drama); err != nil || provider.detailCalls.Load() != 6 {
		t.Fatalf("清理缓存后仍命中旧详情：calls=%d err=%v", provider.detailCalls.Load(), err)
	}

	engine.downloader.incognito.Store("all")
	private := context.WithValue(context.Background(), nativeIncognitoKey{}, "all")
	if _, err := engine.nativeDetail(private, drama); err != nil {
		t.Fatal(err)
	}
	if _, err := engine.nativeDetail(private, drama); err != nil || provider.detailCalls.Load() != 7 {
		t.Fatalf("无痕内存缓存未命中：calls=%d err=%v", provider.detailCalls.Load(), err)
	}
	engine.syncIncognito("off", true)
	engine.syncIncognito("all", false)
	engine.downloader.incognito.Store("all")
	if _, err := engine.nativeDetail(private, drama); err != nil || provider.detailCalls.Load() != 8 {
		t.Fatalf("无痕清理未清除详情缓存：calls=%d err=%v", provider.detailCalls.Load(), err)
	}
}

func TestSourceAccountClearsDramaCachesOnlyAfterMutation(t *testing.T) {
	provider := &responseCacheTestProvider{descriptor: SourceDescriptor{ID: responseCacheTestSource, Name: "响应缓存测试"}}
	registerResponseCacheProvider(t, provider)
	engine := newResponseCacheEngine(t, provider)
	drama := responseCacheDrama(responseCacheTestSource, "account")
	read := func(want int32) {
		t.Helper()
		if _, err := engine.nativeDetail(t.Context(), drama); err != nil {
			t.Fatal(err)
		}
		if _, err := engine.nativeSeasons(t.Context(), drama); err != nil {
			t.Fatal(err)
		}
		if provider.detailCalls.Load() != want || provider.seasonCalls.Load() != want {
			t.Fatalf("详情=%d、多季=%d，预期请求数=%d", provider.detailCalls.Load(), provider.seasonCalls.Load(), want)
		}
	}
	read(1)
	for _, test := range []struct {
		command string
		want    int32
	}{{"", 1}, {"status", 1}, {"captcha", 1}, {"login", 2}, {"logout", 3}} {
		t.Run(test.command, func(t *testing.T) {
			if _, err := engine.sourceAccount(t.Context(), responseCacheTestSource, test.command, nil); err != nil {
				t.Fatal(err)
			}
			read(test.want)
		})
	}
}

func TestNativeDetailAndSeasonsMergeCurrentCallerMetadata(t *testing.T) {
	provider := &responseCacheTestProvider{descriptor: SourceDescriptor{ID: responseCacheTestSource, Name: "响应缓存测试"}}
	registerResponseCacheProvider(t, provider)
	engine := newResponseCacheEngine(t, provider)
	drama := responseCacheDrama(responseCacheTestSource, "caller-metadata")
	drama.Description, drama.Tags = "旧简介", []string{"旧标签"}
	if _, err := engine.nativeDetail(t.Context(), drama); err != nil {
		t.Fatal(err)
	}
	if _, err := engine.nativeSeasons(t.Context(), drama); err != nil {
		t.Fatal(err)
	}
	drama.Description, drama.Tags = "新简介", []string{"新标签"}
	detail, err := engine.nativeDetail(t.Context(), drama)
	if err != nil {
		t.Fatal(err)
	}
	seasons, err := engine.nativeSeasons(t.Context(), drama)
	if err != nil {
		t.Fatal(err)
	}
	for _, got := range []LibraryDrama{detail.(map[string]any)["drama"].(LibraryDrama), seasons.(map[string]any)["items"].([]nativeSeason)[0].Drama} {
		if got.Description != "新简介" || len(got.Tags) != 1 || got.Tags[0] != "新标签" {
			t.Fatalf("命中缓存后仍使用首次调用方元数据：%+v", got)
		}
	}
	if provider.detailCalls.Load() != 1 || provider.seasonCalls.Load() != 1 {
		t.Fatal("更新调用方元数据不应绕过响应缓存")
	}
}

func TestNativeDetailSaveWarningDoesNotEnterCache(t *testing.T) {
	provider := &responseCacheTestProvider{descriptor: SourceDescriptor{ID: responseCacheTestSource, Name: "响应缓存测试"}}
	registerResponseCacheProvider(t, provider)
	engine := newResponseCacheEngine(t, provider)
	drama := responseCacheDrama(responseCacheTestSource, "transient-warning")
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	cache := engine.detailResponses()
	var clones atomic.Int32
	cache.clone = func(value nativeDetailValue) nativeDetailValue {
		if clones.Add(1) == 3 {
			cancel()
		}
		return cloneNativeDetail(value)
	}
	first, err := engine.nativeDetail(ctx, drama)
	if err != nil || first.(map[string]any)["warning"] != context.Canceled.Error() {
		t.Fatalf("未返回本次元数据保存告警：%v, %v", first, err)
	}
	second, err := engine.nativeDetail(t.Context(), drama)
	if err != nil || second.(map[string]any)["warning"] != "" || provider.detailCalls.Load() != 1 {
		t.Fatalf("保存告警污染后续缓存命中：%v, %v", second, err)
	}
}

func TestNativeDetailSingleflightWaiterCancellation(t *testing.T) {
	started := make(chan struct{})
	release := make(chan struct{})
	provider := &responseCacheTestProvider{descriptor: SourceDescriptor{ID: responseCacheTestSource, Name: "响应缓存测试"}}
	provider.detail = func(ctx context.Context, sourceID string) (Drama, []Chapter, error) {
		close(started)
		select {
		case <-ctx.Done():
			return Drama{}, nil, ctx.Err()
		case <-release:
			return Drama{ID: ProviderDramaID(responseCacheTestSource, sourceID), Title: "并发详情"},
				[]Chapter{{ID: ProviderChapterID(responseCacheTestSource, sourceID, "1"), Title: "第一集"}}, nil
		}
	}
	registerResponseCacheProvider(t, provider)
	engine := newResponseCacheEngine(t, provider)
	drama := responseCacheDrama(responseCacheTestSource, "2")
	firstContext, cancelFirst := context.WithCancel(context.Background())
	firstResult := make(chan error, 1)
	secondResult := make(chan error, 1)
	go func() {
		_, err := engine.nativeDetail(firstContext, drama)
		firstResult <- err
	}()
	<-started
	go func() {
		_, err := engine.nativeDetail(context.Background(), drama)
		secondResult <- err
	}()
	key := nativeResponseKey{nativeResponseScope: nativeResponseScope{source: responseCacheTestSource, scope: nativeCacheDisk},
		sourceID: "2", revision: engine.downloader.providerRevision(responseCacheTestSource)}
	awaitResponseWaiters(t, engine.detailResponses(), key, 2)
	cancelFirst()
	select {
	case err := <-firstResult:
		if !errors.Is(err, context.Canceled) {
			t.Fatalf("已取消等待者返回 %v", err)
		}
	case <-time.After(time.Second):
		t.Fatal("单个等待者取消后未及时返回")
	}
	cache := engine.detailResponses()
	cache.mu.Lock()
	call := cache.pending[key]
	cache.mu.Unlock()
	if call == nil {
		t.Fatal("仍有等待者时移除了 pending 请求")
	}
	select {
	case <-call.done:
		t.Fatal("仍有等待者时取消了底层详情请求")
	default:
	}
	close(release)
	select {
	case err := <-secondResult:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(time.Second):
		t.Fatal("未取消的等待者没有取得详情结果")
	}
	if provider.detailCalls.Load() != 1 {
		t.Fatalf("Singleflight 调用了 Provider %d 次", provider.detailCalls.Load())
	}
}

func TestNativeDetailSkipScopeStillSharesInFlightRequest(t *testing.T) {
	started, release := make(chan struct{}), make(chan struct{})
	var startedOnce sync.Once
	provider := &responseCacheTestProvider{descriptor: SourceDescriptor{ID: responseCacheTestSource, Name: "响应缓存测试"}}
	provider.detail = func(ctx context.Context, sourceID string) (Drama, []Chapter, error) {
		startedOnce.Do(func() { close(started) })
		select {
		case <-ctx.Done():
			return Drama{}, nil, ctx.Err()
		case <-release:
			return Drama{ID: ProviderDramaID(responseCacheTestSource, sourceID)}, []Chapter{{ID: "episode"}}, nil
		}
	}
	registerResponseCacheProvider(t, provider)
	engine := newResponseCacheEngine(t, provider)
	drama := responseCacheDrama(responseCacheTestSource, "skip")
	ctx := context.WithValue(context.Background(), nativeIncognitoKey{}, "all")
	results := make(chan error, 2)
	for range 2 {
		go func() {
			_, err := engine.nativeDetail(ctx, drama)
			results <- err
		}()
	}
	<-started
	key := nativeResponseKey{nativeResponseScope: nativeResponseScope{source: responseCacheTestSource, scope: nativeCacheSkip},
		sourceID: "skip", revision: engine.downloader.providerRevision(responseCacheTestSource)}
	awaitResponseWaiters(t, engine.detailResponses(), key, 2)
	close(release)
	for range 2 {
		if err := <-results; err != nil {
			t.Fatal(err)
		}
	}
	cache := engine.detailResponses()
	cache.mu.Lock()
	entries := len(cache.entries)
	cache.mu.Unlock()
	if provider.detailCalls.Load() != 1 || entries != 0 {
		t.Fatalf("无痕跳过模式未正确合并或写缓存：calls=%d entries=%d", provider.detailCalls.Load(), entries)
	}
}

func TestNativeDetailSessionCancellationAndAsyncCatalogFlush(t *testing.T) {
	provider := &responseCacheTestProvider{descriptor: SourceDescriptor{ID: responseCacheTestSource, Name: "响应缓存测试"}}
	registerResponseCacheProvider(t, provider)
	engine := newResponseCacheEngine(t, provider)
	drama := responseCacheDrama(responseCacheTestSource, "3")
	drama.Title, drama.Episodes = "缓存详情", 1
	engine.catalogs[responseCacheTestSource] = []LibraryDrama{drama}
	provider.detail = func(_ context.Context, sourceID string) (Drama, []Chapter, error) {
		return Drama{ID: ProviderDramaID(responseCacheTestSource, sourceID), Title: "缓存详情"},
			[]Chapter{{ID: ProviderChapterID(responseCacheTestSource, sourceID, "1"), Title: "第一集"}}, nil
	}
	if _, err := engine.nativeDetail(context.Background(), drama, true); err != nil {
		t.Fatal(err)
	}
	engine.mu.Lock()
	flush := engine.catalogFlush
	engine.mu.Unlock()
	if flush != nil {
		t.Fatal("未变化的详情字段触发了目录写盘")
	}
	if _, err := os.Stat(filepath.Join(engine.cacheDirectory, "catalogs.json")); !os.IsNotExist(err) {
		t.Fatalf("未变化的详情字段写入了目录缓存：%v", err)
	}

	provider.detail = func(_ context.Context, sourceID string) (Drama, []Chapter, error) {
		return Drama{ID: ProviderDramaID(responseCacheTestSource, sourceID), Title: "缓存详情", Desc: "异步更新"},
			[]Chapter{{ID: ProviderChapterID(responseCacheTestSource, sourceID, "1"), Title: "第一集"}}, nil
	}
	started := time.Now()
	if _, err := engine.nativeDetail(context.Background(), drama, true); err != nil {
		t.Fatal(err)
	}
	if time.Since(started) >= nativeCatalogFlushDelay {
		t.Fatalf("详情请求等待了异步写盘：%v", time.Since(started))
	}
	engine.mu.Lock()
	flush = engine.catalogFlush
	engine.mu.Unlock()
	if flush == nil {
		t.Fatal("变化的详情字段未安排防抖刷盘")
	}
	if _, err := os.Stat(filepath.Join(engine.cacheDirectory, "catalogs.json")); !os.IsNotExist(err) {
		t.Fatalf("详情返回前同步写入目录缓存：%v", err)
	}
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		if _, err := os.Stat(filepath.Join(engine.cacheDirectory, "catalogs.json")); err == nil {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("详情字段变化后防抖任务未刷盘")
}

func TestNativeDetailSessionReadCancellation(t *testing.T) {
	started := make(chan struct{})
	provider := &responseCacheTestProvider{descriptor: SourceDescriptor{ID: responseCacheTestSource, Name: "响应缓存测试"}}
	provider.detail = func(ctx context.Context, sourceID string) (Drama, []Chapter, error) {
		close(started)
		<-ctx.Done()
		return Drama{}, nil, ctx.Err()
	}
	registerResponseCacheProvider(t, provider)
	engine := newResponseCacheEngine(t, provider)
	previous := nativeState.engine
	nativeState.engine = engine
	t.Cleanup(func() { nativeState.engine = previous })
	result := make(chan error, 1)
	go func() {
		_, err := nativeDispatch(nativeInput{Action: "detail", Drama: responseCacheDrama(responseCacheTestSource, "4"), Session: "detail-session", Sequence: 1})
		result <- err
	}()
	<-started
	if _, err := nativeDispatch(nativeInput{Action: "cancelRead", Session: "detail-session", Sequence: 1}); err != nil {
		t.Fatal(err)
	}
	select {
	case err := <-result:
		if !errors.Is(err, context.Canceled) {
			t.Fatalf("Session 取消返回 %v", err)
		}
	case <-time.After(time.Second):
		t.Fatal("Session 取消未中断详情请求")
	}
}

func TestNativeDetailMemoryScopeClearsWithIncognito(t *testing.T) {
	provider := &responseCacheTestProvider{descriptor: SourceDescriptor{ID: responseCacheTestSource, Name: "响应缓存测试"}}
	registerResponseCacheProvider(t, provider)
	engine := newResponseCacheEngine(t, provider)
	engine.downloader.incognito.Store("all")
	ctx := context.WithValue(context.Background(), nativeIncognitoKey{}, "all")
	drama := responseCacheDrama(responseCacheTestSource, "5")
	if _, err := engine.nativeDetail(ctx, drama); err != nil {
		t.Fatal(err)
	}
	if _, err := engine.nativeDetail(ctx, drama); err != nil || provider.detailCalls.Load() != 1 {
		t.Fatalf("无痕缓存未命中：calls=%d err=%v", provider.detailCalls.Load(), err)
	}
	engine.syncIncognito("off", true)
	if _, err := engine.nativeDetail(ctx, drama); err != nil || provider.detailCalls.Load() != 2 {
		t.Fatalf("无痕清理后仍命中详情缓存：calls=%d err=%v", provider.detailCalls.Load(), err)
	}
}

func TestNativeResponseCacheBoundsFetchDeadline(t *testing.T) {
	cache := newNativeResponseCache[int](2, time.Minute, func(value int) int { return value })
	key := nativeResponseKey{sourceID: "deadline"}
	assertDeadline := func(ctx context.Context, want time.Time) {
		t.Helper()
		before := time.Now()
		value, err := cache.getOrFetch(ctx, key, true, false, func(work context.Context) (int, error) {
			deadline, ok := work.Deadline()
			if !ok || (!want.IsZero() && !deadline.Equal(want)) ||
				(want.IsZero() && (deadline.Before(before.Add(nativeResponseFetchTimeout)) || time.Until(deadline) > nativeResponseFetchTimeout)) {
				t.Errorf("共享任务截止时间 = %v (valid=%t), 上游截止时间 = %v", deadline, ok, want)
			}
			return 1, nil
		})
		if err != nil || value != 1 {
			t.Fatalf("请求未返回结果：%d, %v", value, err)
		}
	}
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	want, _ := ctx.Deadline()
	assertDeadline(ctx, want)
	assertDeadline(t.Context(), time.Time{})
}

func TestNativeResponseCacheRecoversFetchPanic(t *testing.T) {
	cache := newNativeResponseCache[string](2, time.Minute, func(value string) string { return value })
	key := nativeResponseKey{nativeResponseScope: nativeResponseScope{source: "panic", scope: nativeCacheDisk}, sourceID: "1"}
	var calls atomic.Int32
	value, err := cache.getOrFetch(context.Background(), key, false, true, func(context.Context) (string, error) {
		calls.Add(1)
		panic("provider panic")
	})
	if value != "" || err == nil || err.Error() != "响应缓存请求发生异常：provider panic" {
		t.Fatalf("panic 请求结果 = %q, %v", value, err)
	}
	cache.mu.Lock()
	pending := cache.pending[key]
	cache.mu.Unlock()
	if pending != nil {
		t.Fatal("panic 后请求仍留在 pending")
	}
	value, err = cache.getOrFetch(context.Background(), key, false, true, func(context.Context) (string, error) {
		calls.Add(1)
		return "recovered", nil
	})
	if err != nil || value != "recovered" || calls.Load() != 2 {
		t.Fatalf("panic 后续请求 = %q, calls=%d, err=%v", value, calls.Load(), err)
	}
}
