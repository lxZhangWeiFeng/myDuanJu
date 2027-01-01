package core

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

type moduleTestHost struct {
	Host
	requests        []HTTPRequest
	state           map[string][]byte
	resolveRedirect func(context.Context, string) (string, error)
}

func (host *moduleTestHost) Fetch(_ context.Context, request HTTPRequest) (HTTPResponse, error) {
	host.requests = append(host.requests, request)
	return HTTPResponse{Status: 200, Header: map[string][]string{"X-Test": {"yes"}}, Body: []byte("pong " + string(request.Body)), URL: request.URL}, nil
}

func (host *moduleTestHost) ResolveRedirect(ctx context.Context, raw string) (string, error) {
	if host.resolveRedirect != nil {
		return host.resolveRedirect(ctx, raw)
	}
	return raw, nil
}

func (host *moduleTestHost) LoadState(name string) ([]byte, error) { return host.state[name], nil }

func (host *moduleTestHost) SaveState(name string, data []byte) error {
	host.state[name] = data
	return nil
}

func writeTestModule(t *testing.T, manifest, code string) string {
	t.Helper()
	directory := t.TempDir()
	if err := os.WriteFile(filepath.Join(directory, moduleManifest), []byte(manifest), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(directory, moduleEntry), []byte(code), 0o600); err != nil {
		t.Fatal(err)
	}
	return directory
}

func TestCategoryChildrenDispatchAndDiskCache(t *testing.T) {
	for _, api := range []string{"1", "2"} {
		t.Run("api"+api, func(t *testing.T) {
			directory := writeTestModule(t, `{"id":"childcatalog","name":"二级分类","runtime":"js","api":`+api+`,"version":"1.0.0","adult":false,"hosts":["categories.example.invalid"]}`, `
module.exports = {
  categories(force) {
    host.fetch({url:"https://categories.example.invalid/categories"});
    const children = [
      {id:"movie_action",name:" 动作 ",children:[{id:"deep",name:"三级"}]},
      {id:"series",name:"父级冲突"},
      {id:"",name:"空标识"},
      {id:"bad|id",name:"竖线"},
      {id:"bad/id",name:"斜杠"},
      {id:"bad\\id",name:"反斜杠"},
      {id:"bad\u0000id",name:"NUL"},
      {id:"bad\rid",name:"回车"},
      {id:"bad\nid",name:"换行"},
      {id:" padded",name:"前空白"},
      {id:"padded ",name:"后空白"},
      {id:"x".repeat(129),name:"超长"},
      {id:"local:x",name:"本地"},
      {id:"app:recommend",name:"推荐"},
      {id:"blank",name:" "}
    ];
    const items = [
      {id:"movie",name:"电影",children},
      {id:"series",name:"剧集",children:[{id:"show_action",name:"动作"},{id:"movie_action",name:"重复"}]},
      {id:"plain",name:"单级"}
    ];
    return force ? {items,incomplete:true} : items;
  },
  validCategory(id) { return ["movie","series","movie_action","show_action","plain"].includes(id); },
  catalogPage(page,id) { return {items:[{id:host.dramaId(id+page),title:id+page}],hasMore:page<3}; }
};`)
			module, err := readModule(directory)
			if err != nil {
				t.Fatal(err)
			}
			host := &moduleTestHost{}
			provider := module.provider(host)
			descriptor := module.descriptor()
			Register(descriptor, func(Host) Provider { return provider })
			t.Cleanup(func() { Unregister(descriptor.ID) })
			d := &Downloader{providers: map[string]Provider{descriptor.ID: provider}}
			cache := t.TempDir()
			engine := &nativeEngine{downloader: d, cacheDirectory: cache, directory: directory}
			t.Cleanup(func() {
				engine.mu.Lock()
				defer engine.mu.Unlock()
				engine.cancelCatalogFlushLocked()
			})
			check := func(items []Category, err error) {
				t.Helper()
				if err != nil || len(items) != 4 {
					t.Fatalf("categories=%+v err=%v", items, err)
				}
				if len(items[1].Children) != 1 || len(items[2].Children) != 1 ||
					!reflect.DeepEqual(items[1].Children[0], Category{ID: "movie_action", Name: "动作", Children: []Category{{ID: "deep", Name: "三级"}}}) ||
					!reflect.DeepEqual(items[2].Children[0], Category{ID: "show_action", Name: "动作"}) || len(items[3].Children) != 0 {
					t.Fatalf("unexpected children: %+v", items)
				}
				body, err := json.Marshal(items)
				if err != nil || !strings.Contains(string(body), "deep") || !strings.Contains(string(body), `{"id":"plain","name":"单级"}`) {
					t.Fatalf("category JSON=%s err=%v", body, err)
				}
			}
			check(engine.nativeCategories(t.Context(), descriptor.ID, true))
			if len(engine.categoryOptions) != 0 || len(engine.categoryVersions) != 0 {
				t.Fatal("partial results cached")
			}
			items, err := engine.nativeCategories(t.Context(), descriptor.ID, false)
			check(items, err)
			items[1].Children[0].Name = "changed return"
			check(engine.nativeCategories(t.Context(), descriptor.ID, false))
			cached, err := engine.nativeCategories(t.Context(), descriptor.ID, false)
			check(cached, err)
			cached[1].Children[0].Name = "changed cache copy"
			check(engine.nativeCategories(t.Context(), descriptor.ID, false))
			if len(host.requests) != 2 {
				t.Fatalf("memory cache dispatched categories %d times, want 2", len(host.requests))
			}
			engine.mu.Lock()
			engine.markCatalogDirtyLocked(descriptor.ID)
			snapshot := engine.takeCatalogSnapshotLocked()
			engine.categoryOptions[descriptor.ID][1].Children[0].Name = "changed after snapshot"
			engine.mu.Unlock()
			check(snapshot.shards[descriptor.ID].Categories[descriptor.ID], nil)
			if err := engine.saveCatalogSnapshot(snapshot); err != nil {
				t.Fatal(err)
			}
			reloaded := &nativeEngine{downloader: d, cacheDirectory: cache, directory: directory}
			reloaded.loadCatalogCache()
			check(reloaded.nativeCategories(t.Context(), descriptor.ID, false))
			if len(host.requests) != 2 {
				t.Fatalf("disk cache called JS again: categories dispatched %d times, want 2", len(host.requests))
			}
			if !ValidNativeCategory(descriptor.ID, "movie_action") || !ValidNativeCategory(descriptor.ID, "show_action") || ValidNativeCategory(descriptor.ID, "deep") {
				t.Fatal("category validation changed")
			}
			for _, id := range []string{"movie", "movie_action", "show_action"} {
				for page := 1; page <= 3; page++ {
					items, more, err := provider.CatalogPage(t.Context(), page, id)
					if err != nil || len(items) != 1 || more != (page < 3) || !strings.HasPrefix(items[0].ID, descriptor.ID+":"+id) {
						t.Fatalf("catalog %s page %d: %+v more=%v err=%v", id, page, items, more, err)
					}
				}
			}
		})
	}
}

