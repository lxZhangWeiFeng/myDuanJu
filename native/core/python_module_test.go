//go:build !ios

package core

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"testing/synctest"
	"time"
)

const testPythonSpider = `
import sys, re, json, urllib.parse
from base.spider import Spider as Base
import requests
H = 'https://api.example.com'
class Spider(Base):
    def getName(self):
        return '离线测试'
    def init(self, ext=''):
        self.s = requests.Session()
        self.s.headers.update({'User-Agent': 'Fixture', 'Accept-Encoding': 'gzip'})
        self.calls = 0
    def homeContent(self, filter=False):
        self.calls += 1
        return self.s.get(H + '/home').json()
    def categoryContent(self, tid, pg=1, filter=False, extend=None):
        return self.s.post(H + '/list', data={'tid': tid, 'page': pg, 'calls':self.calls}).json()
    def searchContent(self, key, quick=False, pg=1):
        if key == 'timeout':
            while True: pass
        return {'list': [{'vod_id':pg, 'vod_name':key}], 'pagecount':pg}
    def detailContent(self, ids):
        return {'list':[{'vod_id':ids[0], 'vod_name':'样片', 'vod_play_from':'线路A$$$线路B', 'vod_play_url':'上集$one#下集$two$$$正片$alt'}]}
    def playerContent(self, flag, id, vipFlags=None):
        return {'url':'https://cdn.example.com/' + id + '.mp4', 'parse':0, 'header':json.dumps({'User-Agent':flag})}
`

func TestPythonQueuedCallCancellation(t *testing.T) {
	d := &Downloader{}
	if err := d.python.acquire(t.Context()); err != nil {
		t.Fatal(err)
	}
	defer d.python.unlock()
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	result := make(chan error, 1)
	go func() {
		result <- d.callPython(ctx, nil, nil, "inspect", nil, nil)
	}()
	cancel()
	select {
	case err := <-result:
		if !errors.Is(err, context.Canceled) {
			t.Fatalf("取消排队请求时返回了 %v", err)
		}
	case <-time.After(time.Second):
		t.Fatal("请求已取消，仍在等待其他站源释放解释器")
	}
}

func TestPythonPlaybackPriority(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		vm := &pythonVM{}
		if err := vm.acquire(t.Context()); err != nil {
			t.Fatal(err)
		}
		order := make(chan bool, 2)
		for _, playback := range []bool{false, true} {
			go func() {
				if err := vm.acquireCall(t.Context(), playback); err != nil {
					t.Error(err)
					return
				}
				order <- playback
				vm.unlock()
			}()
			synctest.Wait()
		}
		vm.unlock()
		if !<-order || <-order {
			t.Fatal("播放解析未优先于已排队的普通请求")
		}
	})
}

func TestPythonPlaybackIdleAndEviction(t *testing.T) {
	for _, low := range []bool{false, true} {
		synctest.Test(t, func(t *testing.T) {
			d := &Downloader{}
			d.python.lowMemory.Store(low)
			vm := &d.python.pythonVM
			p := &jsProvider{module: &jsModule{pythonRuntime: &d.python}}
			vm.active.Store(p)
			if err := vm.acquire(t.Context()); err != nil {
				t.Fatal(err)
			}
			vm.scheduleIdleLocked()
			vm.unlock()
			e := &nativeEngine{downloader: d}
			choice := nativePlaybackChoice{created: time.Now(), media: []ProviderMedia{{python: &pythonPlayback{owner: p}}}}
			e.registerPlayback("first", choice, nil)
			e.registerPlayback("next", choice, nil)
			e.nativeReleasePlayback("first")
			e.nativeReleasePlayback("first")
			time.Sleep(31 * time.Second)
			if (vm.active.Load() == nil) != low || p.module.pythonPlaying.Load() != 1 {
				t.Fatal("播放中的回收策略或会话计数不正确")
			}
			for i := range 8 {
				e.registerPlayback(string(rune('a'+i)), nativePlaybackChoice{created: time.Now()}, nil)
			}
			if low {
				time.Sleep(31 * time.Second)
			} else {
				time.Sleep(3 * time.Minute)
			}
			if vm.active.Load() != nil || p.module.pythonPlaying.Load() != 0 {
				t.Fatal("被淘汰的播放会话仍占用解释器")
			}
		})
	}
}

