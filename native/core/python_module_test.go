//go:build !ios

package core

import (
	"bufio"
	"bytes"
	"compress/gzip"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/url"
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
			vm.scheduleIdleLocked(low)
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
	attempts := 1 + len(releaseMirrorPrefixes)
	if _, err := engine.managePythonRuntime(ctx, "install"); err == nil || calls != attempts {
		t.Fatalf("invalid archives: %d attempts, %v", calls, err)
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
		if result := p.pythonFetch(ctx, pythonRequest{Method: "GET", URL: address}); result["error"] == nil || calls != attempts {
			t.Fatalf("unexpected fetch for %q", address)
		}
	}
}

func TestPythonPublicEndpoints(t *testing.T) {
	allowed := []string{
		"https://api.example.com", "http://API.example.com:80/list", "https://api.example.com:443",
		"https://video.example.com:35620/", "http://8.8.8.8", "http://1.1.1.1:8080/query",
		"https://[2606:4700:4700::1111]:8443/clip", "https://[2001:4860:4860::8888]",
	}
	blocked := []string{
		"file:///tmp/clip", "http://localhost", "http://home.local", "http://user@api.example.com/",
		"http://127.0.0.1:80", "https://192.168.1.1", "http://10.0.0.1", "https://172.20.1.1:8080",
		"http://169.254.10.1", "http://100.64.0.1", "http://0.0.0.1", "http://224.0.0.1", "http://240.1.1.1",
		"http://203.0.113.1", "http://192.0.2.1", "http://192.88.99.1", "http://198.18.0.1", "http://127.1",
		"http://[::1]", "http://[::ffff:192.168.1.1]", "http://[fd00::1]", "https://[fe80::1]", "http://[ff02::1]",
		"https://[2001:db8::1]", "http://[3fff::1]", "https://[2606:4700::1%25eth0]", "http://[::]",
		"http://api.example.com:", "https://api.example.com:0", "http://api.example.com:65536", "https://[api.example.com]",
	}
	code := []byte(strings.Join(append(slices.Clone(allowed), blocked...), "\n"))
	m := pythonManifest("端点测试", code, false)
	expected := []string{"api.example.com", "video.example.com:35620", "8.8.8.8", "1.1.1.1:8080", "[2606:4700:4700::1111]:8443", "2001:4860:4860::8888"}
	if !slices.Equal(m.Hosts, expected) || verifyPythonScript(m, code) != nil {
		t.Fatalf("静态端点不正确：%v", m.Hosts)
	}
	changed := m
	changed.Hosts = slices.Clone(m.Hosts)
	changed.Hosts[1] = "video.example.com"
	if !errors.Is(verifyPythonScript(changed, code), errPythonScript) {
		t.Fatal("未拦截端口篡改")
	}
	if got := extractDiscoveredHosts(code, "text/plain", false); !slices.Equal(got, []string{"api.example.com"}) {
		t.Fatalf("JS 发现范围改变：%v", got)
	}
	proxyURL, _ := url.Parse("http://proxy.example.com:8080")
	proxy := wrapPublicSafeProxy(http.ProxyURL(proxyURL))
	jsReq, _ := http.NewRequestWithContext(withPublicNetworkOnly(t.Context()), "GET", allowed[5], nil)
	if _, err := proxy(jsReq); err == nil {
		t.Fatal("普通公网限制请求不应通过代理访问 IP")
	}
	calls := 0
	var redirect string
	d := &Downloader{client: &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		calls++
		if !requiresPublicNetworkOnly(r.Context()) {
			t.Error("请求或重定向缺少公网限制")
		}
		if _, err := proxy(r); err != nil {
			t.Errorf("已声明公网端点经代理被拒：%v", err)
		}
		if r.URL.Path == "/start" {
			return testHTTPResponse(r, 302, map[string]string{"Location": redirect}, ""), nil
		}
		if r.Header.Get("Cookie") != "" || r.Header.Get("Authorization") != "" {
			t.Error("跨站转发了敏感请求头")
		}
		return testHTTPResponse(r, 200, nil, "ok"), nil
	})}}
	p := (&jsModule{manifest: m}).provider(d).(*jsProvider)
	for _, address := range allowed {
		if r := p.pythonFetch(t.Context(), pythonRequest{URL: address, Method: "GET"}); r["text"] != "ok" {
			t.Errorf("已声明目标被拒：%s %v", address, r)
		}
		drama := Drama{Cover: address}
		validateSpiderCover(&drama)
		if drama.Cover != address {
			t.Errorf("公网封面被拒：%s", address)
		}
	}
	for _, address := range blocked {
		drama := Drama{Cover: address}
		validateSpiderCover(&drama)
		if drama.Cover != nil {
			t.Errorf("放行无效封面：%s", address)
		}
	}
	denied := append(blocked, "https://api.example.com:8080", "https://sub.api.example.com", "http://video.example.com", "https://8.8.8.8:8000", "http://1.1.1.1", "http://[2606:4700:4700::1111]")
	start := pythonRequest{URL: "https://api.example.com/start", Method: "GET", Redirects: true, Headers: map[string]string{"Authorization": "fixture", "Cookie": "a=b"}}
	for _, address := range denied {
		before := calls
		if r := p.pythonFetch(t.Context(), pythonRequest{URL: address, Method: "GET"}); r["error"] == nil || calls != before {
			t.Errorf("放行未声明目标：%s", address)
		}
		redirect = address
		if r := p.pythonFetch(t.Context(), start); r["error"] == nil || calls != before+1 {
			t.Errorf("放行非法跳转：%s %v", address, r)
		}
	}
	redirect = allowed[5]
	if r := p.pythonFetch(t.Context(), start); r["text"] != "ok" || r["url"] != redirect {
		t.Fatalf("声明内跳转失败：%v", r)
	}
	start.Redirects = false
	if r := p.pythonFetch(t.Context(), start); r["status"] != 302 {
		t.Fatalf("未关闭重定向：%v", r)
	}
	for _, req := range []pythonRequest{{URL: allowed[0], Method: "POST", BodyBase64: "!"}, {URL: allowed[0], Method: "CONNECT"}} {
		before := calls
		if r := p.pythonFetch(t.Context(), req); r["error"] == nil || calls != before {
			t.Error("放行不支持的请求体或请求方法")
		}
	}
}