func TestValidCategoryID(t *testing.T) {
	for _, id := range []string{"movie", "tag:action", "movie action", strings.Repeat("a", 128), strings.Repeat("剧", 42)} {
		if !validCategoryID(id) {
			t.Errorf("valid ID rejected: %q", id)
		}
	}
	for _, id := range []string{"", " movie", "movie ", "\tmovie", "movie\t", "\u3000movie", "movie\u00a0", "bad|id", "bad/id", "bad\\id", "bad\x00id", "bad\rid", "bad\nid", strings.Repeat("a", 129), strings.Repeat("剧", 43)} {
		if validCategoryID(id) || id != "" && ValidNativeCategory("childcatalog", id) {
			t.Errorf("invalid ID accepted: %q", id)
		}
	}
}

func TestNormalizeCategoryChildrenFiltersParents(t *testing.T) {
	invalidIDs := []string{"", " parent", "parent ", "\tparent", "parent\u3000", "bad|id", "bad/id", "bad\\id", "bad\x00id", "bad\rid", "bad\nid", strings.Repeat("a", 129), "app:recommend", "app:rank:hot", "local:电影"}
	categories := []Category{{Name: "全部"}}
	for _, id := range invalidIDs {
		categories = append(categories, Category{ID: id, Name: "非法父级", Children: []CategoryChild{{ID: "reusable", Name: "不可抢占"}}})
	}
	categories = append(categories,
		Category{ID: "movie", Name: "电影", Children: []CategoryChild{{ID: "series", Name: "不能抢占后续父级"}, {ID: "action", Name: " 动作 "}}},
		Category{ID: "movie", Name: "重复父级", Children: []CategoryChild{{ID: "reusable", Name: "不可抢占"}}},
		Category{ID: "series", Name: "剧集", Children: []CategoryChild{{ID: "action", Name: "重复子项"}, {ID: "reusable", Name: "可复用"}}},
		Category{ID: "plain", Name: "单级", Children: []CategoryChild{{ID: "action", Name: "重复"}, {ID: "empty", Name: " "}, {ID: "app:x", Name: "保留"}}},
	)
	items := normalizeCategoryChildren(categories)
	body, err := json.Marshal(items)
	want := `[{"id":"","name":"全部"},{"id":"movie","name":"电影","children":[{"id":"action","name":"动作"}]},{"id":"series","name":"剧集","children":[{"id":"reusable","name":"可复用"}]},{"id":"plain","name":"单级"}]`
	if err != nil || string(body) != want {
		t.Fatalf("normalized=%s want=%s err=%v", body, want, err)
	}
	if items[0].Children != nil || items[3].Children != nil {
		t.Fatalf("empty children must be nil: %+v", items)
	}
}

