//go:build !ios

package core

import (
	"bytes"
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"
)

func TestPrepareRepositoryAssetFallbackAfterHeaderTimeout(t *testing.T) {
	const raw = "https://raw.githubusercontent.com/owner/example/main/main.js"
	const script = "function main() {}"
	synctest.Test(t, func(t *testing.T) {
		started := time.Now()
		var mu sync.Mutex
		var calls []string
		e := &nativeEngine{downloader: &Downloader{client: &http.Client{Transport: roundTripFunc(func(request *http.Request) (*http.Response, error) {
			mu.Lock()
			calls = append(calls, request.URL.String())
			attempt := len(calls)
			mu.Unlock()
			switch attempt {
			case 1, 2, 3:
				<-request.Context().Done()
				return nil, context.Cause(request.Context())
			case 4:
				return testHTTPResponse(request, 200, nil, "wrong asset"), nil
			default:
				reader, writer := io.Pipe()
				go func() {
					defer writer.Close()
					select {
					case <-time.After(5 * time.Second):
						_, _ = io.WriteString(writer, script)
					case <-request.Context().Done():
						_ = writer.CloseWithError(context.Cause(request.Context()))
					}
				}()
				response := testHTTPResponse(request, 200, nil, "")
				response.Body = reader
				return response, nil
			}
		})}}}
		digest := fmt.Sprintf("%x", sha256.Sum256([]byte(script)))
		data, err := e.fetchRepositoryAsset(t.Context(), raw, digest, moduleEntryBytes)
		if err != nil || string(data) != script || !slices.Equal(calls, repositoryAddresses(raw)[:5]) {
			t.Fatalf("asset = %q, requests = %v, error = %v", data, calls, err)
		}
		if elapsed := time.Since(started); elapsed != moduleAssetHeaderTimeout+moduleAssetHedgeDelay+5*time.Second {
			t.Fatalf("asset elapsed = %v, want two overlapping header timeouts plus the body download", elapsed)
		}
	})
}

func TestVerifiedMirrorCancellationAndPreference(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		const address = "https://raw.githubusercontent.com/owner/example/main/main.js"
		urls := repositoryAddresses(address)
		const code = "verified"
		digest := fmt.Sprintf("%x", sha256.Sum256([]byte(code)))
		var active, count atomic.Int32
		var cancelled atomic.Bool
		e := &nativeEngine{downloader: &Downloader{client: &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
			count.Add(1)
			if active.Add(1) > 2 {
				t.Error("超过两路镜像")
			}
			defer active.Add(-1)
			switch req.URL.String() {
			case urls[0]:
				<-req.Context().Done()
				cancelled.Store(true)
				return nil, req.Context().Err()
			case urls[1]:
				return testHTTPResponse(req, 200, nil, "incorrect"), nil
			case urls[2]:
				return testHTTPResponse(req, 200, nil, code), nil
			}
			return nil, errors.New("unexpected URL")
		})}}}
		start := time.Now()
		for i := range 2 {
			data, err := e.fetchRepositoryAsset(t.Context(), address, digest, moduleEntryBytes)
			synctest.Wait()
			if err != nil || string(data) != code || !cancelled.Load() || count.Load() != int32(3+i) || active.Load() != 0 || time.Since(start) != moduleAssetHedgeDelay {
				t.Fatalf("data=%q err=%v requests=%d active=%d time=%v", data, err, count.Load(), active.Load(), time.Since(start))
			}
		}
	})
}

func TestLowPowerMirrorFallbackIsSerial(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		const address = "https://raw.githubusercontent.com/owner/example/main/main.js"
		const code = "verified"
		digest := fmt.Sprintf("%x", sha256.Sum256([]byte(code)))
		var calls, active atomic.Int32
		e := &nativeEngine{downloader: &Downloader{client: &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
			if active.Add(1) != 1 {
				t.Error("低功耗模式并发请求了多个镜像")
			}
			defer active.Add(-1)
			if calls.Add(1) == 1 {
				<-req.Context().Done()
				return nil, req.Context().Err()
			}
			return testHTTPResponse(req, 200, nil, code), nil
		})}}}
		ctx := context.WithValue(t.Context(), moduleLowPowerKey{}, true)
		data, err := e.fetchRepositoryAsset(ctx, address, digest, moduleEntryBytes)
		if err != nil || string(data) != code || calls.Load() != 2 {
			t.Fatalf("低功耗镜像回退失败：%q %v，请求 %d 次", data, err, calls.Load())
		}
	})
}

