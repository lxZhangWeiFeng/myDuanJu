//go:build !ios

package core

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"os"
	"slices"
	"strings"
	"testing"
	"testing/synctest"
	"time"
)

func TestPythonDiscovery(t *testing.T) {
	e := pythonTestEngine(t)
	d := e.downloader
	e.directory = d.cfg.dataDir
	e.catalogs = map[string][]LibraryDrama{}
	e.catalogStates = map[string]nativeCatalogState{}
	ctx := t.Context()
	if !d.pythonInstalled() {
		t.Fatal("missing runtime")
	}
	script := []byte(`from base.spider import Spider as Base
H = 'https://api.example.com'
class Spider(Base):
    def homeContent(self, flag):
        return self.fetch(H + '/home', timeout=30).json()
    def homeVideoContent(self):
        return self.fetch(H + '/videos').json()
    def categoryContent(self, key, pg, flag, extend):
        return self.fetch(H + '/c/' + key + '/' + str(pg), params={'tag': ['a b', '成剧']}, timeout=3).json()
    def detailContent(self, ids): pass
    def playerContent(self, flag, key, vip): pass
`)
	info, err := e.stagePythonScript(ctx, script, "Discovery", nil)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := e.installModule(info.Token); err != nil {
		t.Fatal(err)
	}
	defer e.uninstallModule(info.ID)
	waitPythonWarmup(t, d)
	if !slices.ContainsFunc(e.sourceList(), func(s nativeSourceInfo) bool { return s.ID == info.ID && s.Python }) {
		t.Fatal("missing Python flag")
	}
	const classes = `"class":[{"type_id":7,"type_name":"电影"},{"type_id":"8","type_name":"剧集"}]`
	home := `{` + classes + `,"list":[null,{}, {"vod_id":0,"vod_name":"首页","vod_pic":"http://127.0.0.1/a"},{"vod_id":0,"vod_name":"重复"}]}`
	var paths []string
	var deadlines []time.Duration
	d.client.Transport = roundTripFunc(func(r *http.Request) (*http.Response, error) {
		path := r.URL.Path
		if strings.HasPrefix(path, "/c/") && !slices.Equal(r.URL.Query()["tag"], []string{"a b", "成剧"}) {
			t.Errorf("unexpected query: %v", r.URL.Query())
		}
		paths = append(paths, path)
		deadline, _ := r.Context().Deadline()
		deadlines = append(deadlines, time.Until(deadline))
		raw := home
		if path != "/home" {
			raw = fmt.Sprintf(`{"list":[{"vod_id":%q,"vod_name":%q}],"pagecount":2}`, path, path)
		}
		return testHTTPResponse(r, http.StatusOK, nil, raw), nil
	})
	load := func(category string, page int, force bool, calls ...string) nativeCatalogResult {
		t.Helper()
		paths = nil
		deadlines = nil
		result, err := e.nativeCatalog(ctx, nativeInput{Source: info.ID, Category: category, Page: page, Force: force})
		if err != nil || result.Warning != "" || !slices.Equal(paths, calls) || len(result.Items) == 0 {
			t.Fatalf("%s/%d: requests=%v expected=%v result=%+v error=%v", category, page, paths, calls, result, err)
		}
		return result
	}
	first := load("", 1, false, "/home")
	if len(first.Categories) != 3 || first.Categories[1].ID != "7" || !first.HasMore || len(first.Items) != 1 || first.Items[0].Title != "首页" || first.Items[0].Cover != "" || deadlines[0] > 8*time.Second || deadlines[0] <= 0 {
		t.Fatal(first, deadlines)
	}
	if cached := load("", 1, false); !cached.Fresh || !slices.Equal(cached.Categories, first.Categories) {
		t.Fatal(cached)
	}
	restored := &nativeEngine{downloader: d, directory: e.directory, cacheDirectory: e.cacheDirectory}
	restored.loadCatalogCache()
	e = restored
	second := load("", 2, false, "/c/7/1")
	if !second.HasMore || second.Page != 2 || second.Items[0].Title != "/c/7/1" {
		t.Fatal(second)
	}
	detail := first.Items[0]
	detail.Description = "补充的剧情简介"
	if err := e.saveDetailMetadata(ctx, detail); err != nil {
		t.Fatal(err)
	}
	for _, force := range []bool{true, false} {
		if !force {
			e.mu.Lock()
			state := e.catalogStates[info.ID]
			state.UpdatedAt = time.Now().Add(-nativeCatalogTTL)
			e.catalogStates[info.ID] = state
			e.mu.Unlock()
		}
		refreshed := load("", 1, force, "/home")
		if refreshed.Page != 1 || !refreshed.HasMore || len(refreshed.Items) != 1 || refreshed.Items[0].ID != detail.ID || refreshed.Items[0].Description != detail.Description {
			t.Fatalf("force=%v: %+v", force, refreshed)
		}
		if force && (deadlines[0] <= 8*time.Second || deadlines[0] > 12*time.Second) {
			t.Fatal(deadlines)
		}
		if cached := e.nativeCached(info.ID); cached.Page != 1 || len(cached.Items) != 1 {
			t.Fatal(cached)
		}
		if next := load("", 2, false, "/c/7/1"); next.Page != 2 || !next.HasMore || len(next.Items) != 1 || next.Items[0].ID != second.Items[0].ID {
			t.Fatal(next)
		}
	}
	if third := load("", 3, false, "/c/7/2"); third.HasMore || third.Page != 3 {
		t.Fatal(third)
	}
	if explicit := load("8", 1, false, "/c/8/1"); !explicit.HasMore || len(explicit.Categories) != 0 || deadlines[0] <= 0 || deadlines[0] > 3*time.Second {
		t.Fatal(explicit, deadlines)
	}
	home = `{` + classes + `,"list":[{"vod_id":"no-title"}]}`
	if fallback := load("", 1, true, "/home", "/c/7/1"); fallback.Items[0].Title != "/c/7/1" || !fallback.HasMore || fallback.Page != 1 || deadlines[1] <= 0 || deadlines[1] > 3*time.Second {
		t.Fatal(fallback, deadlines)
	}
	load("", 2, false, "/c/7/2")
	home = `{"class":[]}`
	if videos := load("", 1, true, "/home", "/videos"); videos.Items[0].Title != "/videos" || videos.HasMore || len(videos.Categories) != 1 || videos.Page != 1 {
		t.Fatal(videos)
	}
	if cached := load("", 1, false); !cached.Fresh || len(cached.Categories) != 1 {
		t.Fatal(cached)
	}
	e.categoryVersions[info.ID] = "previous"
	if cached := e.nativeCached(info.ID); cached.Fresh || len(cached.Categories) > 0 {
		t.Fatal(cached)
	}
	home = `{"list":[{"vod_id":"single","vod_name":"无分类首页"}]}`
	if standalone := load("", 1, false, "/home"); standalone.Items[0].Title != "无分类首页" || standalone.HasMore {
		t.Fatal(standalone)
	}
	cancelCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	d.client.Transport = roundTripFunc(func(r *http.Request) (*http.Response, error) {
		cancel()
		return nil, r.Context().Err()
	})
	if _, err := e.nativeCatalog(cancelCtx, nativeInput{Source: info.ID, Force: true}); !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
	if cached := e.nativeCached(info.ID); cached.Items[0].Title != "无分类首页" {
		t.Fatal(cached)
	}
}