func TestCategoryChildrenNativeCatalogPaginationAndDiskCache(t *testing.T) {
	for _, api := range []string{"1", "2"} {
		t.Run("api"+api, func(t *testing.T) {
			directory := writeTestModule(t, `{"id":"childpaging","name":"二级分页","runtime":"js","api":`+api+`,"version":"1.0.0","adult":false,"hosts":["paging.example.invalid"]}`, `
module.exports = {
  categories() { return [{id:"movie",name:"电影",children:[{id:"action",name:"动作"},{id:"comedy",name:"喜剧"}]}]; },
  validCategory(id) { return ["movie","action","comedy"].includes(id); },
  catalogPage(page,id) {
    host.fetch({url:"https://paging.example.invalid/"+id+"/"+page});
    return {items:[{id:host.dramaId(id+"-"+page),title:id+":"+page}],hasMore:page<3};
  }
};`)
			module, err := readModule(directory)
			if err != nil {
				t.Fatal(err)
			}
			host := &moduleTestHost{}
			provider := module.provider(host)
			descriptor := module.descriptor()
			Register(descriptor, func(Host) Provider { return provider })
			t.Cleanup(func() { Unregister(descriptor.ID) })
			d := &Downloader{}
			cache := t.TempDir()
			newEngine := func() *nativeEngine {
				engine := &nativeEngine{downloader: d, cacheDirectory: cache, directory: directory,
					catalogs: map[string][]LibraryDrama{}, catalogStates: map[string]nativeCatalogState{}}
				t.Cleanup(func() {
					engine.mu.Lock()
					defer engine.mu.Unlock()
					engine.cancelCatalogFlushLocked()
				})
				return engine
			}
			checkPage := func(engine *nativeEngine, category string, page int) {
				t.Helper()
				result, err := engine.nativeCatalog(t.Context(), nativeInput{Source: descriptor.ID, Category: category, Page: page})
				want := fmt.Sprintf("%s:%s-%d", descriptor.ID, category, page)
				if err != nil || len(result.Items) != 1 || result.Items[0].ID != want || result.Page != page || result.HasMore != (page < 3) {
					t.Fatalf("%s page %d: %+v err=%v", category, page, result, err)
				}
			}
			checkCached := func(engine *nativeEngine, category string, page int, request bool) {
				t.Helper()
				result := engine.nativeCached(nativeCatalogKey(descriptor.ID, category))
				if request {
					var err error
					result, err = engine.nativeCatalog(t.Context(), nativeInput{Source: descriptor.ID, Category: category, Page: 1})
					if err != nil {
						t.Fatal(err)
					}
				}
				if len(result.Items) != page || result.Page != page || result.HasMore != (page < 3) || !result.Fresh {
					t.Fatalf("cached %s: %+v", category, result)
				}
				for i, item := range result.Items {
					if item.ID != fmt.Sprintf("%s:%s-%d", descriptor.ID, category, i+1) {
						t.Fatalf("mixed pagination in %s: %+v", category, result.Items)
					}
				}
			}
			engine := newEngine()
			if _, err := engine.nativeCategories(t.Context(), descriptor.ID, false); err != nil {
				t.Fatal(err)
			}
			checkPage(engine, "movie", 1)
			checkPage(engine, "action", 1)
			checkPage(engine, "movie", 2)
			checkPage(engine, "comedy", 1)
			checkPage(engine, "action", 2)
			checkPage(engine, "action", 3)
			checkCached(engine, "movie", 2, false)
			checkCached(engine, "action", 3, false)
			checkCached(engine, "comedy", 1, false)
			engine.mu.Lock()
			snapshot := engine.takeCatalogSnapshotLocked()
			engine.mu.Unlock()
			if err := engine.saveCatalogSnapshot(snapshot); err != nil {
				t.Fatal(err)
			}
			reloaded := newEngine()
			reloaded.loadCatalogCache()
			calls := len(host.requests)
			checkCached(reloaded, "comedy", 1, true)
			checkCached(reloaded, "movie", 2, true)
			checkCached(reloaded, "action", 3, true)
			if len(host.requests) != calls || calls != 6 {
				t.Fatalf("disk cache dispatched catalog: before=%d after=%d", calls, len(host.requests))
			}
			checkPage(reloaded, "comedy", 2)
			checkCached(reloaded, "movie", 2, false)
			checkPage(reloaded, "movie", 3)
			checkCached(reloaded, "action", 3, false)
			checkPage(reloaded, "comedy", 3)
			for _, category := range []string{"movie", "action", "comedy"} {
				checkCached(reloaded, category, 3, false)
			}
			if len(host.requests) != calls+3 {
				t.Fatalf("unexpected pagination dispatches: %d", len(host.requests))
			}
		})
	}
}

func TestExampleModuleServesCatalog(t *testing.T) {
	module, err := readModule(filepath.Join("..", "module_example", "jsexample"))
	if err != nil {
		t.Fatal(err)
	}
	p := module.provider(&moduleTestHost{})
	ctx := context.Background()

	categories, err := p.Categories(ctx, false)
	if err != nil || len(categories) != 2 || categories[0].ID != "romance" {
		t.Fatalf("categories = %v, %v", categories, err)
	}
	if len(categories[0].Children) != 2 || !module.validCategory("romance_modern") || !module.validCategory("romance_period") {
		t.Fatalf("example children: %+v", categories)
	}
	children, more, err := p.CatalogPage(ctx, 2, categories[0].Children[0].ID)
	if err != nil || !more || len(children) != 12 || children[0].ID != "jsexample:romance_modern-13" {
		t.Fatalf("child catalog: %+v more=%v err=%v", children, more, err)
	}
	dramas, more, err := p.CatalogPage(ctx, 1, "suspense")
	if err != nil || !more || len(dramas) != 12 || dramas[0].ID != "jsexample:suspense-1" || dramas[0].Source != "jsexample" {
		t.Fatalf("catalog page = %d items, more %v, first %+v, %v", len(dramas), more, dramas[:min(1, len(dramas))], err)
	}
	if _, _, err := p.CatalogPage(ctx, 1, "missing"); err == nil || !strings.Contains(err.Error(), "没有分类") {
		t.Fatalf("unknown category error = %v", err)
	}
	drama, chapters, err := p.Detail(ctx, "romance-3")
	if err != nil || drama.SourceID != "romance-3" || len(chapters) != 8 || chapters[7].ID != "jsexample:romance-3:8" || chapters[7].EpisodeString(0) != "8" {
		t.Fatalf("detail = %+v, %d chapters, %v", drama, len(chapters), err)
	}
	if _, err := p.ResolveMedia(ctx, Task{}); err == nil || !strings.Contains(err.Error(), "不能播放") {
		t.Fatalf("resolve media error = %v", err)
	}
	if !module.descriptor().ValidCategory("romance") || module.descriptor().ValidCategory("missing") {
		t.Fatal("validCategory did not follow the module")
	}
	searcher, ok := providerAs[Searcher](p)
	if !ok {
		t.Fatal("declared search capability is missing")
	}
	if found, _, err := searcher.Search(ctx, 1, "x"); err != nil || len(found) != 12 {
		t.Fatalf("search = %d items, %v", len(found), err)
	}
}