func TestPythonHostLimits(t *testing.T) {
	data := make([]byte, pythonHostBytes+1)
	var buf bytes.Buffer
	w := gzip.NewWriter(&buf)
	if _, err := w.Write(data); err != nil {
		t.Fatal(err)
	}
	if err := w.Close(); err != nil {
		t.Fatal(err)
	}
	for _, op := range []pythonHostOp{
		{Op: "crc32", Data: data}, {Op: "aes", Data: data[:pythonHostBytes], Key: make([]byte, 16)},
		{Op: "decompress", WBits: 47, Data: buf.Bytes()},
	} {
		if reply := op.run(); reply.Error != errPythonHostSize.Error() || reply.Data != nil {
			t.Fatal("未限制宿主输入或解压输出")
		}
	}
	for _, op := range []pythonHostOp{
		{Op: "decompress", WBits: 24}, {Op: "compress", WBits: 47}, {Op: "unknown"},
		{Op: "aes", Key: make([]byte, 16), Mode: 2}, {Op: "aes", Key: make([]byte, 16), Mode: 1, Data: []byte{0}},
	} {
		if reply := op.run(); reply.Error == "" {
			t.Errorf("未拒绝无效宿主参数：%s", op.Op)
		}
	}
	op := `{"hostOp":{"op":"crc32","data":""}}` + "\n"
	fetch := `{"fetch":{"method":"GET","url":"https://api.example.com"}}` + "\n"
	calls := 0
	d := &Downloader{client: &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		calls++
		return testHTTPResponse(r, 200, nil, "ok"), nil
	})}}
	p := (&jsModule{manifest: pythonManifest("限额", []byte(testPythonSpider), false)}).provider(d).(*jsProvider)
	exchange := func(lines string) error {
		input, output := io.Pipe()
		defer input.Close()
		defer output.Close()
		go func() { _, _ = io.Copy(io.Discard, input) }()
		s := &pythonSession{input: output, lines: bufio.NewScanner(strings.NewReader(lines + `{"result":true}`))}
		var ok bool
		return s.exchange(t.Context(), p, nil, &ok)
	}
	if err := exchange(strings.Repeat(op, pythonHostOpLimit) + strings.Repeat(fetch, 32)); err != nil || calls != 32 {
		t.Fatalf("宿主 RPC 与网络限额未隔离：%d %v", calls, err)
	}
	if err := exchange(strings.Repeat(op, pythonHostOpLimit+1)); err == nil || !strings.Contains(err.Error(), "宿主运算次数") {
		t.Fatalf("运算次数未受限：%v", err)
	}
	if err := exchange(strings.Repeat(fetch, 33)); err == nil || calls != 64 {
		t.Fatalf("网络次数未受限：%d %v", calls, err)
	}
}

