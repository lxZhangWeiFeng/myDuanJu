package core

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"sync"
	"testing"
	"time"
)

func hierarchyTestEngine(t *testing.T, api int, code string) *nativeEngine {
	t.Helper()
	directory := writeTestModule(t, fmt.Sprintf(`{"id":"hierarchytest","name":"示例目录","version":"1.0.0","runtime":"js","adult":false,"api":%d,"hosts":["catalog.example.invalid"]}`, api), code)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	provider := module.provider(&moduleTestHost{state: map[string][]byte{}})
	Register(module.descriptor(), func(Host) Provider { return provider })
	t.Cleanup(func() { Unregister("hierarchytest") })
	root := t.TempDir()
	engine := testDataEngine(t, filepath.Join(root, "data"), filepath.Join(root, "cache"), filepath.Join(root, "downloads"))
	engine.downloader = &Downloader{cfg: Config{dataDir: engine.directory, cacheDir: engine.cacheDirectory}}
	engine.catalogs = map[string][]LibraryDrama{}
	engine.catalogStates = map[string]nativeCatalogState{}
	t.Cleanup(func() { engine.mu.Lock(); defer engine.mu.Unlock(); engine.cancelCatalogFlushLocked() })
	return engine
}

func TestFlexibleCategoryTreeAndClone(t *testing.T) {
	container := false
	filters := []CategoryFilter{{Key: "sort", Name: "排序", Options: []CategoryFilterOption{{Value: "", Name: "全部"}, {Value: "new", Name: "最新"}, {Value: "new", Name: "重复"}}}}
	categories := normalizeCategoryChildren([]Category{
		{ID: "channel", Name: "频道", Selectable: &container, Layout: "auto", Children: []Category{
			{ID: "tab", Name: "标签", Children: []Category{{ID: "leaf", Name: "三级", Layout: "avatar", Filters: filters, Children: []Category{{ID: "fourth", Name: "截断"}}}, {ID: "sibling", Name: "不能抢占顶层"}}},
			{ID: "empty", Name: "空容器", Selectable: &container},
		}},
		{ID: "sibling", Name: "顶层"},
		{ID: "bad|id", Name: "非法"},
		{ID: "local:reserved", Name: "保留"},
	})
	if len(categories) != 2 || len(categories[0].Children) != 1 || len(categories[0].Children[0].Children) != 1 {
		t.Fatalf("tree=%+v", categories)
	}
	leaf := categories[0].Children[0].Children[0]
	if leaf.Children != nil || leaf.Layout != "avatar" || len(leaf.Filters) != 1 || len(leaf.Filters[0].Options) != 2 {
		t.Fatalf("leaf=%+v", leaf)
	}
	cloned := cloneCategories(categories)
	*cloned[0].Selectable = true
	cloned[0].Children[0].Children[0].Filters[0].Options[0].Name = "changed"
	if *categories[0].Selectable || categories[0].Children[0].Children[0].Filters[0].Options[0].Name != "全部" {
		t.Fatal("category clone aliases original")
	}
	body, err := json.Marshal(categories[1])
	if err != nil || string(body) != `{"id":"sibling","name":"顶层"}` {
		t.Fatalf("legacy JSON=%s err=%v", body, err)
	}
}

func TestCategoryFilterBounds(t *testing.T) {
	var filters []CategoryFilter
	for index := 0; index < 10; index++ {
		filter := CategoryFilter{Key: fmt.Sprintf("k%d", index), Name: "筛选"}
		for option := 0; option < 70; option++ {
			filter.Options = append(filter.Options, CategoryFilterOption{Value: fmt.Sprint(option), Name: "值"})
		}
		filters = append(filters, filter)
	}
	filters = append([]CategoryFilter{{Key: "invalid key", Name: "非法"}, {Key: "empty", Name: "空选项"}}, filters...)
	cleaned := normalizeCategoryFilters(filters)
	if len(cleaned) != 8 {
		t.Fatalf("filter count=%d", len(cleaned))
	}
	for _, filter := range cleaned {
		if len(filter.Options) != 64 {
			t.Fatalf("options=%d", len(filter.Options))
		}
	}
	request := map[string]string{"invalid key": "x", "empty": "", "pipe": "x|y", "nul": "\x00", "long": strings.Repeat("a", 129), "sort": "new", "region": "中 文"}
	normalized := normalizeCatalogFilters(request)
	if !reflect.DeepEqual(normalized, map[string]string{"sort": "new", "region": "中 文"}) {
		t.Fatalf("filters=%v", normalized)
	}
	if key := filteredNativeCatalogKey("hierarchytest", "tab", normalized); key != "hierarchytest|tab|filters:region=%E4%B8%AD+%E6%96%87&sort=new" {
		t.Fatalf("key=%s", key)
	}
	if filteredNativeCatalogKey("hierarchytest", "tab", nil) != nativeCatalogKey("hierarchytest", "tab") {
		t.Fatal("legacy cache key changed")
	}
	for index := 0; index < 20; index++ {
		request[fmt.Sprintf("k%d", index)] = "v"
	}
	if len(normalizeCatalogFilters(request)) != 8 {
		t.Fatal("request filter count is unbounded")
	}
}