func TestPythonDiscoveryBudgetsAndPrivacy(t *testing.T) {
	d := &Downloader{diagnostics: newDiagnosticLog(t.TempDir())}
	synctest.Test(t, func(t *testing.T) {
		for _, test := range []struct {
			force   bool
			timeout time.Duration
		}{{false, 35 * time.Second}, {true, 45 * time.Second}} {
			parent, cancel := context.WithTimeout(t.Context(), 60*time.Second)
			defer cancel()
			ctx, finish := d.startPythonDiscovery(parent, test.force)
			if deadline, ok := ctx.Deadline(); !ok || time.Until(deadline) != test.timeout {
				t.Fatalf("force=%v: deadline=%v, expected %v from now", test.force, deadline, test.timeout)
			}
			timing := ctx.Value(pythonDiscoveryKey{}).(*pythonDiscoveryTiming)
			timing.starting = time.Now()
			time.Sleep(900 * time.Millisecond)
			timing.finishStartup()
			time.Sleep(1500 * time.Millisecond)
			timing.network = 1500 * time.Millisecond
			timing.requests = 2
			finish()
			if !errors.Is(ctx.Err(), context.Canceled) {
				t.Fatal(ctx.Err())
			}
			shorter, cancelShorter := context.WithTimeout(t.Context(), time.Second)
			defer cancelShorter()
			bounded, done := d.startPythonDiscovery(shorter, test.force)
			if deadline, ok := bounded.Deadline(); !ok || time.Until(deadline) != time.Second {
				t.Fatal(deadline, ok)
			}
			<-bounded.Done()
			done()
			if !errors.Is(bounded.Err(), context.DeadlineExceeded) {
				t.Fatal(bounded.Err())
			}
			for _, mode := range []string{"all", "adult"} {
				_, private := d.startPythonDiscovery(context.WithValue(t.Context(), nativeIncognitoKey{}, mode), test.force)
				time.Sleep(3 * time.Second)
				private()
				_, switched := d.startPythonDiscovery(t.Context(), test.force)
				d.incognito.Store(mode)
				time.Sleep(3 * time.Second)
				switched()
				_, initiallyPrivate := d.startPythonDiscovery(t.Context(), test.force)
				d.incognito.Store("off")
				time.Sleep(3 * time.Second)
				initiallyPrivate()
			}
		}
	})
	raw, err := os.ReadFile(d.diagnostics.path)
	lines := strings.Split(strings.TrimSpace(string(raw)), "\n")
	if err != nil || len(lines) != 2 {
		t.Fatal(string(raw), err)
	}
	for _, line := range lines {
		var event diagnosticEvent
		if err := json.Unmarshal([]byte(line), &event); err != nil || event.Event != "python_discovery_slow" || event.Source != "" || event.Host != "" || event.DramaID != "" ||
			event.Message != "total=2400ms queue=0ms compile=0ms startup=900ms network=1500ms requests=2" {
			t.Fatal(line, err)
		}
	}
}