func TestPythonOfflinePlayback(t *testing.T) {
	d := &Downloader{cfg: Config{dataDir: t.TempDir()}}
	code := []byte(testPythonSpider)
	manifest := pythonManifest("离线播放", code, true)
	id := manifest.ID
	raw, _ := json.Marshal(manifest)
	if err := d.writeModuleEntryLocked(id, pythonEntry, raw, code); err != nil {
		t.Fatal(err)
	}
	d.loadModules()
	e := &nativeEngine{downloader: d}
	defer e.uninstallModule(id)
	if nativeSourceAvailable(id) || slices.ContainsFunc(networkDescriptors(), func(s SourceDescriptor) bool { return s.ID == id }) {
		t.Fatal("缺少运行包的 Python 站源不应参与在线播放")
	}
	if !slices.ContainsFunc(e.sourceList(), func(s nativeSourceInfo) bool { return s.ID == id && s.OfflineOnly && !s.Available }) {
		t.Fatal("未标记仅离线可用的站源")
	}
	drama := LibraryDrama{ID: id + ":9", Source: id}
	chapter := Chapter{ID: id + ":9:0-0", Source: id}
	jobID := nativeDownloadID(drama.ID, 1)
	job := nativeDownloadJob{ID: jobID, Drama: drama, Chapter: chapter, Index: 1, State: "completed"}
	root := t.TempDir()
	writeDataFile(t, filepath.Join(root, jobID, "media.mp4"))
	e.downloads = &nativeDownloads{root: root, engine: e, jobs: map[string]*nativeDownloadRecord{jobID: {nativeDownloadJob: job, File: "media.mp4"}}}
	if jobs, err := e.downloads.snapshot(); err != nil || len(jobs) != 1 {
		t.Fatalf("本地下载不可见：%v %v", jobs, err)
	}
	in := nativeInput{Drama: drama, Chapter: chapter, Index: 1}
	for _, action := range []string{"localPlayback", "resolve", "preload"} {
		in.Action = action
		if err := nativeAuthorizeInput(in); err != nil {
			t.Fatal(err)
		}
	}
	if plan, err := e.nativePreload(t.Context(), in); err != nil || !plan.Local || d.python.gate != nil {
		t.Fatalf("本地播放启动了解释器或未读取文件：%v %v", plan, err)
	}
	if _, found, err := e.downloads.localChapterPlan(drama.ID, 1, id+":9:1-2"); err != nil || found {
		t.Fatal("线路合并后错误复用了不同分集的本地文件")
	}
	in.Force = true
	if nativeAuthorizeInput(in) == nil {
		t.Fatal("缺少运行包仍允许在线预加载")
	}
	in.Force = false
	in.Chapter.Source = "other"
	if nativeAuthorizeInput(in) == nil {
		t.Fatal("错误的分集来源未被拦截")
	}
	job.State = "queued"
	if nativeDownloadAvailable(job) {
		t.Fatal("未完成的下载不应视为可用")
	}
}