func TestFlatCategoryGroupsAndIncludeAll(t *testing.T) {
	for _, api := range []int{1, 2} {
		t.Run(fmt.Sprint(api), func(t *testing.T) {
			engine := hierarchyTestEngine(t, api, `module.exports={categories(){return [{id:"group:0",name:"精选",group:"分类"},{id:"tag:1",name:"标签",group:"分类",filters:[{key:"sort",name:"排序",options:[{value:"",name:"全部"}]}]},{id:"creators",name:"全部作者",group:"作者",layout:"avatar"}]},validCategory(){return true},catalogPage(){return {items:[],hasMore:false}}};`)
			categories, err := engine.nativeCategories(t.Context(), "hierarchytest", false)
			if err != nil || len(categories) != 2 || categories[0].ID == "group:0" || categories[0].Name != "分类" || *categories[0].Selectable || categories[1].Children[0].Layout != "avatar" || len(categories[0].Children[1].Filters) != 1 {
				t.Fatalf("categories=%+v err=%v", categories, err)
			}
			cached, err := engine.nativeCategories(t.Context(), "hierarchytest", false)
			if err != nil || !reflect.DeepEqual(categories, cached) {
				t.Fatal("group cache mismatch")
			}
		})
	}
	t.Run("single without all", func(t *testing.T) {
		engine := hierarchyTestEngine(t, 2, `let calls=0;module.exports={categories(){if(++calls>1)throw new Error("cache miss");return {items:[{id:"only",name:"唯一分类"}],includeAll:false}},validCategory(){return true},catalogPage(){return {items:[],hasMore:false}}};`)
		for index := 0; index < 2; index++ {
			categories, err := engine.nativeCategories(t.Context(), "hierarchytest", false)
			if err != nil || len(categories) != 1 || categories[0].ID != "only" {
				t.Fatalf("categories=%+v err=%v", categories, err)
			}
		}
	})
	t.Run("explicit all", func(t *testing.T) {
		engine := hierarchyTestEngine(t, 2, `module.exports={categories(){return {items:[{id:"a",name:"甲",group:"甲组"},{id:"b",name:"乙",group:"乙组"}],includeAll:true}},validCategory(){return true},catalogPage(){return {items:[],hasMore:false}}};`)
		categories, err := engine.nativeCategories(t.Context(), "hierarchytest", false)
		if err != nil || len(categories) != 3 || categories[0].ID != "" {
			t.Fatalf("categories=%+v err=%v", categories, err)
		}
	})
}

func TestEmptyCategoryOptionsAreRejectedWithoutCaching(t *testing.T) {
	for _, test := range []struct {
		name     string
		response string
	}{
		{"empty", `[]`},
		{"empty without all", `{items:[],includeAll:false}`},
		{"default all", `[{id:"",name:"全部"}]`},
		{"default all included", `{items:[{id:"",name:"全部"}],includeAll:true}`},
		{"default all excluded", `{items:[{id:"",name:"全部"}],includeAll:false}`},
		{"metadata all excluded", `{items:[{id:"",name:"全部",layout:"avatar"}],includeAll:false}`},
		{"invalid metadata", `[{id:"",name:"全部",layout:"invalid",filters:[{key:"invalid key",name:"排序",options:[{value:"new",name:"最新"}]}],children:[{id:"bad|id",name:"无效"}]}]`},
	} {
		t.Run(test.name, func(t *testing.T) {
			engine := hierarchyTestEngine(t, 2, `let calls=0;module.exports={categories(){if(++calls===1)return `+test.response+`;return {items:[{id:"recovered",name:"恢复分类"}],includeAll:false}}};`)
			if _, err := engine.nativeCategoryOptions(t.Context(), "hierarchytest", false); err == nil || err.Error() != "站源暂未返回内容分类，请稍后重试" {
				t.Fatalf("empty categories error=%v", err)
			}
			engine.mu.Lock()
			_, cached := engine.categoryOptions["hierarchytest"]
			_, versioned := engine.categoryVersions["hierarchytest"]
			engine.mu.Unlock()
			if cached || versioned {
				t.Fatal("empty categories were cached")
			}
			options, err := engine.nativeCategoryOptions(t.Context(), "hierarchytest", false)
			if err != nil || len(options.Items) != 1 || options.Items[0].ID != "recovered" || options.IncludeAll == nil || *options.IncludeAll {
				t.Fatalf("recovered categories=%+v err=%v", options, err)
			}
		})
	}
}

func TestSingleExplicitAllCategoryMetadataIsCached(t *testing.T) {
	for _, api := range []int{1, 2} {
		for _, test := range []struct {
			name   string
			fields string
			want   Category
		}{
			{"layout", `layout:"horizontal"`, Category{Name: "精选", Layout: "horizontal"}},
			{"filters", `filters:[{key:"sort",name:"排序",options:[{value:"new",name:"最新"}]}]`, Category{Name: "精选", Filters: []CategoryFilter{{Key: "sort", Name: "排序", Options: []CategoryFilterOption{{Value: "new", Name: "最新"}}}}}},
			{"children", `children:[{id:"child",name:"子项"}]`, Category{Name: "精选", Children: []Category{{ID: "child", Name: "子项"}}}},
		} {
			t.Run(fmt.Sprintf("%d/%s", api, test.name), func(t *testing.T) {
				engine := hierarchyTestEngine(t, api, `let calls=0;module.exports={categories(){if(++calls>1)throw new Error("cache miss");return {items:[{id:"",name:"精选",`+test.fields+`}],includeAll:true}}};`)
				for index := 0; index < 2; index++ {
					options, err := engine.nativeCategoryOptions(t.Context(), "hierarchytest", false)
					if err != nil || !reflect.DeepEqual(options.Items, []Category{test.want}) || options.IncludeAll == nil || !*options.IncludeAll {
						t.Fatalf("request %d categories=%+v err=%v", index+1, options, err)
					}
				}
			})
		}
	}
}

