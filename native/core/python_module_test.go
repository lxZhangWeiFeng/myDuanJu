//go:build !ios

package core

import (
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
	d := &Downloader{cfg: Config{dataDir: t.TempDir()}}
	engine := &nativeEngine{downloader: d, cacheDirectory: t.TempDir()}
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