func TestPythonPackageChecks(t *testing.T) {
	engine := &nativeEngine{downloader: &Downloader{cfg: Config{dataDir: t.TempDir()}}, cacheDirectory: t.TempDir()}
	d := engine.downloader
	calls := 0
	d.client = &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
		calls++
		return testHTTPResponse(req, http.StatusOK, nil, "not python"), nil
	})}
	ctx := context.Background()
	status, err := engine.managePythonRuntime(ctx, "status")
	if err != nil || status["installed"] != false || calls != 0 {
		t.Fatalf("status %v %v", status, err)
	}
	file := filepath.Join(t.TempDir(), "fixture.py")
	if err := os.WriteFile(file, []byte(testPythonSpider), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := engine.preparePythonModule(ctx, file, ""); !errors.Is(err, errPythonMissing) || calls != 0 {
		t.Fatalf("unexpected fetch: %d %v", calls, err)
	}
	if _, err := engine.managePythonRuntime(ctx, "install"); err == nil || calls != 1 {
		t.Fatalf("bad archive accepted: %v", err)
	}
	if _, err := os.Stat(d.pythonPath()); !os.IsNotExist(err) {
		t.Fatal("invalid runtime committed")
	}
	if _, err := engine.preparePythonModule(ctx, file, "bad.zip"); err == nil {
		t.Fatal("non-Python extension accepted")
	}
	manifest := pythonManifest("离线测试", []byte(testPythonSpider), true)
	if !slices.Equal(manifest.Hosts, []string{"api.example.com", "cdn.example.com"}) || !*manifest.Adult {
		t.Fatalf("manifest %+v", manifest)
	}
	raw, _ := json.Marshal(manifest)
	packed, err := zipModuleFiles(raw, []byte(testPythonSpider))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := unpackModule(packed); err == nil {
		t.Fatal("Python accepted via JS zip")
	}
	if _, err := parseInstalledModule(raw, []byte("changed")); err == nil {
		t.Fatal("changed script accepted")
	}
	manifest.Hosts = append(manifest.Hosts, "other.example.com")
	modified, _ := json.Marshal(manifest)
	if _, err := parseInstalledModule(modified, []byte(testPythonSpider)); !errors.Is(err, errPythonScript) {
		t.Fatalf("接受了与脚本不符的域名清单：%v", err)
	}
	mod, err := parseInstalledModule(raw, []byte(testPythonSpider))
	if err != nil {
		t.Fatal(err)
	}
	p := mod.provider(d).(*jsProvider)
	for _, address := range []string{"https://other.example.com", "https://api.example.com:8080", "file:///data", "http://localhost"} {
		if result := p.pythonFetch(ctx, pythonRequest{Method: "GET", URL: address}); result["error"] == nil || calls != 1 {
			t.Fatalf("unexpected fetch for %q", address)
		}
	}
}