const flexibleCatalogScript = `module.exports={
  categories(){return [{id:"static",name:"固定分类"}]},
  validCategory(id){return id==="static"||id.indexOf("author:")===0},
  catalogPage(page,category,filters){
    if(!Object.isFrozen(host.features)||host.features.join(",")!=="categoryTree,categoryGroup,categoryFilters,collectionEntry")throw new Error("features");
    if(arguments.length!==(filters?3:2))throw new Error("arity");
    if(category==="author:empty")return {items:[],hasMore:true,note:"请选择筛选条件",layout:"horizontal"};
    const suffix=filters?JSON.stringify(filters):category;
    return {items:[{id:host.dramaId(suffix+page),title:category+page,remark:"条目备注",kind:"video",layout:"horizontal",open:"play"},{id:host.dramaId("collection"),title:"作者合集",open:"collection",kind:"author",childCategory:"author:1",childLayout:"vertical"}],hasMore:page<3,note:"目录说明",layout:"avatar",categoryMeta:{id:category,name:"目录标题",remark:"目录备注",cover:"javascript:invalid",coverUrl:"//images.example.invalid/avatar.jpg"}};
  }
};`

func TestFlexibleCatalogIsolationAndMetadata(t *testing.T) {
	for _, api := range []int{1, 2} {
		t.Run(fmt.Sprint(api), func(t *testing.T) {
			engine := hierarchyTestEngine(t, api, flexibleCatalogScript)
			if _, err := engine.nativeCategories(t.Context(), "hierarchytest", false); err != nil {
				t.Fatal(err)
			}
			get := func(category string, filters map[string]string, page int) nativeCatalogResult {
				t.Helper()
				result, err := engine.nativeCatalog(t.Context(), nativeInput{Source: "hierarchytest", Category: category, Filters: filters, Page: page})
				if err != nil {
					t.Fatal(err)
				}
				return result
			}
			static := get("static", nil, 1)
			if static.Note != "目录说明" || static.Layout != "avatar" || static.Items[0].Remark != "条目备注" || static.Items[0].Open != "play" || static.Items[1].ChildCategory != "author:1" || static.CategoryMeta.Cover != "https://images.example.invalid/avatar.jpg" {
				t.Fatalf("metadata=%+v", static)
			}
			if len(engine.catalogs["hierarchytest"]) != 1 {
				t.Fatal("collection polluted base library")
			}
			initial := cloneLibraryDrama(engine.catalogs["hierarchytest"][0])
			get("", nil, 1)
			engine.mu.Lock()
			engine.catalogs["hierarchytest"] = append(engine.catalogs["hierarchytest"], LibraryDrama{ID: "hierarchytest:hidden", Title: "仅集合关键词", Open: "collection"})
			engine.mu.Unlock()
			searched, err := engine.nativeCatalog(t.Context(), nativeInput{Source: "hierarchytest", Query: "仅集合关键词"})
			if err != nil || len(searched.Items) != 0 || !searched.LocalSearch {
				t.Fatalf("collection local search=%+v err=%v", searched, err)
			}
			engine.mu.Lock()
			engine.catalogs["hierarchytest"] = engine.catalogs["hierarchytest"][:1]
			engine.mu.Unlock()
			filters := map[string]string{"sort": "new", "invalid key": "discard", "empty": ""}
			get("static", filters, 1)
			get("static", filters, 2)
			dynamic := get("author:1", nil, 1)
			if dynamic.Items[0].Title != "author:11" {
				t.Fatalf("dynamic=%+v", dynamic)
			}
			empty := get("author:empty", nil, 1)
			if empty.Note == "" || !empty.HasMore || empty.Warning != "" {
				t.Fatalf("note changed pagination=%+v", empty)
			}
			key := filteredNativeCatalogKey("hierarchytest", "static", normalizeCatalogFilters(filters))
			cached := engine.nativeCached(key)
			if cached.Page != 2 || len(cached.Items) != 3 || cached.Note == "" || cached.CategoryMeta == nil {
				t.Fatalf("filtered cache=%+v", cached)
			}
			if !sameLibraryDrama(initial, engine.catalogs["hierarchytest"][0]) || len(engine.catalogs["hierarchytest"]) != 1 || len(engine.catalogs) != 2 {
				t.Fatal("transient query entered persistent library")
			}
			engine.mu.Lock()
			snapshot := engine.takeCatalogSnapshotLocked()
			engine.mu.Unlock()
			shard := snapshot.shards["hierarchytest"]
			for cachedKey := range shard.Catalogs {
				if strings.Contains(cachedKey, "filters:") || strings.Contains(cachedKey, "author:") {
					t.Fatalf("transient snapshot=%s", cachedKey)
				}
			}
			if err := engine.saveCatalogSnapshot(snapshot); err != nil {
				t.Fatal(err)
			}
			body, err := os.ReadFile(nativeCatalogShardPath(engine.cacheDirectory, "hierarchytest"))
			if err != nil || strings.Contains(string(body), "|filters:") || strings.Contains(string(body), "hierarchytest|author:") {
				t.Fatalf("transient disk cache=%s err=%v", body, err)
			}
			cached.Items[0].Tags = append(cached.Items[0].Tags, "mutated")
			cached.CategoryMeta.Name = "mutated"
			if engine.nativeCached(key).CategoryMeta.Name == "mutated" {
				t.Fatal("transient cache aliases returned metadata")
			}
			engine.mu.Lock()
			entry := engine.transientCatalogs.entries[key].Value.(*transientCatalogEntry)
			entry.expiresAt = time.Now().Add(-time.Second)
			engine.mu.Unlock()
			if len(engine.nativeCached(key).Items) != 0 {
				t.Fatal("expired transient cache survived")
			}
		})
	}
}