func TestModuleSuggestionsAcceptStringsAndTextEntries(t *testing.T) {
	directory := writeTestModule(t, `{"id":"suggesttest","name":"联想测试","runtime":"js","api":2,"adult":false,"hosts":["api.example.invalid"],"capabilities":["suggestions"]}`, `
module.exports = {
  suggestions(query) {
    if (query === "失败") throw new Error("联想请求失败");
    return [query, {text: "第二条"}, null, {text: 3}, {}, " ", "第三条"];
  },
};`)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	suggester, ok := providerAs[Suggester](module.provider(&moduleTestHost{}))
	if !ok {
		t.Fatal("未启用联想词能力")
	}
	items, err := suggester.Suggestions(t.Context(), "第一条")
	if err != nil || strings.Join(items, ",") != "第一条,第二条,第三条" {
		t.Fatalf("联想词 = %v, %v", items, err)
	}
	if _, err := suggester.Suggestions(t.Context(), "失败"); err == nil || err.Error() != "联想请求失败" {
		t.Fatalf("联想错误 = %v", err)
	}
}

func TestModuleHostFetchKeepsBinaryBodies(t *testing.T) {
	directory := writeTestModule(t, `{"id":"binarytest","name":"二进制测试","runtime":"js","api":1,"adult":false,"hosts":["api.example.invalid"]}`, `
module.exports = {
  categories() {
    const response = host.fetch({ method: "POST", url: "https://api.example.invalid/raw", body: new Uint8Array([255, 0, 128]), binary: true });
    const packed = host.gunzip(host.gzip(response.body));
    return [{ id: host.hexEncode(response.body), name: host.hexEncode(packed) }];
  },
};`)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	host := &moduleTestHost{state: map[string][]byte{}}
	categories, err := module.provider(host).Categories(context.Background(), false)
	want := "706f6e6720ff0080"
	if err != nil || len(categories) != 1 || categories[0].ID != want || categories[0].Name != want {
		t.Fatalf("categories = %v, %v", categories, err)
	}
	if len(host.requests) != 1 || string(host.requests[0].Body) != "\xff\x00\x80" {
		t.Fatalf("requests = %+v", host.requests)
	}
}

func TestModuleHostRestrictsFetchAndIsolatesState(t *testing.T) {
	directory := writeTestModule(t, `{"id":"hosttest","name":"宿主测试","runtime":"js","api":1,"adult":false,"hosts":["api.example.invalid","*.cdn.example.invalid"]}`, `
module.exports = {
  categories() {
    host.saveState("token", "abc");
    const response = host.fetch({ method: "POST", url: "https://api.example.invalid/ping", headers: { "X-A": "1" }, body: "ping" });
    return [{ id: host.loadState("token"), name: response.body + " " + response.status + " " + response.headers["X-Test"][0] }];
  },
  catalogPage(page, category) {
    host.fetch({ url: category });
    return { items: [], hasMore: false };
  },
};`)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	host := &moduleTestHost{state: map[string][]byte{}}
	p := module.provider(host)
	ctx := context.Background()

	categories, err := p.Categories(ctx, false)
	if err != nil || len(categories) != 1 || categories[0].ID != "abc" || categories[0].Name != "pong ping 200 yes" {
		t.Fatalf("categories = %v, %v", categories, err)
	}
	if len(host.requests) != 1 || host.requests[0].Method != "POST" || host.requests[0].Header["X-A"] != "1" {
		t.Fatalf("requests = %+v", host.requests)
	}
	if string(host.state["module-hosttest-token"]) != "abc" {
		t.Fatalf("state keys = %v", host.state)
	}
	if _, _, err := p.CatalogPage(ctx, 1, "https://a.cdn.example.invalid/x"); err != nil {
		t.Fatalf("wildcard host rejected: %v", err)
	}
	for _, address := range []string{"https://evil.invalid/x", "https://cdn.example.invalid/x", "https://api.example.invalid.evil.invalid/x", "file:///etc/passwd"} {
		if _, _, err := p.CatalogPage(ctx, 1, address); err == nil {
			t.Fatalf("fetch to %s was allowed", address)
		}
	}
	if len(host.requests) != 2 {
		t.Fatalf("host saw %d requests, want 2", len(host.requests))
	}
	if _, ok := providerAs[Searcher](p); ok {
		t.Fatal("undeclared search capability is exposed")
	}
}

func TestModuleCallStopsWithContext(t *testing.T) {
	directory := writeTestModule(t, `{"id":"looptest","name":"循环测试","runtime":"js","api":1,"adult":false}`, `
module.exports = {
  categories(force) {
    if (force) for (;;) {}
    return [];
  },
  detail: async function () {},
};`)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	p := module.provider(&moduleTestHost{})
	ctx, cancel := context.WithTimeout(context.Background(), 100*time.Millisecond)
	defer cancel()
	if _, err := p.Categories(ctx, true); !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("endless loop error = %v", err)
	}
	if _, err := p.Categories(context.Background(), false); err != nil {
		t.Fatalf("instance unusable after interrupt: %v", err)
	}
	if _, _, err := p.Detail(context.Background(), "x"); err == nil || !strings.Contains(err.Error(), "异步") {
		t.Fatalf("async function error = %v", err)
	}
	if _, _, err := p.CatalogPage(context.Background(), 1, ""); err == nil || !strings.Contains(err.Error(), "未导出") {
		t.Fatalf("missing export error = %v", err)
	}
}