func pythonTestEngine(t *testing.T) *nativeEngine {
	t.Helper()
	path := os.Getenv("GUO_PYTHON_TEST_ZIP")
	if path == "" {
		t.Skip("GUO_PYTHON_TEST_ZIP 未指定")
	}
	archive, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	d := &Downloader{cfg: Config{dataDir: t.TempDir(), cacheDir: t.TempDir()}}
	if err := os.WriteFile(d.pythonPath(), archive, 0600); err != nil {
		t.Fatal(err)
	}
	d.client = &http.Client{Transport: roundTripFunc(func(*http.Request) (*http.Response, error) {
		return nil, errors.New("不应访问网络")
	})}
	t.Cleanup(d.python.close)
	return &nativeEngine{downloader: d, cacheDirectory: d.cfg.cacheDir}
}

func pythonTestProvider(t *testing.T, d *Downloader, script string) *jsProvider {
	t.Helper()
	code := []byte(script)
	m := pythonManifest(t.Name(), code, false)
	raw, err := json.Marshal(m)
	if err != nil {
		t.Fatal(err)
	}
	if err := d.writeModuleEntryLocked(m.ID, pythonEntry, raw, code); err != nil {
		t.Fatal(err)
	}
	mod, err := readModule(filepath.Join(d.moduleRoot(), m.ID))
	if err != nil {
		t.Fatal(err)
	}
	return mod.provider(d).(*jsProvider)
}