func TestPythonPlaybackRoutes(t *testing.T) {
	path := os.Getenv("GUO_PYTHON_TEST_ZIP")
	if path == "" {
		t.Skip("GUO_PYTHON_TEST_ZIP 未指定")
	}
	d := &Downloader{cfg: Config{dataDir: t.TempDir(), cacheDir: t.TempDir()}}
	archive, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(d.pythonPath(), archive, 0600); err != nil {
		t.Fatal(err)
	}
	e := &nativeEngine{downloader: d}
	code := []byte(testPythonSpider + `
    def detailContent(self, ids):
        self.ready = ids[0]
        return {'list':[{'vod_id':ids[0], 'vod_name':'样片', 'vod_play_from':'A$$$B', 'vod_play_url':'第1集$one#第2集$two$$$02$other#01$alt#花絮$extra'}]}
    def playerContent(self, flag, id, vipFlags=None):
        if self.ready != '9': raise ValueError('详情未恢复')
        if id == 'two': return {'parse':1}
        return {'url':'https://cdn.example.com/'+id+'.mp4', 'header':{'User-Agent':flag,'Referer':'https://video.example.com/watch','Origin':'https://player.example.com','Cookie':'sample=ok'}}
`)
	m := pythonManifest("多线路测试", code, true)
	raw, _ := json.Marshal(m)
	if err := d.writeModuleEntryLocked(m.ID, pythonEntry, raw, code); err != nil {
		t.Fatal(err)
	}
	d.loadModules()
	defer e.uninstallModule(m.ID)
	defer d.python.close()
	defer func() {
		if e.stream != nil {
			e.stream.server.Close()
		}
	}()
	ctx := t.Context()
	drama := LibraryDrama{ID: m.ID + ":9", Source: m.ID}
	detail, err := e.nativeDetail(ctx, drama)
	if err != nil {
		t.Fatal(err)
	}
	data, err := json.Marshal(detail)
	if err != nil {
		t.Fatal(err)
	}
	var result struct {
		Chapters []Chapter
		Drama    LibraryDrama
	}
	if err := json.Unmarshal(data, &result); err != nil {
		t.Fatal(err)
	}
	if len(result.Chapters) != 3 || result.Drama.Episodes != 3 || result.Chapters[2].Title != "花絮" || result.Chapters[0].Python == nil || !slices.Equal(result.Chapters[0].Python.Backups, []pythonRoute{{Flag: "B", Token: "alt"}}) {
		t.Fatalf("线路分组错误：%s", data)
	}
	in := nativeInput{Drama: drama, Chapter: result.Chapters[0], Index: 1}
	first, err := e.nativeResolve(ctx, in)
	if err != nil || first.RouteCount != 2 || first.RouteIndex != 0 {
		t.Fatalf("首条线路：%+v %v", first, err)
	}
	defer e.nativeReleasePlayback(first.Session)
	d.python.close()
	second, err := e.nativeNextPlayback(ctx, first.Session)
	if err != nil || second.RouteIndex != 1 {
		t.Fatalf("回收后切换线路：%+v %v", second, err)
	}
	defer e.nativeReleasePlayback(second.Session)
	media := e.playbacks[second.Session].media[0]
	if media.URL != "https://cdn.example.com/alt.mp4" || media.Credentials == nil {
		t.Fatalf("备用地址：%+v", media)
	}
	for _, address := range []string{media.URL, "https://other.example.com/sub.ts"} {
		req, _ := http.NewRequest("GET", address, nil)
		if err := media.Credentials.apply(req); err != nil {
			t.Fatal(err)
		}
		if req.Header.Get("Origin") != "https://player.example.com" || req.Referer() != "https://video.example.com/watch" || req.UserAgent() != "B" || (req.Header.Get("Cookie") == "sample=ok") != (address == media.URL) {
			t.Fatalf("请求头不符合预期：%v", req.Header)
		}
	}
	in.Index, in.Chapter = 2, result.Chapters[1]
	d.client = &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
		if req.Context().Value(proxySourceKey{}) != m.ID || req.Header.Get("Origin") != "https://player.example.com" {
			t.Error("预加载未使用站源网络配置或指定的 Origin")
		}
		return testHTTPResponse(req, 200, map[string]string{"Content-Type": "video/mp4"}, "clip"), nil
	})}
	next, err := e.nativePreload(ctx, in)
	if next.PrefetchedBytes != 4 {
		t.Errorf("下一集预取失败：%v", err)
	}
	if err != nil || next.RouteIndex != 1 || e.playbacks[next.Session].media[0].URL != "https://cdn.example.com/other.mp4" {
		t.Fatalf("无效主线路未切换：%+v %v", next, err)
	}
	e.nativeReleasePlayback(next.Session)
}