func TestPrepareRepositoryAssetMirrorBudget(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		started := time.Now()
		e := &nativeEngine{downloader: &Downloader{client: &http.Client{Transport: roundTripFunc(func(request *http.Request) (*http.Response, error) {
			<-request.Context().Done()
			return nil, context.Cause(request.Context())
		})}}}
		_, err := e.fetchRepositoryAsset(t.Context(), "https://raw.githubusercontent.com/owner/example/main/main.js", "", moduleEntryBytes)
		if !errors.Is(err, context.DeadlineExceeded) || time.Since(started) != 30*time.Second {
			t.Fatalf("asset deadline = %v, error = %v", time.Since(started), err)
		}
	})
}

func TestFetchRepositoryFilesFallsBackToOriginForUnmatchedIndexMirror(t *testing.T) {
	const origin = "https://raw.githubusercontent.com/owner/example/"
	for _, tc := range []struct {
		name, ref string
		mirror    int
	}{
		{"仓库主页跳过 CDN 镜像", "HEAD", 1},
		{"镜像索引为负数", "main", -1},
		{"镜像索引越界", "main", len(moduleFileAddresses)},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var calls atomic.Int32
			engine := &nativeEngine{downloader: &Downloader{client: &http.Client{Transport: roundTripFunc(func(request *http.Request) (*http.Response, error) {
				calls.Add(1)
				if !strings.HasPrefix(request.URL.String(), origin+"v1.0.0/") {
					t.Errorf("未优先请求原地址：%s", request.URL)
				}
				return testHTTPResponse(request, http.StatusOK, nil, "fixture"), nil
			})}}}
			repo := ModuleRepository{URL: origin + tc.ref + "/index.json"}
			entry := moduleIndexEntry{ID: "example", Repo: "owner/example", Tag: "v1.0.0"}
			if _, err := engine.fetchRepositoryFiles(t.Context(), repo, repositoryIndex{mirror: tc.mirror}, entry); err != nil || calls.Load() != 2 {
				t.Fatalf("文件请求 %d 次，错误为 %v", calls.Load(), err)
			}
		})
	}
}