func TestPythonRuntimeCompatibility(t *testing.T) {
	d := pythonTestEngine(t).downloader
	t.Run("加载失败重试", func(t *testing.T) {
		for _, tc := range []struct {
			code, reason string
			fatal        bool
		}{
			{"raise ImportError('加载错误')", "ImportError: 加载错误", true},
			{testPythonSpider + "\n    def init(self, ext): raise RuntimeError('初始化错误')", "RuntimeError: 初始化错误", true},
			{testPythonSpider + "\n    def homeContent(self, flag): raise ValueError('首次请求失败')", "ValueError: 首次请求失败", false},
		} {
			p := pythonTestProvider(t, d, tc.code)
			for range 2 {
				_, err := p.Categories(t.Context(), false)
				var business *pythonBusinessError
				if err == nil || !strings.Contains(err.Error(), tc.reason) || errors.As(err, &business) == tc.fatal || d.python.session != nil {
					t.Fatalf("未清理首次加载失败的会话或未返回原错误 %q：%v", tc.reason, err)
				}
			}
		}
	})
	t.Run("业务异常保活", func(t *testing.T) {
		p := pythonTestProvider(t, d, testPythonSpider+`
    def homeContent(self, flag):
        self.calls += 1
        if self.calls == 2: raise ValueError('业务错误')
        return {'class':[{'type_id':self.calls,'type_name':'ok'}]}
`)
		if _, err := p.Categories(t.Context(), false); err != nil {
			t.Fatal(err)
		}
		session := d.python.session
		if _, err := p.Categories(t.Context(), false); err == nil || d.python.session != session || session.owner != p {
			t.Fatal("已初始化会话未保活")
		}
		if items, err := p.Categories(t.Context(), false); err != nil || len(items) != 1 || items[0].ID != "3" {
			t.Fatalf("业务状态丢失：%v %v", items, err)
		}
	})
	for _, tc := range []struct{ name, checks string }{
		{"压缩与临时目录", `
import gzip, io, zlib, tempfile
assert tempfile.gettempdir() == '/tmp'
assert zlib.crc32(b'56789',zlib.crc32(b'1234')) == 0xcbf43926
assert zlib.adler32(b'56789',zlib.adler32(b'1234')) == 0x091e01de
assert gzip.decompress(gzip.compress(b'test')) == b'test'
assert gzip.decompress(gzip.compress(b'a') + gzip.compress(b'b')) == b'ab'
fixture = b'fixture'
for w, hx in [(15,'789c4bcbac28292d4a05000c170308'),(-15,'4bcbac28292d4a0500'),(31,'1f8b08000000000000134bcbac28292d4a0500ee40e50507000000')]:
    assert zlib.decompress(bytes.fromhex(hx),w) == fixture, w
for bits in range(9,16):
    for w in (bits,-bits,bits+16):
        data = zlib.compress(fixture,level=6,wbits=w)
        assert zlib.decompress(data,w) == fixture, w
        d = zlib.decompressobj(wbits=w)
        assert d.decompress(data[:1]) + d.decompress(data[1:]+b'END') + d.flush() == fixture, w
        assert d.eof and d.unused_data == b'END' and not d.unconsumed_tail, w
        if w > 0:
            assert zlib.decompressobj(32+bits).decompress(data) == fixture, w
for w in (-15,15,31):
    c = zlib.compressobj(wbits=w)
    start = c.compress(b'one') + c.flush(zlib.Z_SYNC_FLUSH)
    end = c.compress(b'two') + c.flush(zlib.Z_FULL_FLUSH) + c.compress(b'3') + c.flush()
    d = zlib.decompressobj(w)
    assert d.decompress(start) == b'one' and not d.eof, w
    assert d.decompress(end) + d.flush() == b'two3' and d.eof, w
    assert zlib.decompress(start+end, w) == b'onetwo3', w
compressed = zlib.compress(b'123456789')
d = zlib.decompressobj()
assert d.decompress(compressed, 3) == b'123' and not d.eof and d.unconsumed_tail
assert d.decompress(d.unconsumed_tail) + d.flush() == b'456789' and d.eof
try: zlib.decompress(compressed[:-1])
except zlib.error: pass
else: raise AssertionError('接受了被截断的流')
buf=io.BytesIO()
with gzip.GzipFile(fileobj=buf, mode='wb') as f:
    f.write(fixture)
    f.flush()
    f.write(b'abcd'*40000)
with gzip.GzipFile(fileobj=io.BytesIO(buf.getvalue()+gzip.compress(b'end')),mode='rb') as f:
    assert f.read(3) == b'fix'
    assert f.read() == b'ture'+b'abcd'*40000+b'end'
`},
		{"AES 与填充", `
from Crypto.Cipher import AES
from Crypto.Util.Padding import pad,unpad
key=bytes.fromhex('2b7e151628aed2a6abf7158809cf4f3c')
plain=bytes.fromhex('6bc1bee22e409f96e93d7e117393172a')
iv=bytes(range(16))
assert AES.block_size == 16
assert AES.new(key,AES.MODE_ECB).encrypt(plain).hex() == '3ad77bb40d7a3660a89ecaf32466ef97'
for style in ('pkcs7','x923','iso7816'):
    padded=pad(plain,16,style)
    assert len(padded)==32 and unpad(AES.new(key,AES.MODE_ECB).decrypt(AES.new(key,AES.MODE_ECB).encrypt(padded)),16,style)==plain
try: unpad(bytes(16),16)
except ValueError: pass
else: raise AssertionError('接受了无效填充')
c=AES.new(key,AES.MODE_CBC,iv)
first=c.encrypt(plain)
assert first.hex()=='7649abac8119b246cee98e9b12e9197d'
assert AES.new(key,AES.MODE_CBC,iv=iv).decrypt(first+c.encrypt(plain))==plain*2
counter=bytes(range(240,256))
c=AES.new(key,AES.MODE_CTR,nonce=b'',initial_value=counter)
ct=c.encrypt(plain[:3])+c.encrypt(plain[3:])
assert ct.hex()=='874d6191b620e3261bef6864990db6ce'
assert AES.new(key,AES.MODE_CTR,nonce=b'',initial_value=int.from_bytes(counter,'big')).decrypt(ct)==plain
assert AES.new(key,AES.MODE_CTR,nonce=counter[:8],initial_value=counter[8:]).decrypt(ct)==plain
g=AES.new(bytes(16),AES.MODE_GCM,nonce=bytes(12))
ct,tag=g.encrypt_and_digest(bytes(16))
assert ct.hex()=='0388dace60b6a392f328c2b971b2fe78' and tag.hex()=='ab6e47d42cec13bdf53a67b21257bddf'
assert AES.new(bytes(16),AES.MODE_GCM,nonce=bytes(12)).decrypt_and_verify(ct,tag)==bytes(16)
try: AES.new(bytes(16),AES.MODE_GCM,nonce=bytes(12)).decrypt_and_verify(ct,bytes(16))
except ValueError: pass
else: raise AssertionError('未校验 GCM 标签')
ct,tag=AES.new(key,AES.MODE_GCM,nonce=iv).update(b'header').encrypt_and_digest(plain)
assert AES.new(key,AES.MODE_GCM,nonce=iv).update(b'header').decrypt_and_verify(ct,tag)==plain
`},
	} {
		t.Run(tc.name, func(t *testing.T) {
			p := pythonTestProvider(t, d, tc.checks+`
class Spider:
    def homeContent(self, flag): return {'class':[]}
`)
			if _, err := p.Categories(t.Context(), false); err != nil {
				t.Fatal(err)
			}
		})
	}
	t.Run("requests 与播放", func(t *testing.T) {
		testPythonRequestsAndPlayback(t, d)
	})
}