func TestModuleAccountAndLoginError(t *testing.T) {
	directory := writeTestModule(t, `{"id":"accounttest","name":"账号测试","runtime":"js","api":1,"adult":false,"capabilities":["account"]}`, `
module.exports = {
  account(command, payload) {
    return host.exclusive(() => ({ command, name: payload ? payload.name : "" }));
  },
  detail() {
    const failure = new Error("需要登录");
    failure.loginRequired = true;
    throw failure;
  },
  categories() {
    return host.exclusive(() => { throw new Error("临界区出错"); });
  },
};`)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	p := module.provider(&moduleTestHost{})
	account, ok := providerAs[AccountProvider](p)
	if !ok {
		t.Fatal("declared account capability is missing")
	}
	result, err := account.Account(context.Background(), "login", []byte(`{"name":"neko"}`))
	if row, _ := result.(map[string]any); err != nil || row["command"] != "login" || row["name"] != "neko" {
		t.Fatalf("account = %v, %v", result, err)
	}
	if result, err := account.Account(context.Background(), "", nil); err != nil || result.(map[string]any)["name"] != "" {
		t.Fatalf("account status = %v, %v", result, err)
	}
	if _, _, err := p.Detail(context.Background(), "x"); !errors.Is(err, ErrSourceLogin) || err.Error() != "需要登录" {
		t.Fatalf("login error = %v", err)
	}
	if _, err := p.Categories(context.Background(), false); err == nil || !strings.Contains(err.Error(), "临界区出错") {
		t.Fatalf("exclusive error = %v", err)
	}
	if _, err := account.Account(context.Background(), "again", nil); err != nil {
		t.Fatalf("exclusive lock was not released: %v", err)
	}
}

func TestModuleSourceUnavailableError(t *testing.T) {
	directory := writeTestModule(t, `{"id":"unavailabletest","name":"不可用测试","runtime":"js","api":1,"adult":false}`, `
module.exports = {
  detail() {
    const failure = new Error("剧集已下架或不存在");
    failure.sourceUnavailable = true;
    throw failure;
  },
};`)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	_, _, err = module.provider(&moduleTestHost{}).Detail(context.Background(), "x")
	if !errors.Is(err, ErrSourceUnavailable) || err.Error() != "剧集已下架或不存在" {
		t.Fatalf("unavailable error = %v", err)
	}
}

type moduleStatusHost struct{ moduleTestHost }

func (host *moduleStatusHost) Fetch(context.Context, HTTPRequest) (HTTPResponse, error) {
	return HTTPResponse{Status: 503, Body: []byte(`{"message":"忙"}`), Blocked: true}, errors.New("HTTP 503")
}

func TestModuleFetchErrorCarriesResponse(t *testing.T) {
	directory := writeTestModule(t, `{"id":"statustest","name":"状态测试","runtime":"js","api":1,"adult":false,"hosts":["api.example.invalid"]}`, `
module.exports = {
  categories() {
    try {
      host.fetch({ url: "https://api.example.invalid/x", acceptStatus: [401] });
    } catch (error) {
      return [{ id: String(error.status), name: error.body + " " + error.blocked + " " + error.message }];
    }
    return [];
  },
};`)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	categories, err := module.provider(&moduleStatusHost{}).Categories(context.Background(), false)
	if err != nil || len(categories) != 1 || categories[0].ID != "503" || categories[0].Name != `{"message":"忙"} true HTTP 503` {
		t.Fatalf("categories = %v, %v", categories, err)
	}
}

func TestPreserveIntegers(t *testing.T) {
	input := `{"id":7701280094358096920,"small":42,"neg":-9007199254740993,"edge":9007199254740991,"float":1.5e3,"text":"12345678901234567890 \"7701280094358096920\"","list":[18446744073709551616,0]}`
	want := `{"id":"7701280094358096920","small":42,"neg":"-9007199254740993","edge":9007199254740991,"float":1.5e3,"text":"12345678901234567890 \"7701280094358096920\"","list":["18446744073709551616",0]}`
	if got := preserveIntegers(input); got != want {
		t.Fatalf("preserveIntegers =\n%s\nwant\n%s", got, want)
	}
}