func TestTransientCatalogLRUBoundsAndConcurrentAccess(t *testing.T) {
	engine := hierarchyTestEngine(t, 2, flexibleCatalogScript)
	engine.categoryOptions = map[string][]Category{"hierarchytest": {{ID: "static", Name: "固定分类"}}}
	var workers sync.WaitGroup
	for worker := 0; worker < 8; worker++ {
		workers.Go(func() {
			for index := 0; index < 20; index++ {
				key := fmt.Sprintf("hierarchytest|author:%d:%d", worker, index)
				result := nativeCatalogResult{Items: []LibraryDrama{{ID: key}}, Page: 1}
				if err := engine.saveCatalogCache(context.Background(), key, &result); err != nil {
					t.Error(err)
				}
				engine.nativeCached(key)
			}
		})
	}
	workers.Wait()
	engine.mu.Lock()
	entries, catalogs, dirty := len(engine.transientCatalogs.entries), len(engine.catalogs), len(engine.catalogDirty)
	engine.mu.Unlock()
	if entries != transientCatalogEntries || catalogs != 0 || dirty != 0 {
		t.Fatalf("LRU bound or isolation failed: entries=%d catalogs=%d dirty=%d", entries, catalogs, dirty)
	}
	if err := engine.clearCache(); err != nil {
		t.Fatal(err)
	}
	if engine.transientCatalogs != nil {
		t.Fatal("clearCache retained transient queries")
	}
	engine.categoryOptions = map[string][]Category{"hierarchytest": {{ID: "static", Name: "固定分类"}}}
	result := nativeCatalogResult{Items: []LibraryDrama{{ID: "private"}}, Page: 1}
	if err := engine.saveCatalogCache(t.Context(), "hierarchytest|author:private", &result); err != nil {
		t.Fatal(err)
	}
	if _, err := engine.deleteAllData(); err != nil {
		t.Fatal(err)
	}
	if engine.transientCatalogs != nil {
		t.Fatal("deleteAllData retained transient queries")
	}
}

func TestEntryPresentationNormalizationAndMerge(t *testing.T) {
	drama := NativeNormalize(Drama{ID: "hierarchytest:1", Title: "条目", Remark: "备注", Kind: "actor", Layout: "avatar", Open: "collection", ChildCategory: "author:1", ChildLayout: "horizontal"})
	merged := MergeNativeDrama(drama, LibraryDrama{ID: drama.ID})
	if !sameLibraryDrama(drama, merged) {
		t.Fatalf("presentation merge=%+v", merged)
	}
	invalid := NativeNormalize(Drama{Kind: "unknown", Layout: "auto", Open: "unknown", ChildCategory: "app:recommend", ChildLayout: "unknown"})
	if invalid.Kind != "" || invalid.Layout != "" || invalid.Open != "" || invalid.ChildCategory != "" || invalid.ChildLayout != "" {
		t.Fatalf("invalid presentation=%+v", invalid)
	}
}
func TestTransientCatalogEvictionOrderAndSourceLifecycle(t *testing.T) {
	engine := hierarchyTestEngine(t, 2, flexibleCatalogScript)
	engine.categoryOptions = map[string][]Category{"hierarchytest": {{ID: "static", Name: "固定分类"}}}
	save := func(index int) {
		t.Helper()
		result := nativeCatalogResult{Items: []LibraryDrama{{ID: fmt.Sprint(index)}}, Page: 1}
		if err := engine.saveCatalogCache(t.Context(), fmt.Sprintf("hierarchytest|author:%d", index), &result); err != nil {
			t.Fatal(err)
		}
	}
	for index := 0; index < transientCatalogEntries; index++ {
		save(index)
	}
	engine.nativeCached("hierarchytest|author:0")
	save(transientCatalogEntries)
	if len(engine.nativeCached("hierarchytest|author:0").Items) != 1 || len(engine.nativeCached("hierarchytest|author:1").Items) != 0 {
		t.Fatal("LRU did not preserve recent access")
	}
	engine.syncIncognito("all", false)
	save(99)
	engine.syncIncognito("off", true)
	if len(engine.nativeCached("hierarchytest|author:99").Items) != 0 {
		t.Fatal("incognito clear retained transient queries")
	}
	engine.categoryOptions = map[string][]Category{"hierarchytest": {{ID: "static", Name: "固定分类"}}}
	save(100)
	if _, err := engine.uninstallModule("hierarchytest"); err != nil {
		t.Fatal(err)
	}
	if len(engine.nativeCached("hierarchytest|author:100").Items) != 0 {
		t.Fatal("uninstall retained transient queries")
	}
}
func TestManyTagCategoriesRemainIndependent(t *testing.T) {
	engine := hierarchyTestEngine(t, 2, `module.exports={categories(){return Array.from({length:44},(_,index)=>({id:"tag:"+index,name:"标签"+index}))},validCategory(id){return /^tag:\d+$/.test(id)},catalogPage(page,id){return {items:[{id:host.dramaId(id),title:id}],hasMore:false}}};`)
	categories, err := engine.nativeCategories(t.Context(), "hierarchytest", false)
	if err != nil || len(categories) != 45 || categories[44].ID != "tag:43" {
		t.Fatalf("tags=%+v err=%v", categories, err)
	}
	result, err := engine.nativeCatalog(t.Context(), nativeInput{Source: "hierarchytest", Category: categories[44].ID})
	if err != nil || len(result.Items) != 1 || result.Items[0].Title != "tag:43" || engine.transientCatalogs != nil {
		t.Fatalf("tag catalog=%+v err=%v", result, err)
	}
}
func TestCategoriesDispatchRetainsIncludeAllOption(t *testing.T) {
	engine := hierarchyTestEngine(t, 2, `module.exports={categories(){return {items:[{id:"only",name:"唯一分类"}],includeAll:false}},validCategory(){return true},catalogPage(){return {items:[],note:"提示",hasMore:false}}};`)
	nativeState.Lock()
	previous := nativeState.engine
	nativeState.engine = engine
	nativeState.Unlock()
	t.Cleanup(func() { nativeState.Lock(); nativeState.engine = previous; nativeState.Unlock() })
	response, err := nativeDispatch(nativeInput{Action: "categories", Source: "hierarchytest"})
	if err != nil {
		t.Fatal(err)
	}
	result := response.(map[string]any)
	if result["includeAll"] != false || len(result["items"].([]Category)) != 1 {
		t.Fatalf("category bridge=%+v", result)
	}
}