func testPythonRequestsAndPlayback(t *testing.T, d *Downloader) {
	calls := 0
	d.client.Transport = roundTripFunc(func(req *http.Request) (*http.Response, error) {
		calls++
		if !requiresPublicNetworkOnly(req.Context()) {
			t.Error("缺少公网限制")
		}
		switch req.Method {
		case "POST", "PUT":
			raw, err := io.ReadAll(req.Body)
			deadline, ok := req.Context().Deadline()
			if err != nil || string(raw) != "\x00\xff\xc3\xa9" || !ok || time.Until(deadline) > 21*time.Second || req.Header.Get("Accept-Encoding") != "" || req.Header.Get("Cookie") != "a=1; b=2" {
				t.Errorf("请求体、超时或请求头有误：%x %v", raw, req.Header)
			}
			if req.Method == "POST" && time.Until(deadline) < 19*time.Second || req.Method == "PUT" && time.Until(deadline) > 750*time.Millisecond {
				t.Error("超时参数未生效")
			}
			return testHTTPResponse(req, 200, map[string]string{"Content-Type": "image/png", "X-Binary": "yes"}, "\xff\x00\x80\x01"), nil
		case "HEAD":
			return testHTTPResponse(req, 302, map[string]string{"Location": "https://api.example.com/other"}, ""), nil
		case "DELETE":
			return testHTTPResponse(req, 404, nil, "not found"), nil
		}
		if req.URL.Path == "/timeout" {
			return nil, context.DeadlineExceeded
		}
		return testHTTPResponse(req, 200, map[string]string{"Content-Type": "application/json; charset=utf-8"}, `{"ok":true}`), nil
	})
	p := pythonTestProvider(t, d, testPythonSpider+`
    def homeContent(self, filter):
        from requests.exceptions import RequestException,Timeout,HTTPError,ConnectionError
        import zlib
        raw = b'\x00\xff\xc3\xa9'
        for _ in range(33): assert zlib.crc32(b'') == 0
        for fn, data, limit in ((requests.post,raw,(5,15)),(requests.put,bytearray(raw),0.75)):
            with fn(H, data=data, timeout=limit, verify=False, stream=True, proxies={}, cert=None, auth=None,
                    cookies={'b':'2'}, headers={'Cookie':'a=1','Accept-Encoding':'gzip'}, allow_redirects=False) as r:
                assert r.content == b'\xff\x00\x80\x01' and r.ok and r.url == H
                assert r.headers['X-BINARY'] == r.headers.get('x-binary') == 'yes'
                assert list(r.iter_content(2)) == [b'\xff\x00', b'\x80\x01']
                r.encoding='latin-1'
                assert r.text.encode('latin-1') == r.content
        assert requests.head(H).status_code == 302
        assert requests.request('get',H).json()['ok'] is True
        try: requests.delete(H).raise_for_status()
        except HTTPError as e: assert isinstance(e,RequestException) and e.response.status_code == 404
        else: raise AssertionError('未抛出 HTTPError')
        try: requests.get(H+'/timeout')
        except Timeout: pass
        else: raise AssertionError('未抛出 Timeout')
        try: requests.get(H+':8080')
        except ConnectionError: pass
        else: raise AssertionError('放行未声明端口')
        assert self.proxyUrl() == ''
        return {'class':[]}
    def playerContent(self,flag,id,vipFlags=None):
        return {'url':id,flag:'30313233343536373839616263646566','header':{'User-Agent':'Fixture','Referer':H+'/watch','Cookie':'session=fixture'}}
`)
	if _, err := p.Categories(t.Context(), false); err != nil || calls != 6 {
		t.Fatalf("requests 兼容失败：%v，网络请求 %d", err, calls)
	}
	var media ProviderMedia
	for _, flag := range []string{"cencKey", "cenc_key"} {
		var err error
		media, err = p.ResolveMedia(t.Context(), Task{Chapter: Chapter{PageURL: flag, VideoURL: "https://8.8.8.8:8443/movie.mp4"}})
		if err != nil || string(media.CENCKey) != "0123456789abcdef" || media.Credentials == nil || media.python == nil {
			t.Fatalf("CENC 元数据丢失：%v", err)
		}
	}
	if _, err := p.ResolveMedia(t.Context(), Task{Chapter: Chapter{VideoURL: "http://127.0.0.1/media"}}); err == nil {
		t.Fatal("放行回环播放地址")
	}
	d.client.Transport = roundTripFunc(func(req *http.Request) (*http.Response, error) {
		if req.Header.Get("Range") != "bytes=2-4" || req.Header.Get("Cookie") != "session=fixture" || req.Referer() != "https://api.example.com/watch" || req.UserAgent() != "Fixture" {
			t.Errorf("媒体 Range 凭据不完整：%v", req.Header)
		}
		return testHTTPResponse(req, 206, map[string]string{"Content-Range": "bytes 2-4/20"}, "abc"), nil
	})
	stream := &nativeStreamServer{downloader: d}
	response, total, err := stream.cencRange(t.Context(), &nativeStreamSession{credentials: media.Credentials}, media.URL, 2, 4)
	if err != nil || total != 20 {
		t.Fatalf("Range 请求失败：%v", err)
	}
	response.Body.Close()
}