func TestPythonDoesNotClaimJSDynamicHosts(t *testing.T) {
	d := &Downloader{cfg: Config{dataDir: t.TempDir()}}
	engine := &nativeEngine{downloader: d}
	js := []byte(`{"id":"z_demo","name":"JS","runtime":"js","api":2,"adult":false,"dynamicHosts":{"mode":"script","max":2}}`)
	code := []byte(`module.exports={categories(){return [{id:"a",name:host.setDynamicHosts(["api.example.com"]).join(",")}];}};`)
	if err := d.writeModuleLocked("z_demo", js, code); err != nil {
		t.Fatal(err)
	}
	writeDataFile(t, d.pythonPath())
	if err := os.Truncate(d.pythonPath(), pythonBytes); err != nil {
		t.Fatal(err)
	}
	d.loadModules()
	defer engine.uninstallModule("z_demo")
	if d.python.checked {
		t.Fatal("只有 JS 站源时不应探测 Python 运行包")
	}
	checkJS := func(restored bool) {
		t.Helper()
		provider, ok := d.provider("z_demo")
		if !ok {
			t.Fatal("JS 站源未注册")
		}
		if restored && !provider.(*jsProvider).module.allowsDynamicHost("api.example.com") {
			t.Fatal("未恢复 JS 动态域名")
		}
		items, err := provider.Categories(t.Context(), false)
		if err != nil || len(items) != 1 || items[0].Name != "api.example.com" {
			t.Fatalf("JS 动态域名不可用：%v %v", items, err)
		}
	}
	checkJS(false)
	script := []byte(testPythonSpider)
	manifest := pythonManifest("离线测试", script, true)
	manifest.Aliases = []string{"z_demo"}
	*manifest.Adult = false
	raw, _ := json.Marshal(manifest)
	if err := d.writeModuleEntryLocked(manifest.ID, pythonEntry, raw, script); err != nil {
		t.Fatal(err)
	}
	defer engine.uninstallModule(manifest.ID)
	d.loadModules()
	checkJS(true)
	p, ok := d.provider(manifest.ID)
	if !ok || !nativeSourceAvailable(manifest.ID) || !p.Descriptor().Adult || len(p.Descriptor().Aliases) != 0 || d.python.runtime != nil {
		t.Fatal("Python 清单未按受限配置延迟加载")
	}
	if _, err := p.Categories(t.Context(), false); err == nil || d.python.ready.Load() {
		t.Fatal("执行前未校验同大小的损坏运行包")
	}
	if _, err := engine.managePythonRuntime(t.Context(), "remove"); err != nil {
		t.Fatal(err)
	}
	checkJS(true)
	d.loadModules()
	checkJS(true)
}

func TestPythonScriptLoadedOnDemand(t *testing.T) {
	d := &Downloader{cfg: Config{dataDir: t.TempDir()}}
	engine := &nativeEngine{downloader: d}
	manifest := pythonManifest("延迟加载", []byte(testPythonSpider), true)
	raw, _ := json.Marshal(manifest)
	if err := d.writeModuleEntryLocked(manifest.ID, pythonEntry, raw, []byte("changed")); err != nil {
		t.Fatal(err)
	}
	d.loadModules()
	defer engine.uninstallModule(manifest.ID)
	items, err := engine.modules()
	if err != nil || len(items) != 1 || items[0].Name != manifest.Name || items[0].Error != errPythonMissing.Error() {
		t.Fatalf("站源列表不应读取脚本：%v %v", items, err)
	}
	p, ok := d.provider(manifest.ID)
	if !ok {
		t.Fatal("未按清单注册站源")
	}
	d.python.ready.Store(true)
	if _, err := p.Categories(t.Context(), false); !errors.Is(err, errModuleLoad) || nativeSourceAvailable(manifest.ID) {
		t.Fatalf("未在启动解释器前禁用损坏的站源：%v", err)
	}
}

func TestPythonClearDuringDownload(t *testing.T) {
	engine := testDataEngine(t, t.TempDir(), t.TempDir(), t.TempDir())
	d := &Downloader{cfg: Config{dataDir: engine.directory}}
	engine.downloader = d
	started := make(chan context.Context, 1)
	resume := make(chan struct{})
	d.client = &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
		started <- req.Context()
		<-resume
		return testHTTPResponse(req, http.StatusOK, nil, "late"), nil
	})}
	install := func() error {
		_, err := engine.managePythonRuntime(t.Context(), "install")
		return err
	}
	done := make(chan error, 2)
	go func() { done <- install() }()
	request := <-started
	go func() { done <- install() }()
	cleared := make(chan error, 1)
	go func() {
		_, err := engine.deleteAllData()
		cleared <- err
	}()
	select {
	case err := <-cleared:
		if err != nil || request.Err() == nil {
			t.Errorf("清空数据未取消下载：%v %v", err, request.Err())
		}
	case <-time.After(3 * time.Second):
		t.Error("清空数据一直在等待下载")
	}
	close(resume)
	for range 2 {
		if err := <-done; !errors.Is(err, context.Canceled) {
			t.Fatalf("旧安装请求未取消：%v", err)
		}
	}
	if _, err := os.Stat(d.pythonPath()); !os.IsNotExist(err) || d.python.ready.Load() || len(started) != 0 {
		t.Fatal("清空后重启了下载或恢复了运行环境")
	}
}