func TestFilteredCatalogWarningsPreserveLegacyErrors(t *testing.T) {
	engine := hierarchyTestEngine(t, 2, `module.exports={categories(){return [{id:"static",name:"分类"}]},validCategory(){return true},catalogPage(page,id,filters){return {items:filters&&filters.partial?[{id:host.dramaId("item"),title:"条目"}]:[],hasMore:false,warning:"目录暂不可用"}}};`)
	result, err := engine.nativeCatalog(t.Context(), nativeInput{Source: "hierarchytest", Category: "static"})
	if err == nil || !strings.Contains(err.Error(), "目录暂不可用") {
		t.Fatalf("empty warning=%+v err=%v", result, err)
	}
	result, err = engine.nativeCatalog(t.Context(), nativeInput{Source: "hierarchytest", Category: "static", Filters: map[string]string{"partial": "yes"}})
	if err != nil || len(result.Items) != 1 || result.Warning == "" {
		t.Fatalf("partial warning=%+v err=%v", result, err)
	}
}
func TestTransientCatalogDropsResultsFromReplacedProvider(t *testing.T) {
	engine := hierarchyTestEngine(t, 2, flexibleCatalogScript)
	engine.categoryOptions = map[string][]Category{"hierarchytest": {{ID: "static", Name: "固定分类"}}}
	revision := engine.downloader.providerRevision("hierarchytest")
	ctx := context.WithValue(t.Context(), catalogProviderRevisionKey{}, revision)
	provider, _ := engine.downloader.provider("hierarchytest")
	Replace(provider.Descriptor(), func(Host) Provider { return provider })
	result := nativeCatalogResult{Items: []LibraryDrama{{ID: "hierarchytest:old"}}, Page: 1}
	if err := engine.saveCatalogCache(ctx, "hierarchytest|author:old", &result); err != nil {
		t.Fatal(err)
	}
	if engine.transientCatalogs != nil {
		t.Fatal("in-flight replaced provider result entered transient cache")
	}
}

func TestCatalogCategoryMetadataAlias(t *testing.T) {
	for _, api := range []int{1, 2} {
		for index, metadata := range []struct {
			name   string
			fields string
		}{
			{"alias", `category:{id:"static",name:"alias",group:"分组",layout:"avatar",coverUrl:"//images.example.invalid/cover.jpg",remark:"目录备注"}`},
			{"alias", `categoryMeta:null,category:{id:"static",name:"alias",group:"分组",layout:"avatar",coverUrl:"//images.example.invalid/cover.jpg",remark:"目录备注"}`},
			{"preferred", `categoryMeta:{id:"static",name:"preferred",group:"分组",layout:"avatar",coverUrl:"//images.example.invalid/cover.jpg",remark:"目录备注"},category:{name:"ignored"}`},
		} {
			t.Run(fmt.Sprintf("api%d/%s/%d", api, metadata.name, index), func(t *testing.T) {
				engine := hierarchyTestEngine(t, api, `module.exports={validCategory(){return true},catalogPage(){return {items:[{id:host.dramaId("one"),title:"条目"}],hasMore:false,`+metadata.fields+`}}};`)
				result, err := engine.nativeCatalog(t.Context(), nativeInput{Source: "hierarchytest", Category: "static"})
				if err != nil {
					t.Fatal(err)
				}
				meta := result.CategoryMeta
				if meta == nil || meta.ID != "static" || meta.Name != metadata.name || meta.Group != "分组" || meta.Layout != "avatar" || meta.Cover != "https://images.example.invalid/cover.jpg" || meta.Remark != "目录备注" {
					t.Fatalf("metadata=%+v", meta)
				}
			})
		}
	}
}