func TestPythonDesktopScripts(t *testing.T) {
	dir := os.Getenv("GUO_PYTHON_TEST_SCRIPTS")
	if dir == "" {
		t.Skip("GUO_PYTHON_TEST_SCRIPTS 未指定")
	}
	e := pythonTestEngine(t)
	d := e.downloader
	for _, name := range []string{"瓜子视频", "牛牛视频"} {
		t.Run(name, func(t *testing.T) {
			ctx := t.Context()
			file := filepath.Join(dir, name+".py")
			script, err := os.ReadFile(file)
			if err != nil {
				t.Fatal(err)
			}
			calls, logins := 0, 0
			d.client.Transport = roundTripFunc(func(req *http.Request) (*http.Response, error) {
				calls++
				if !requiresPublicNetworkOnly(req.Context()) {
					t.Error("脚本请求未限制为公网")
				}
				var body string
				switch {
				case strings.HasSuffix(req.URL.Path, "/signIn"):
					logins++
					if logins <= 4 {
						return nil, errors.New("模拟登录网络故障")
					}
					body = `{"code":200,"data":{"token":"fixture"}}`
				case strings.HasSuffix(req.URL.Path, "/indexPid"):
					body = `{"code":200,"data":[]}`
				case strings.HasSuffix(req.URL.Path, "/CategoryList"):
					body = `{"code":200,"data":{"list":[]}}`
				case req.URL.Path == "/list":
					body = `{"status":0,"data":[{"vod_id":9,"vod_name":"样片","vod_pic":"https://cover.example.com/fixture"}]}`
				case req.URL.Path == "/images/poster-rules":
					body = `{"status":0,"data":{"rules":[{"marker":"cover.example.com","origin":"https://cdn.example.com:8443"}]}}`
				case req.URL.Query().Get("url") == "fixture":
					body = `{"code":200,"type":"keymp4","url":"https://cdn.example.com/clip","key":"30313233343536373839616263646566","headers":{"User-Agent":"fixture"}}`
				default:
					t.Errorf("出现未预期请求：%s", req.URL.Path)
					return nil, errors.New("未预期请求")
				}
				return testHTTPResponse(req, 200, nil, body), nil
			})
			info, err := e.preparePythonModule(ctx, file, "")
			if err != nil {
				t.Fatal(err)
			}
			if err := verifyPythonScript(pythonManifest(info.Name, script, true), script); err != nil || !slices.Equal(info.Hosts, extractPythonHosts(script)) || len(info.Hosts) == 0 {
				t.Fatalf("脚本预览校验失败 %v %v", info.Hosts, err)
			}
			if _, err := e.installModule(info.Token); err != nil {
				t.Fatal(err)
			}
			defer e.uninstallModule(info.ID)
			provider, ok := d.provider(info.ID)
			if calls != 0 || !ok {
				t.Fatal("预览或安装执行了请求，或未注册站源")
			}
			categories, err := provider.Categories(ctx, false)
			if err != nil || len(categories) == 0 {
				t.Fatalf("加载或首页失败：%v %v", categories, err)
			}
			t.Logf("已预览、校验、安装并加载：%d 个端点，%d 个分类", len(info.Hosts), len(categories))
			if name == "瓜子视频" {
				if logins != 5 || calls != 7 {
					t.Fatalf("登录失败后未按需恢复或重复请求：登录 %d，总数 %d", logins, calls)
				}
				return
			}
			items, _, err := provider.CatalogPage(ctx, 1, categories[0].ID)
			if err != nil || len(items) != 1 || items[0].Cover != "https://cdn.example.com:8443/fixture" {
				t.Fatalf("列表或封面回退失败：%+v %v", items, err)
			}
			media, err := provider.ResolveMedia(ctx, Task{Chapter: Chapter{VideoURL: "djzy|1|fixture"}})
			if err != nil || media.URL != "https://cdn.example.com/clip" || string(media.CENCKey) != "0123456789abcdef" || media.Credentials == nil || media.Credentials.UserAgent != "fixture" {
				t.Fatalf("WASI 播放回退失败：%v", err)
			}
		})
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
	waitPythonWarmup(t, d)
	program := d.python.program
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
		if d.python.runtime == nil || d.python.archive == nil || d.python.program != program || d.python.session != nil {
			t.Fatal("预览重新编译了程序或保留了解释器会话")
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