func TestModuleHostUtilitiesAndOptionalCapabilities(t *testing.T) {
	directory := writeTestModule(t, `{"id":"utiltest","name":"工具测试","runtime":"js","api":1,"adult":false,"capabilities":["search","danmaku","rankings"],
"rankings":[{"id":"util-hot","name":"热榜","description":"说明"}]}`, `
module.exports = {
  categories(force) {
    return force ? { items: [{ id: "a", name: "A" }], incomplete: true } : [{ id: "b", name: "B" }];
  },
  catalogPage(page) {
    return { items: [{ id: host.dramaId("x" + page), title: "x" }], hasMore: false, warning: page > 1 ? "部分失败" : "" };
  },
  search(page, query) {
    const key = host.hexDecode("000102030405060708090a0b0c0d0e0f");
    const sealed = host.aesCbcEncrypt(key, key, host.utf8Encode("0123456789abcdef"));
    host.cacheSet("query", query, 0);
    const parsed = JSON.parse(host.preserveIntegers('{"id":7701280094358096920}'));
    return {
      items: [{ id: host.dramaId(parsed.id), title: [
        host.hexEncode(host.md5("abc")), host.hexEncode(host.sha256(host.utf8Encode("abc"))), host.hexEncode(host.sha512(host.utf8Encode("abc"))), host.base64Encode(sealed),
        host.utf8Decode(host.base64Decode("57qi5p6c")), host.cacheGet("query"), String(host.cacheGet("missing")), String(host.randomBytes(5).length),
        host.resolveUrl("https://a.example/x/y.html", "../z?q=1"),
      ].join("|") }],
      hasMore: true,
      warning: "注意",
    };
  },
  detail() {
    return host.exclusive(() => host.exclusive(() => ({})));
  },
  danmakuIds(task) {
    return task.chapter.videoUrl === "ok" ? { series: "s", video: "v" } : null;
  },
  danmaku(series, video, start, duration) {
    return { episodeId: video, items: [{ id: "1", text: series, timeMs: start }], startMs: start, nextMs: duration, total: 1 };
  },
  rankingPage(board, page) {
    return { items: [{ rank: page, drama: { id: host.dramaId(board), title: board } }], hasMore: false };
  },
};`)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	p := module.provider(&moduleTestHost{state: map[string][]byte{}})
	ctx := context.Background()
	if categories, err := p.Categories(ctx, true); !errors.Is(err, ErrCategoriesIncomplete) || len(categories) != 1 || categories[0].ID != "a" {
		t.Fatalf("incomplete categories = %v, %v", categories, err)
	}
	if categories, err := p.Categories(ctx, false); err != nil || len(categories) != 1 || categories[0].ID != "b" {
		t.Fatalf("categories = %v, %v", categories, err)
	}
	if items, _, err := p.CatalogPage(ctx, 2, ""); err == nil || err.Error() != "部分失败" || len(items) != 1 {
		t.Fatalf("catalog warning = %v, %v", items, err)
	}
	searcher, ok := providerAs[WarningSearcher](p)
	if !ok {
		t.Fatal("search capability does not expose warnings")
	}
	items, more, warning, err := searcher.SearchWithWarning(ctx, 1, "红果")
	want := "900150983cd24fb0d6963f7d28e17f72|ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad|ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f|oYSMQruLXhpGrNlYzP7FTw==|红果|红果|null|5|https://a.example/z?q=1"
	if err != nil || !more || warning != "注意" || len(items) != 1 || items[0].Title != want || items[0].ID != "utiltest:7701280094358096920" {
		t.Fatalf("search = %+v, %v, %q, %v", items, more, warning, err)
	}
	if _, _, err := p.Detail(ctx, "x"); err == nil || !strings.Contains(err.Error(), "不可重入") {
		t.Fatalf("nested exclusive error = %v", err)
	}
	danmaku, ok := providerAs[DanmakuProvider](p)
	if !ok {
		t.Fatal("declared danmaku capability is missing")
	}
	if _, _, valid := danmaku.DanmakuIDs(Task{Chapter: Chapter{VideoURL: "no"}}); valid {
		t.Fatal("danmaku ids accepted a rejected task")
	}
	series, video, valid := danmaku.DanmakuIDs(Task{Chapter: Chapter{VideoURL: "ok"}})
	if page, err := danmaku.Danmaku(ctx, series, video, 5, 9); !valid || err != nil || page.Items[0].Text != "s" || page.NextMS != 9 {
		t.Fatalf("danmaku = %+v, %v", page, err)
	}
	boards := module.descriptor().Rankings
	if len(boards) != 1 || boards[0].Source != "utiltest" || boards[0].Name != "热榜" {
		t.Fatalf("boards = %+v", boards)
	}
	ranker, _ := providerAs[Ranker](p)
	if page, err := ranker.RankingPage(ctx, boards[0], 3); err != nil || page.Items[0].Rank != 3 || page.Items[0].Drama.Title != "util-hot" {
		t.Fatalf("ranking = %+v, %v", page, err)
	}
	if _, ok := providerAs[Suggester](p); ok {
		t.Fatal("undeclared suggestions capability is exposed")
	}
}

func TestModuleCryptoAndMediaAuthorization(t *testing.T) {
	directory := writeTestModule(t, `{"id":"cryptotest","name":"加密测试","runtime":"js","api":1,"adult":false,"hosts":["media.example"],
"capabilities":["search","mediaAuth"],"mediaAuthPaths":["/key/"]}`, `
module.exports = {
  categories() { return []; },
  catalogPage() { return { items: [], hasMore: false }; },
  search() {
    const key = host.hexDecode("000102030405060708090a0b0c0d0e0f");
    const plain = host.utf8Decode(host.aesCbcDecrypt(key, key, host.aesCbcEncrypt(key, key, host.utf8Encode("0123456789abcdef"))));
    const nonce = host.hexDecode("000000000000000000000001");
    const sealed = host.aesGcmSeal(key, nonce, "红果", "aad");
    const opened = host.utf8Decode(host.aesGcmOpen(key, nonce, sealed, "aad"));
    let tampered = "accepted";
    try { host.aesGcmOpen(key, nonce, sealed, "other"); } catch (error) { tampered = "rejected"; }
    const left = host.ecdhP256KeyPair(), right = host.ecdhP256KeyPair();
    const agreed = host.hexEncode(host.ecdhP256(left.privateKey, right.publicKey)) === host.hexEncode(host.ecdhP256(right.privateKey, left.publicKey));
    const okm = host.hexEncode(host.hkdfSha256(host.hexDecode("0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b"),
      host.hexDecode("000102030405060708090a0b0c"), host.hexDecode("f0f1f2f3f4f5f6f7f8f9"), 42));
    return { items: [{ id: host.dramaId("x"), title: [plain, opened, tampered, agreed, left.publicKey.length, okm].join("|") }], hasMore: false };
  },
  detail() { return {}; },
  resolveMedia() { return {}; },
  mediaAuthorization(address, referer) {
    return { header: "X-Token", value: host.cacheGet("token") || address + "|" + referer };
  },
  rejectMediaAuthorization(address, value) {
    host.cacheSet("token", "renewed", 0);
  },
};`)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	p := module.provider(&moduleTestHost{state: map[string][]byte{}})
	ctx := context.Background()
	searcher, _ := providerAs[Searcher](p)
	items, _, err := searcher.Search(ctx, 1, "x")
	want := "0123456789abcdef|红果|rejected|true|65|3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865"
	if err != nil || len(items) != 1 || items[0].Title != want {
		t.Fatalf("crypto = %+v, %v", items, err)
	}
	authorizer, ok := providerAs[MediaAuthorizer](p)
	if !ok {
		t.Fatal("declared media authorization capability is missing")
	}
	key, _ := url.Parse("https://media.example/key/1")
	for _, raw := range []string{"https://media.example/seg/1.ts", "https://other.example/key/1"} {
		if address, _ := url.Parse(raw); authorizer.AuthorizesMedia(address) {
			t.Fatalf("authorized %s", raw)
		}
	}
	if !authorizer.AuthorizesMedia(key) {
		t.Fatal("declared media path is not authorized")
	}
	if header, value, err := authorizer.MediaAuthorization(ctx, key, "https://media.example/"); err != nil || header != "X-Token" || value != "https://media.example/key/1|https://media.example/" {
		t.Fatalf("authorization = %q %q %v", header, value, err)
	}
	authorizer.RejectMediaAuthorization(key, "old")
	if _, value, err := authorizer.MediaAuthorization(ctx, key, ""); err != nil || value != "renewed" {
		t.Fatalf("renewed authorization = %q %v", value, err)
	}
	if _, err := parseModule([]byte(`{"id":"x","name":"x","runtime":"js","api":1,"adult":false,"capabilities":["mediaAuth"]}`), []byte("")); err == nil {
		t.Fatal("media authorization without paths was accepted")
	}
	if _, err := parseModule([]byte(`{"id":"x","name":"x","runtime":"js","api":1}`), []byte("")); err == nil {
		t.Fatal("manifest without adult was accepted")
	}
	if _, err := parseModule([]byte(`{"id":"x","name":"x","runtime":"js","api":1,"adult":"yes"}`), []byte("")); err == nil {
		t.Fatal("manifest with non-boolean adult was accepted")
	}
}