func TestColdStartStaticCatalogUsesPersistentCache(t *testing.T) {
	engine := hierarchyTestEngine(t, 2, flexibleCatalogScript)
	if engine.transientCatalogKeyLocked("hierarchytest|static") || !engine.transientCatalogKeyLocked("hierarchytest|static|filters:sort=new") {
		t.Fatal("unknown category tree changed static or filtered cache scope")
	}
	if _, err := engine.nativeCatalog(t.Context(), nativeInput{Source: "hierarchytest", Category: "static"}); err != nil {
		t.Fatal(err)
	}
	engine.mu.Lock()
	snapshot := engine.takeCatalogSnapshotLocked()
	engine.mu.Unlock()
	if engine.transientCatalogs != nil || len(engine.catalogs["hierarchytest|static"]) != 2 || len(snapshot.shards["hierarchytest"].Catalogs["hierarchytest|static"]) != 2 {
		t.Fatal("cold-start static category was not persisted")
	}
	if _, err := engine.nativeCategories(t.Context(), "hierarchytest", false); err != nil {
		t.Fatal(err)
	}
	if engine.transientCatalogKeyLocked("hierarchytest|static") || !engine.transientCatalogKeyLocked("hierarchytest|author:1") {
		t.Fatal("known static tree did not distinguish dynamic categories")
	}
}

func TestTransientCatalogPaginationPreservesMetadataAndPage(t *testing.T) {
	engine := hierarchyTestEngine(t, 2, flexibleCatalogScript)
	key := "hierarchytest|static|filters:sort=new"
	save := func(result nativeCatalogResult) nativeCatalogResult {
		t.Helper()
		if err := engine.saveCatalogCache(t.Context(), key, &result); err != nil {
			t.Fatal(err)
		}
		return engine.nativeCached(key)
	}
	save(nativeCatalogResult{Items: []LibraryDrama{{ID: "first"}}, Page: 1, HasMore: true, Layout: "avatar", CategoryMeta: &CatalogMeta{ID: "static", Name: "第一页"}})
	second := save(nativeCatalogResult{Items: []LibraryDrama{{ID: "second"}}, Page: 2, HasMore: true, Note: "第二页"})
	if second.Layout != "avatar" || second.CategoryMeta == nil || second.CategoryMeta.Name != "第一页" || second.Page != 2 || len(second.Items) != 2 || second.Note != "第二页" {
		t.Fatalf("second=%+v", second)
	}
	save(nativeCatalogResult{Items: []LibraryDrama{{ID: "third"}}, Page: 3, Layout: "horizontal", CategoryMeta: &CatalogMeta{Name: "更新"}})
	outOfOrder := save(nativeCatalogResult{Items: []LibraryDrama{{ID: "late"}}, Page: 2, HasMore: true})
	if outOfOrder.Page != 3 || outOfOrder.HasMore || outOfOrder.Layout != "horizontal" || outOfOrder.CategoryMeta.Name != "更新" {
		t.Fatalf("out-of-order=%+v", outOfOrder)
	}
	warning := save(nativeCatalogResult{Page: 2, Warning: "稍后重试"})
	if warning.Page != 3 || !warning.HasMore || warning.Fresh || warning.Layout != "horizontal" || warning.CategoryMeta.Name != "更新" {
		t.Fatalf("warning=%+v", warning)
	}
	retried := save(nativeCatalogResult{Items: []LibraryDrama{{ID: "fourth"}}, Page: 4})
	if retried.Page != 4 || !retried.Fresh || retried.Warning != "" || retried.HasMore || len(retried.Items) != 5 {
		t.Fatalf("retry=%+v", retried)
	}
	refreshed := save(nativeCatalogResult{Items: []LibraryDrama{{ID: "refresh"}}, Page: 1})
	if refreshed.Page != 1 || refreshed.Layout != "" || refreshed.CategoryMeta != nil || len(refreshed.Items) != 1 {
		t.Fatalf("refresh=%+v", refreshed)
	}
}

func TestRootCatalogPaginationKeepsCacheLayer(t *testing.T) {
	for _, collectionFirst := range []bool{false, true} {
		t.Run(fmt.Sprint(collectionFirst), func(t *testing.T) {
			engine := hierarchyTestEngine(t, 2, flexibleCatalogScript)
			const source = "hierarchytest"
			drama := LibraryDrama{ID: source + ":drama", Title: "普通关键词"}
			collection := LibraryDrama{ID: source + ":collection", Title: "集合关键词", Open: "collection", ChildCategory: "author:1"}
			first, second := drama, collection
			if collectionFirst {
				first, second = collection, drama
			}
			for index, item := range []LibraryDrama{first, second} {
				result := nativeCatalogResult{Items: []LibraryDrama{item}, Page: index + 1, HasMore: index == 0}
				if err := engine.saveCatalogCache(t.Context(), source, &result); err != nil {
					t.Fatal(err)
				}
			}
			cached := engine.nativeCached(source)
			if len(cached.Items) != 2 || cached.Items[0].ID != first.ID || cached.Items[1].ID != second.ID || cached.Page != 2 || cached.HasMore {
				t.Fatalf("root cache=%+v", cached)
			}
			searched, err := engine.nativeCatalog(t.Context(), nativeInput{Source: source, Query: "集合关键词"})
			if err != nil || len(searched.Items) != 0 {
				t.Fatalf("collection entered base search: %+v err=%v", searched, err)
			}
			refreshed := nativeCatalogResult{Items: []LibraryDrama{{ID: source + ":refresh", Title: "刷新"}}, Page: 1}
			if err := engine.saveCatalogCache(t.Context(), source, &refreshed); err != nil {
				t.Fatal(err)
			}
			cached = engine.nativeCached(source)
			if len(cached.Items) == 0 || cached.Items[0].ID != source+":refresh" {
				t.Fatalf("transient shadowed refresh: %+v", cached)
			}
			engine.mu.Lock()
			_, found := engine.transientCachedLocked(source)
			engine.mu.Unlock()
			if found || len(engine.catalogs[source]) == 0 {
				t.Fatal("ordinary refresh did not restore persistent cache")
			}
		})
	}
}