func TestPythonSpiderLifecycle(t *testing.T) {
	path := os.Getenv("GUO_PYTHON_TEST_ZIP")
	if path == "" {
		t.Skip("GUO_PYTHON_TEST_ZIP 未指定")
	}
	archive, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	d := &Downloader{cfg: Config{dataDir: t.TempDir(), cacheDir: t.TempDir()}}
	engine := &nativeEngine{downloader: d, cacheDirectory: d.cfg.cacheDir}
	ctx, cancel := context.WithTimeout(context.Background(), 150*time.Second)
	defer cancel()
	defer d.python.close()
	downloads, requests := 0, 0
	d.client = &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
		if req.URL.String() == pythonURL {
			downloads++
			return testHTTPResponse(req, 200, nil, string(archive)), nil
		}
		requests++
		if !requiresPublicNetworkOnly(req.Context()) || req.Header.Get("User-Agent") != "Fixture" || req.Header.Get("Accept-Encoding") != "" {
			t.Errorf("invalid network request: %v", req)
		}
		switch req.URL.String() {
		case "https://api.example.com/home":
			return testHTTPResponse(req, 200, nil, `{"class":[{"type_id":7,"type_name":"分类"}]}`), nil
		case "https://api.example.com/list":
			if req.Method != "POST" || req.Body == nil {
				t.Fatal("missing form data")
			}
			data, _ := io.ReadAll(req.Body)
			if string(data) != "tid=7&page=2&calls=1" {
				t.Errorf("bad form or session not reused: %s", data)
			}
			return testHTTPResponse(req, 200, nil, `{"list":[{"vod_id":9,"vod_name":"样片"}],"pagecount":3}`), nil
		}
		return nil, errors.New("unexpected network request")
	})}
	for range 2 {
		if _, err := engine.managePythonRuntime(ctx, "install"); err != nil {
			t.Fatal(err)
		}
	}
	if downloads != 1 {
		t.Fatalf("downloaded %d times", downloads)
	}
	file := filepath.Join(t.TempDir(), "sample.py")
	prepare := func(code string) nativeModuleInfo {
		t.Helper()
		if err := os.WriteFile(file, []byte(code), 0600); err != nil {
			t.Fatal(err)
		}
		info, err := engine.preparePythonModule(ctx, file, "")
		if err != nil {
			t.Fatal(err)
		}
		if d.python.runtime != nil || d.python.archive != nil || d.python.program != nil || d.python.session != nil {
			t.Fatal("预览结束后仍保留解释器")
		}
		return info
	}
	preview := prepare("raise Exception('must not run during preview')\n" + testPythonSpider)
	if preview.Name != "离线测试" || !slices.Equal(preview.Capabilities, []string{"search"}) || requests != 0 {
		t.Fatalf("bad preview %+v", preview)
	}
	stub := prepare(testPythonSpider + `
    def searchContent(self, key, quick=False, pg=1):
        """暂不提供搜索"""
        return {"list": []}
`)
	if len(stub.Capabilities) != 0 || requests != 0 {
		t.Fatalf("占位搜索接口不应声明搜索能力：%+v", stub)
	}
	if err := engine.discardModulePackages([]string{preview.Token, stub.Token}); err != nil {
		t.Fatal(err)
	}
	prepared := prepare("\ufeff" + strings.ReplaceAll(testPythonSpider, "\n", "\r\n"))
	id := prepared.ID
	defer engine.uninstallModule(id)
	if _, err := engine.installModule(prepared.Token); err != nil {
		t.Fatal(err)
	}
	if requests != 0 {
		t.Fatal("script executed at install")
	}
	update := prepare(testPythonSpider)
	if update.ID != id || !update.Installed || update.Previous != prepared.Version {
		t.Fatalf("bad update %+v", update)
	}
	if _, err := engine.installModule(update.Token); err != nil {
		t.Fatal(err)
	}
	p, ok := d.provider(id)
	if !ok {
		t.Fatal("not registered")
	}
	categories, err := p.Categories(ctx, false)
	if err != nil || len(categories) != 1 || categories[0].ID != "7" {
		t.Fatalf("categories %v %v", categories, err)
	}
	items, more, err := p.CatalogPage(ctx, 2, "")
	if err != nil || !more || len(items) != 1 || items[0].ID != id+":9" {
		t.Fatalf("page %v %v %v", items, more, err)
	}
	searcher, ok := providerAs[Searcher](p)
	if !ok {
		t.Fatal("search missing")
	}
	items, more, err = searcher.Search(ctx, 1, "离线")
	if err != nil || more || len(items) != 1 || items[0].Title != "离线" {
		t.Fatalf("search %v %v", items, err)
	}
	_, chapters, err := p.Detail(ctx, "9")
	if err != nil || len(chapters) != 3 {
		t.Fatalf("detail %v %v", chapters, err)
	}
	media, err := p.ResolveMedia(ctx, Task{Chapter: chapters[2]})
	if err != nil || media.URL != "https://cdn.example.com/alt.mp4" || media.Credentials == nil || media.Credentials.UserAgent != "线路B" {
		t.Fatalf("resolve %+v %v", media, err)
	}
	deadline, abort := context.WithTimeout(ctx, 150*time.Millisecond)
	defer abort()
	if _, _, err := searcher.Search(deadline, 1, "timeout"); !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("timeout: %v", err)
	}
	if _, err := engine.managePythonRuntime(ctx, "remove"); err != nil {
		t.Fatal(err)
	}
	if nativeSourceAvailable(id) {
		t.Fatal("still available")
	}
	if _, err := p.Categories(ctx, false); !errors.Is(err, errPythonMissing) {
		t.Fatalf("missing runtime %v", err)
	}
	if list, err := engine.modules(); err != nil || len(list) != 1 || list[0].Error == "" {
		t.Fatalf("module lost %v %v", list, err)
	}
	if _, err := engine.managePythonRuntime(ctx, "install"); err != nil || !nativeSourceAvailable(id) || downloads != 2 {
		t.Fatalf("restore: %v", err)
	}
	loadedModules.Lock()
	d.reloadModuleLocked(id)
	loadedModules.Unlock()
	p, ok = d.provider(id)
	if !ok {
		t.Fatal("not reloaded")
	}
	if _, err := p.Categories(ctx, false); err != nil {
		t.Fatal(err)
	}
	vm := &d.python.pythonVM
	if err := vm.acquire(ctx); err != nil {
		t.Fatal(err)
	}
	stopped := vm.session.done
	vm.releaseOtherSource(id)
	if vm.active.Load() != p {
		t.Error("浏览同一站源时不应释放会话")
	}
	switched := make(chan struct{})
	go func() {
		vm.releaseOtherSource("jsexample")
		close(switched)
	}()
	select {
	case <-switched:
	case <-time.After(time.Second):
		t.Error("切换 JS 站源不应等待解释器")
	}
	select {
	case <-stopped:
		t.Error("运行中的会话被提前关闭")
	default:
	}
	vm.unlock()
	select {
	case <-stopped:
	case <-time.After(3 * time.Second):
		t.Fatal("离开 Python 站源后会话未释放")
	}
	if err := vm.acquire(ctx); err != nil {
		t.Fatal(err)
	}
	if vm.runtime != nil || vm.archive != nil || vm.program != nil || vm.session != nil {
		t.Error("切回 JS 站源后仍保留解释器")
	}
	vm.unlock()
	if _, err := engine.uninstallModule(id); err != nil || nativeSourceAvailable(id) {
		t.Fatalf("uninstall: %v", err)
	}
}