func TestRepositoryPackagesAndValidation(t *testing.T) {
	const origin = "https://example.com"
	e := backupEngine(t)
	example := filepath.Join("..", "module_example", "jsexample")
	manifest, err := os.ReadFile(filepath.Join(example, moduleManifest))
	if err != nil {
		t.Fatal(err)
	}
	code, err := os.ReadFile(filepath.Join(example, moduleEntry))
	if err != nil {
		t.Fatal(err)
	}
	scatterManifest := bytes.Replace(manifest, []byte(`"jsexample"`), []byte(`"files"`), 1)
	olderManifest := bytes.Replace(manifest, []byte(`"jsexample"`), []byte(`"older"`), 1)
	packed, err := zipModuleFiles(manifest, code)
	if err != nil {
		t.Fatal(err)
	}
	dig := func(data []byte) string { return fmt.Sprintf("%x", sha256.Sum256(data)) }
	var indexHits atomic.Int32
	index := fmt.Sprintf(`{"format":1,"baseUrl":"files","modules":[
    {"id":"jsexample","name":"ZIP","version":"1.1.0","url":"z.zip","sha256":%q},
    {"id":"files","name":"Files","version":"1.1.0","manifestUrl":"manifest.json","entryUrl":"main.js","sha256":{"manifest.json":%q,"main.js":%q}},
    {"id":"older","name":"Older","version":"2.0.0","api":2,"repo":"owner/older","tag":"v2.0.0","sha256":{"manifest.json":%q,"main.js":%q}},
    {"id":"bad_hash","name":"Bad ZIP","version":"1.0.0","packageUrl":"z.zip","sha256":%q},
    {"id":"bad_url","name":"Bad URL","version":"1.0.0","packageUrl":"file:///tmp/z.zip"},
    {"id":"bad_map","name":"Bad hashes","version":"1.0.0","manifestUrl":"manifest.json","entryUrl":"main.js","sha256":{"main.js":%q}}
   ]}`, dig(packed), dig(scatterManifest), dig(code), dig(olderManifest), dig(code), strings.Repeat("0", 64), dig(code))
	e.downloader.client = &http.Client{Transport: roundTripFunc(func(request *http.Request) (*http.Response, error) {
		var body string
		switch request.URL.Path {
		case "/redirect":
			return testHTTPResponse(request, http.StatusFound, map[string]string{"Location": "/config/index.json"}, ""), nil
		case "/config/index.json":
			indexHits.Add(1)
			body = index
		case "/owner/older/v2.0.0/manifest.json":
			body = string(olderManifest)
		case "/config/files/z.zip":
			body = string(packed)
		case "/config/files/manifest.json":
			body = string(scatterManifest)
		case "/config/files/main.js", "/owner/older/v2.0.0/main.js":
			body = string(code)
		default:
			return testHTTPResponse(request, http.StatusNotFound, nil, "missing"), nil
		}
		return testHTTPResponse(request, http.StatusOK, nil, body), nil
	})}
	previous := moduleFileAddresses
	moduleFileAddresses = []string{origin + "/%s/%s/%s"}
	t.Cleanup(func() { moduleFileAddresses = previous })
	if _, err := e.saveModuleRepositories([]ModuleRepository{{ID: "external", Name: "External", URL: origin + "/redirect", Enabled: true}}); err != nil {
		t.Fatal(err)
	}
	if probe, err := e.testModuleRepository(t.Context(), origin+"/config/index.json"); err != nil || probe.ModuleCount != 4 {
		t.Fatalf("probe=%+v %v", probe, err)
	}
	store, err := e.moduleStore(t.Context(), moduleIndexOptions{})
	if err != nil || len(store["items"].([]moduleIndexEntry)) != 4 {
		t.Fatalf("index=%+v %v", store, err)
	}
	prepare := func(id string) (nativeModuleInfo, error) {
		return e.prepareModule(t.Context(), "", "", id, false, "external")
	}
	if _, err := prepare("older"); err == nil || !strings.Contains(err.Error(), "安装包版本与索引不符") {
		t.Fatalf("散文件版本不一致：%v", err)
	}
	if _, err := e.prepareModule(t.Context(), "", "", "jsexample", false, "external", origin+"/old", "1.1.0"); err == nil || !strings.Contains(err.Error(), "地址已变更") {
		t.Fatalf("未拒绝旧订阅源：%v", err)
	}
	if _, err := e.prepareModule(t.Context(), "", "", "jsexample", false, "external", origin+"/redirect", "3.0.0"); err == nil || !strings.Contains(err.Error(), "版本已变化") {
		t.Fatalf("未拒绝旧版本：%v", err)
	}
	if info, err := e.prepareModule(t.Context(), "", "", "jsexample", false, "external", origin+"/redirect", "1.1.0"); err != nil || info.Token == "" || info.Version != "1.1.0" {
		t.Fatalf("prepare ZIP=%+v %v", info, err)
	}
	if info, err := prepare("files"); err != nil || info.ID != "files" || info.Token == "" {
		t.Fatalf("prepare scatter = %+v, %v", info, err)
	}
	if _, err := prepare("bad_hash"); err == nil || !strings.Contains(err.Error(), "校验不符") {
		t.Fatalf("checksum error=%v", err)
	}
	if indexHits.Load() != 2 {
		t.Fatalf("installs refetched index: hits=%d", indexHits.Load())
	}
	if _, err := e.prepareModule(t.Context(), "", "", "jsexample", false, "missing"); err == nil {
		t.Fatal("silently picked a different repository")
	}
}