func TestExplicitTransientCatalogColdStartAndReadIsolation(t *testing.T) {
	engine := hierarchyTestEngine(t, 2, `module.exports={validCategory(){return true},catalogPage(){return {items:[{id:host.dramaId("ordinary"),title:"临时结果"}],hasMore:false}}};`)
	const source, category = "hierarchytest", "author:123"
	nativeState.Lock()
	previous := nativeState.engine
	nativeState.engine = engine
	nativeState.Unlock()
	t.Cleanup(func() { nativeState.Lock(); nativeState.engine = previous; nativeState.Unlock() })
	key := nativeCatalogKey(source, category)
	stale := nativeCatalogResult{Items: []LibraryDrama{{ID: source + ":stale", Title: "旧静态结果"}}, Page: 1}
	if err := engine.saveCatalogCache(t.Context(), key, &stale); err != nil {
		t.Fatal(err)
	}
	response, err := nativeDispatch(nativeInput{Action: "cached", Source: source, Category: category, Transient: true})
	if err != nil || len(response.(nativeCatalogResult).Items) != 0 {
		t.Fatalf("explicit transient read fell back to disk: %+v err=%v", response, err)
	}
	result, err := engine.nativeCatalog(t.Context(), nativeInput{Source: source, Category: category, Transient: true})
	if err != nil || len(result.Items) != 1 || result.Items[0].Title != "临时结果" {
		t.Fatalf("transient fetched stale static cache: %+v err=%v", result, err)
	}
	if engine.categoryOptions[source] != nil || len(engine.catalogs[source]) != 1 || engine.catalogs[source][0].ID != source+":stale" || engine.catalogs[key][0].ID != source+":stale" {
		t.Fatal("transient request changed persistent library")
	}
	response, err = nativeDispatch(nativeInput{Action: "cached", Source: source, Category: category, Transient: true})
	if err != nil || response.(nativeCatalogResult).Items[0].Title != "临时结果" {
		t.Fatalf("transient cached response=%+v err=%v", response, err)
	}
	engine.mu.Lock()
	snapshot := engine.takeCatalogSnapshotLocked()
	engine.mu.Unlock()
	if err := engine.saveCatalogSnapshot(snapshot); err != nil {
		t.Fatal(err)
	}
	body, err := os.ReadFile(nativeCatalogShardPath(engine.cacheDirectory, source))
	if err != nil || strings.Contains(string(body), "临时结果") {
		t.Fatalf("transient result persisted: %s err=%v", body, err)
	}
}

func TestExplicitTransientColdStartDoesNotCreateCatalogShards(t *testing.T) {
	engine := hierarchyTestEngine(t, 2, `module.exports={validCategory(){return true},catalogPage(){return {items:[{id:host.dramaId("ordinary"),title:"临时结果"}],hasMore:false}}};`)
	result, err := engine.nativeCatalog(t.Context(), nativeInput{Source: "hierarchytest", Category: "author:123", Transient: true})
	if err != nil || len(result.Items) != 1 {
		t.Fatalf("cold transient result=%+v err=%v", result, err)
	}
	engine.mu.Lock()
	_, found := engine.transientCachedLocked("hierarchytest|author:123")
	snapshot := engine.takeCatalogSnapshotLocked()
	engine.mu.Unlock()
	if !found || len(engine.catalogs) != 0 || len(engine.catalogStates) != 0 || len(engine.catalogDirty) != 0 || len(snapshot.shards) != 0 {
		t.Fatalf("transient request entered persistent state: catalogs=%+v states=%+v dirty=%+v shards=%+v", engine.catalogs, engine.catalogStates, engine.catalogDirty, snapshot.shards)
	}
	if err := engine.saveCatalogSnapshot(snapshot); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(nativeCatalogShardPath(engine.cacheDirectory, "hierarchytest")); !os.IsNotExist(err) {
		t.Fatalf("transient cold request created shard: %v", err)
	}
}