func TestPythonBusinessErrorKeepsSessionWarm(t *testing.T) {
	inputReader, inputWriter := io.Pipe()
	outputReader, outputWriter := io.Pipe()
	session := &pythonSession{input: inputWriter, output: outputReader, lines: bufio.NewScanner(outputReader)}
	go func() { _, _ = io.Copy(io.Discard, inputReader) }()
	go func() {
		_, _ = io.WriteString(outputWriter, `{"error":"expected business error"}`+"\n"+`{"result":{"ok":true}}`+"\n")
		_ = outputWriter.Close()
	}()
	defer inputReader.Close()
	defer inputWriter.Close()
	defer outputReader.Close()
	defer outputWriter.Close()

	var result map[string]bool
	businessErr := session.exchange(context.Background(), nil, map[string]any{"method": "first"}, &result)
	var typed *pythonBusinessError
	if !errors.As(businessErr, &typed) || pythonSessionShouldStop(context.Background(), true, businessErr) {
		t.Fatalf("业务错误不应销毁健康会话：%v", businessErr)
	}
	if err := session.exchange(context.Background(), nil, map[string]any{"method": "second"}, &result); err != nil || !result["ok"] {
		t.Fatalf("业务错误后会话无法继续处理请求：%v %+v", err, result)
	}
	canceledContext, cancel := context.WithCancel(context.Background())
	cancel()
	if !pythonSessionShouldStop(context.Background(), true, errors.New("protocol error")) ||
		!pythonSessionShouldStop(canceledContext, true, businessErr) {
		t.Fatal("协议错误或上下文取消未要求销毁会话")
	}
}