func TestLazyModuleCompilationKeepsItsEntryRevision(t *testing.T) {
	directory := writeTestModule(t, `{"id":"lazy","name":"Lazy","runtime":"js","api":1,"adult":false}`, `module.exports = {};`)
	loaded, err := readModuleManifest(directory)
	if err != nil || loaded.program != nil {
		t.Fatalf("expected a module without a compiled program: %v", err)
	}
	stale, err := readModuleManifest(directory)
	if err != nil {
		t.Fatal(err)
	}
	program, err := loaded.compiledProgram()
	if err != nil || program == nil {
		t.Fatalf("lazy compile: %v", err)
	}
	if err := os.WriteFile(filepath.Join(directory, moduleEntry), []byte(`module.exports = { replaced: true };`), 0600); err != nil {
		t.Fatal(err)
	}
	if next, err := loaded.compiledProgram(); err != nil || next != program {
		t.Fatalf("compiled program was not reused: %v", err)
	}
	if _, err := stale.compiledProgram(); err == nil {
		t.Fatal("compiled a replacement entry with a stale manifest")
	}
}

func TestBrokenLazyModuleIsDisabledUntilReloaded(t *testing.T) {
	const id = "lazybroken"
	directory := writeTestModule(t, `{"id":"lazybroken","name":"Broken","runtime":"js","api":1,"adult":false}`, `module.exports = ;`)
	data := t.TempDir()
	downloader := &Downloader{cfg: Config{dataDir: data}, diagnostics: newDiagnosticLog(data)}
	target := filepath.Join(downloader.moduleRoot(), id)
	if err := os.CopyFS(target, os.DirFS(directory)); err != nil {
		t.Fatal(err)
	}
	loadedModules.Lock()
	downloader.registerModuleLocked(id)
	loadedModules.Unlock()
	t.Cleanup(func() {
		loadedModules.Lock()
		defer loadedModules.Unlock()
		Unregister(id)
		delete(loadedModules.ids, id)
	})
	if !nativeSourceAvailable(id) {
		t.Fatal("module was not registered lazily")
	}
	nativeState.Lock()
	previous := nativeState.engine
	nativeState.engine = &nativeEngine{downloader: downloader}
	nativeState.Unlock()
	t.Cleanup(func() {
		nativeState.Lock()
		nativeState.engine = previous
		nativeState.Unlock()
	})
	for range 2 {
		var response struct {
			OK      bool               `json:"ok"`
			Code    string             `json:"code"`
			Sources []nativeSourceInfo `json:"sources"`
		}
		raw := NativeRequest(`{"action":"categories","source":"lazybroken"}`)
		if err := json.Unmarshal([]byte(raw), &response); err != nil || response.OK || response.Code != "module_load" {
			t.Fatalf("expected a module load error, got %s (%v)", raw, err)
		}
		disabled := false
		for _, source := range response.Sources {
			if source.ID == id {
				disabled = !source.Available
			}
		}
		if !disabled || nativeSourceAvailable(id) {
			t.Fatalf("expected the source to be disabled: %s", raw)
		}
	}
	log, err := os.ReadFile(filepath.Join(data, "logs", "app.log"))
	if err != nil || strings.Count(string(log), `"event":"module_load"`) != 1 {
		t.Fatalf("expected a single diagnostic: %s (%v)", log, err)
	}
	if err := os.WriteFile(filepath.Join(target, moduleEntry), []byte(`module.exports = {};`), 0o600); err != nil {
		t.Fatal(err)
	}
	loadedModules.Lock()
	downloader.reloadModuleLocked(id)
	loadedModules.Unlock()
	if !nativeSourceAvailable(id) {
		t.Fatal("reloading the repaired module did not restore availability")
	}
}