func TestStaticCatalogPaginationMetadataAndSnapshotIsolation(t *testing.T) {
	engine := hierarchyTestEngine(t, 2, flexibleCatalogScript)
	const source, key = "hierarchytest", "hierarchytest|static"
	engine.categoryOptions = map[string][]Category{source: {{ID: "static", Name: "固定分类"}}}
	save := func(result nativeCatalogResult) nativeCatalogResult {
		t.Helper()
		if err := engine.saveCatalogCache(t.Context(), key, &result); err != nil {
			t.Fatal(err)
		}
		return engine.nativeCached(key)
	}
	save(nativeCatalogResult{Items: []LibraryDrama{{ID: "first"}}, Page: 1, HasMore: true, Note: "首屏", Layout: "avatar", CategoryMeta: &CatalogMeta{Name: "首屏目录"}})
	second := save(nativeCatalogResult{Items: []LibraryDrama{{ID: "second"}}, Page: 2, HasMore: true, Note: "第二页"})
	if second.Layout != "avatar" || second.CategoryMeta.Name != "首屏目录" || second.Note != "第二页" {
		t.Fatalf("second=%+v", second)
	}
	save(nativeCatalogResult{Items: []LibraryDrama{{ID: "third"}}, Page: 3, Layout: "horizontal", CategoryMeta: &CatalogMeta{Name: "新目录"}})
	for _, result := range []nativeCatalogResult{
		{Page: 2, Layout: "vertical", CategoryMeta: &CatalogMeta{Name: "旧目录"}},
		{Page: 4, Warning: "重试", Layout: "vertical", CategoryMeta: &CatalogMeta{Name: "失败目录"}},
	} {
		cached := save(result)
		if cached.Layout != "horizontal" || cached.CategoryMeta.Name != "新目录" {
			t.Fatalf("metadata overwritten: %+v", cached)
		}
	}
	engine.mu.Lock()
	snapshot := engine.takeCatalogSnapshotLocked()
	state := engine.catalogStates[key]
	state.CategoryMeta.Name = "之后修改"
	engine.mu.Unlock()
	if snapshot.shards[source].States[key].CategoryMeta.Name != "新目录" {
		t.Fatal("snapshot aliases mutable metadata")
	}
	if err := engine.saveCatalogSnapshot(snapshot); err != nil {
		t.Fatal(err)
	}
	reloaded := &nativeEngine{downloader: engine.downloader, directory: engine.directory, cacheDirectory: engine.cacheDirectory, catalogs: map[string][]LibraryDrama{}, catalogStates: map[string]nativeCatalogState{}}
	reloaded.loadCatalogCache()
	cached := reloaded.nativeCached(key)
	if cached.Layout != "horizontal" || cached.CategoryMeta.Name != "新目录" || cached.Page != 3 {
		t.Fatalf("reloaded=%+v", cached)
	}
	refreshed := save(nativeCatalogResult{Items: []LibraryDrama{{ID: "refresh"}}, Page: 1})
	if refreshed.Layout != "" || refreshed.CategoryMeta != nil || refreshed.Note != "" {
		t.Fatalf("first-page refresh retained metadata: %+v", refreshed)
	}
}

func TestIncompleteEmptyCategoriesRetainIncludeAll(t *testing.T) {
	engine := hierarchyTestEngine(t, 2, `module.exports={categories(){return {items:[],incomplete:true,includeAll:false}}};`)
	nativeState.Lock()
	previous := nativeState.engine
	nativeState.engine = engine
	nativeState.Unlock()
	t.Cleanup(func() { nativeState.Lock(); nativeState.engine = previous; nativeState.Unlock() })
	response, err := nativeDispatch(nativeInput{Action: "categories", Source: "hierarchytest"})
	if err != nil {
		t.Fatal(err)
	}
	result := response.(map[string]any)
	if result["includeAll"] != false || len(result["items"].([]Category)) != 0 {
		t.Fatalf("empty incomplete categories=%+v", result)
	}
}

func TestExplicitAllCategoryMetadataAndMixedGroups(t *testing.T) {
	t.Run("explicit all", func(t *testing.T) {
		engine := hierarchyTestEngine(t, 2, `module.exports={categories(){return [{id:"static",name:"固定"},{id:"",name:"",layout:"horizontal",filters:[{key:"sort",name:"排序",options:[{value:"new",name:"最新"}]}],children:[{id:"child",name:"子项"}]}]}};`)
		categories, err := engine.nativeCategories(t.Context(), "hierarchytest", false)
		if err != nil || len(categories) != 2 || categories[0].ID != "" || categories[0].Name != "全部" || categories[0].Layout != "horizontal" || len(categories[0].Filters) != 1 || len(categories[0].Children) != 1 {
			t.Fatalf("explicit all=%+v err=%v", categories, err)
		}
	})
	t.Run("mixed groups", func(t *testing.T) {
		engine := hierarchyTestEngine(t, 2, `module.exports={categories(){return [{id:"a",name:"甲",group:"甲组"},{id:"b",name:"乙",group:"乙组"},{id:"plain",name:"未分组"}]}};`)
		categories, err := engine.nativeCategories(t.Context(), "hierarchytest", false)
		if err != nil || len(categories) != 4 || categories[0].ID != "" || categories[1].ID != "a" || categories[3].ID != "plain" {
			t.Fatalf("mixed groups=%+v err=%v", categories, err)
		}
	})
	container := false
	categories := normalizeCategoryChildren([]Category{
		{ID: "shared", Name: "无效容器", Selectable: &container, Children: []Category{{ID: "bad|id", Name: "无效后代"}}},
		{ID: "root", Name: "有效父级", Children: []Category{{ID: "shared", Name: "有效子项"}}},
	})
	if len(categories) != 1 || len(categories[0].Children) != 1 || categories[0].Children[0].ID != "shared" {
		t.Fatalf("empty container reserved valid descendant: %+v", categories)
	}
}