func TestPythonFatalErrorsInvalidateSession(t *testing.T) {
	for _, response := range []string{
		`{"error":"MemoryError: out of memory"}`,
		`{"error":"SystemError: stuck state"}`,
		`{"error":"RecursionError: maximum depth"}`,
		`{"error":"MemoryFailure: subclass", "fatal":true}`,
	} {
		inputReader, inputWriter := io.Pipe()
		go func() { _, _ = io.Copy(io.Discard, inputReader) }()
		session := &pythonSession{input: inputWriter, lines: bufio.NewScanner(strings.NewReader(response))}
		var result any
		err := session.exchange(t.Context(), nil, map[string]any{"method": "test"}, &result)
		inputWriter.Close()
		inputReader.Close()
		if err == nil || !pythonSessionShouldStop(t.Context(), true, err) {
			t.Fatalf("致命错误未使会话失效：%s -> %v", response, err)
		}
	}
}

func TestPythonRuntimeFingerprintCache(t *testing.T) {
	path := filepath.Join(t.TempDir(), "python-runtime.zip")
	if err := os.WriteFile(path, []byte("verified archive"), 0o600); err != nil {
		t.Fatal(err)
	}
	stamp := time.Unix(1_770_000_000, 0)
	if err := os.Chtimes(path, stamp, stamp); err != nil {
		t.Fatal(err)
	}
	file, err := os.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	info, err := file.Stat()
	if err != nil {
		t.Fatal(err)
	}
	fingerprint := pythonFileFingerprint{path: filepath.Clean(path), size: info.Size(), modTime: info.ModTime(), info: info}
	runtime := &pythonRuntime{verifiedFingerprint: &fingerprint}
	if err := runtime.verifyOpenedFile(file, path, info); err != nil {
		t.Fatalf("匹配已验证指纹时重复计算了摘要：%v", err)
	}
	defer file.Close()
	replacement := path + ".new"
	if err := os.WriteFile(replacement, []byte("modified archive"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(replacement, stamp, stamp); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(replacement, path); err != nil {
		t.Fatal(err)
	}
	changed, err := os.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer changed.Close()
	changedInfo, err := changed.Stat()
	if err != nil {
		t.Fatal(err)
	}
	if info.Size() != changedInfo.Size() || !info.ModTime().Equal(changedInfo.ModTime()) || os.SameFile(info, changedInfo) {
		t.Fatal("替换文件未保持相同大小和修改时间或文件标识未变化")
	}
	if err := runtime.verifyOpenedFile(changed, path, changedInfo); err == nil {
		t.Fatal("文件指纹变化后未重新执行 SHA-256 校验")
	}
	runtime.clearVerifiedFingerprint()
	if runtime.verifiedFingerprint != nil {
		t.Fatal("清除 Python 文件指纹失败")
	}
}