func TestLoadModulesRegistersAndReplaces(t *testing.T) {
	data := t.TempDir()
	target := filepath.Join(data, moduleDirectory, "jsexample")
	if err := os.CopyFS(target, os.DirFS(filepath.Join("..", "module_example", "jsexample"))); err != nil {
		t.Fatal(err)
	}
	broken := filepath.Join(data, moduleDirectory, "broken")
	if err := os.MkdirAll(broken, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(broken, moduleManifest), []byte(`{"id":"other","name":"x","runtime":"js","api":1,"adult":false}`), 0o600); err != nil {
		t.Fatal(err)
	}
	downloader := &Downloader{cfg: Config{dataDir: data}}
	downloader.loadModules()
	t.Cleanup(func() {
		if err := os.RemoveAll(filepath.Join(data, moduleDirectory)); err != nil {
			t.Fatal(err)
		}
		downloader.loadModules()
	})
	if !nativeSourceAvailable("jsexample") {
		t.Fatal("loaded module is not available")
	}
	if registeredProviderSource("other") || registeredProviderSource("broken") {
		t.Fatal("broken module was registered")
	}
	first, ok := downloader.provider("jsexample")
	if !ok {
		t.Fatal("loaded module has no provider")
	}
	downloader.loadModules()
	second, ok := downloader.provider("jsexample")
	if !ok || second == first {
		t.Fatal("reload did not replace the provider")
	}
}

func TestDownloaderResolveRedirectAndFetchURL(t *testing.T) {
	var externalHits atomic.Int32
	external := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		externalHits.Add(1)
		writer.WriteHeader(http.StatusOK)
	}))
	defer external.Close()

	var seenUA atomic.Value
	origin := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		seenUA.Store(request.Header.Get("User-Agent"))
		switch request.URL.Path {
		case "/sign/1":
			http.Redirect(writer, request, external.URL+"/video/1.ts", http.StatusFound)
		case "/hop1":
			http.Redirect(writer, request, "/hop2", http.StatusFound)
		case "/hop2":
			writer.WriteHeader(http.StatusOK)
		case "/loop":
			http.Redirect(writer, request, "/loop", http.StatusFound)
		case "/badscheme":
			writer.Header().Set("Location", "file:///etc/passwd")
			writer.WriteHeader(http.StatusFound)
		case "/forbidden":
			writer.WriteHeader(http.StatusForbidden)
		case "/fetch-redirect":
			http.Redirect(writer, request, "/fetch-final", http.StatusFound)
		case "/fetch-final":
			_, _ = writer.Write([]byte("ok"))
		default:
			writer.WriteHeader(http.StatusNotFound)
		}
	}))
	defer origin.Close()

	downloader := &Downloader{client: origin.Client()}
	ctx := context.Background()

	got, err := downloader.ResolveRedirect(ctx, origin.URL+"/sign/1")
	if err != nil || got != external.URL+"/video/1.ts" {
		t.Fatalf("cross-host redirect = %q, %v", got, err)
	}
	if externalHits.Load() != 0 {
		t.Fatalf("cross-host redirect probed external target %d times", externalHits.Load())
	}
	if ua, _ := seenUA.Load().(string); ua != UserAgent {
		t.Fatalf("resolve redirect User-Agent = %q, want %q", ua, UserAgent)
	}
	if got, err := downloader.ResolveRedirect(ctx, origin.URL+"/hop1"); err != nil || got != origin.URL+"/hop2" {
		t.Fatalf("same-host redirect = %q, %v", got, err)
	}
	for _, path := range []string{"/forbidden", "/loop", "/badscheme"} {
		if got, err := downloader.ResolveRedirect(ctx, origin.URL+path); err == nil {
			t.Fatalf("%s unexpectedly succeeded with %q", path, got)
		}
	}
	response, err := downloader.Fetch(ctx, HTTPRequest{Label: "测试", Method: http.MethodGet, URL: origin.URL + "/fetch-redirect", FollowRedirects: true})
	if err != nil || response.URL != origin.URL+"/fetch-final" || string(response.Body) != "ok" {
		t.Fatalf("fetch redirect = %+v, %v", response, err)
	}
}

func TestModuleHostResolveRedirectsAndFetchURL(t *testing.T) {
	directory := writeTestModule(t, `{"id":"redirecttest","name":"跳转测试","runtime":"js","api":1,"adult":false,"hosts":["gate.example.invalid"]}`, `
module.exports = {
  categories() {
    const response = host.fetch({ url: "https://gate.example.invalid/start" });
    const list = host.resolveRedirects([
      "https://gate.example.invalid/ok",
      "https://gate.example.invalid/fail",
    ]);
    return [{ id: response.url, name: list.join("|") }];
  },
  catalogPage(page, category) {
    if (category === "too-many") {
      const urls = [];
      for (let i = 0; i < 600; i++) urls.push("https://gate.example.invalid/" + i);
      host.resolveRedirects(urls);
    } else {
      host.resolveRedirects([category]);
    }
    return { items: [], hasMore: false };
  },
};`)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	host := &moduleTestHost{
		resolveRedirect: func(_ context.Context, raw string) (string, error) {
			if strings.HasSuffix(raw, "/ok") {
				return "https://cdn.example.invalid/seg.ts", nil
			}
			return "", errors.New("HTTP 403")
		},
	}
	p := module.provider(host)
	ctx := context.Background()

	categories, err := p.Categories(ctx, false)
	want := "https://cdn.example.invalid/seg.ts|https://gate.example.invalid/fail"
	if err != nil || len(categories) != 1 || categories[0].ID != "https://gate.example.invalid/start" || categories[0].Name != want {
		t.Fatalf("categories = %+v, %v", categories, err)
	}
	if _, _, err := p.CatalogPage(ctx, 1, "https://other.example.invalid/x"); err == nil {
		t.Fatal("undeclared host was allowed in resolveRedirects")
	}
	if _, _, err := p.CatalogPage(ctx, 1, "too-many"); err == nil {
		t.Fatal("oversized redirect batch was allowed")
	}
}
