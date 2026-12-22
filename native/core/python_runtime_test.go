//go:build !ios

package core

import (
	"bytes"
	"context"
	"errors"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"testing/synctest"
	"time"
)

func waitPythonWarmup(t *testing.T, d *Downloader) {
	t.Helper()
	r := &d.python
	r.state.Lock()
	warmup := r.warmup
	r.state.Unlock()
	if warmup != nil {
		select {
		case <-warmup.done:
		case <-time.After(120 * time.Second):
			t.Fatal("等待预编译超时")
		}
	}
	if r.program == nil || r.runtime == nil || r.archive == nil || r.file == nil || r.idle == nil || r.session != nil {
		t.Fatal("预编译应只保留可复用的运行时，不启动解释器会话")
	}
}

func TestPythonInstalledUsesFingerprint(t *testing.T) {
	d := pythonFastEngine(t).downloader
	for range 2 {
		if !d.pythonInstalled() {
			t.Fatal("状态查询重复校验了已命中指纹的文件")
		}
	}
	before := d.python.verifiedFingerprint
	other := d.pythonPath() + ".new"
	file, err := os.Create(other)
	if err != nil {
		t.Fatal(err)
	}
	err = file.Truncate(pythonBytes)
	file.Close()
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(other, before.modTime, before.modTime); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(other, d.pythonPath()); err != nil {
		t.Fatal(err)
	}
	if d.pythonInstalled() {
		t.Fatal("同大小、同时间的新文件未重新校验")
	}
	if _, err := d.previewPython(t.Context(), []byte(testPythonSpider)); err == nil {
		t.Fatal("运行环境遭替换后仍可预览")
	}
}

func TestPythonDownloadMirrors(t *testing.T) {
	want := append([]string{pythonURL}, githubMirrors(pythonURL)...)
	if len(want) < 2 {
		t.Fatal("未配置 GitHub 镜像")
	}
	var visited []string
	d := &Downloader{client: &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
		visited = append(visited, req.URL.String())
		if len(visited) == 1 {
			return nil, errors.New("offline")
		}
		if len(visited) == 2 {
			return testHTTPResponse(req, 200, nil, "invalid"), nil
		}
		return testHTTPResponse(req, http.StatusBadGateway, nil, ""), nil
	})}}
	if _, err := d.downloadPython(t.Context()); err == nil || !slices.Equal(want, visited) {
		t.Fatalf("mirrors: %v, err: %v", visited, err)
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if _, err := d.downloadPython(ctx); !errors.Is(err, context.Canceled) || !slices.Equal(want, visited) {
		t.Fatalf("cancelled: %v, err: %v", visited, err)
	}
}

func TestPythonMirrorDownloadVerified(t *testing.T) {
	e := pythonTestEngine(t)
	d := e.downloader
	archive, err := os.ReadFile(d.pythonPath())
	if err != nil {
		t.Fatal(err)
	}
	bad := bytes.Clone(archive)
	bad[len(bad)/2] ^= 1
	attempts := 0
	d.client.Transport = roundTripFunc(func(req *http.Request) (*http.Response, error) {
		attempts++
		resp := testHTTPResponse(req, 200, nil, "")
		resp.ContentLength = pythonBytes
		switch req.URL.String() {
		case pythonURL:
			resp.Body = io.NopCloser(bytes.NewReader(bad))
		case githubMirrors(pythonURL)[0]:
			resp.Body = io.NopCloser(bytes.NewReader(archive))
		default:
			t.Fatalf("unexpected request: %s", req.URL)
		}
		return resp, nil
	})
	raw, err := d.downloadPython(t.Context())
	if err != nil || attempts != 2 || !bytes.Equal(raw, archive) {
		t.Fatalf("attempts=%d, error=%v", attempts, err)
	}
}

func TestPythonPrecompileCancellation(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		d := &Downloader{}
		r := &d.python
		d.warmPython()
		if r.warmup != nil {
			t.Fatal("运行环境未安装时不应预热")
		}
		r.ready.Store(true)
		r.lowMemory.Store(true)
		d.warmPython()
		if r.warmup != nil {
			t.Fatal("低内存设备不应预热")
		}
		r.lowMemory.Store(false)
		if err := r.acquire(t.Context()); err != nil {
			t.Fatal(err)
		}
		d.warmPython()
		pending := r.warmup
		d.warmPython()
		synctest.Wait()
		if pending == nil || r.warmup != pending {
			t.Fatal("未合并并发预热")
		}
		r.releaseMemory()
		synctest.Wait()
		select {
		case <-pending.done:
		default:
			t.Fatal("内存压力未取消排队预热")
		}
		if r.warmup != nil {
			t.Fatal("取消后未清理预热")
		}
		d.warmPython()
		if r.warmup == nil || r.warmup == pending {
			t.Fatal("取消后无法重新计划预热")
		}
		pending = r.warmup
		synctest.Wait()
		go r.shutdown()
		synctest.Wait()
		select {
		case <-pending.done:
		default:
			t.Fatal("退出时未取消排队预热")
		}
		r.unlock()
		synctest.Wait()
		d.warmPython()
		if r.warmup != nil || r.ready.Load() || r.program != nil {
			t.Fatal("退出后重新启动了预热")
		}
	})
}

func TestPythonModulePrecompile(t *testing.T) {
	e := pythonTestEngine(t)
	d := e.downloader
	file := filepath.Join(t.TempDir(), "sample.py")
	if err := os.WriteFile(file, []byte(testPythonSpider), 0600); err != nil {
		t.Fatal(err)
	}
	info, err := e.preparePythonModule(t.Context(), file, "")
	if err != nil {
		t.Fatal(err)
	}
	if err := d.python.acquire(t.Context()); err != nil {
		t.Fatal(err)
	}
	_, err = e.installModule(info.Token)
	d.python.unlock()
	if err != nil {
		t.Fatal(err)
	}
	defer e.uninstallModule(info.ID)
	waitPythonWarmup(t, d)
	path := filepath.Join(d.pythonCacheDir(), "python.wasm")
	code := cachedPythonWasm(path)
	if len(code) != pythonWasmBytes {
		t.Fatal("未缓存剥离后的 Wasm")
	}
	code[0] ^= 1
	if err := os.WriteFile(path, code, 0600); err != nil {
		t.Fatal(err)
	}
	if cachedPythonWasm(path) != nil {
		t.Fatal("接受了损坏的 Wasm 缓存")
	}
	program := d.python.program
	var preview pythonPreview
	if err := d.callPython(t.Context(), nil, []byte(testPythonSpider), "inspect", nil, &preview); err != nil || preview.Name != "离线测试" || program != d.python.program {
		t.Fatalf("未复用预编译结果: %+v %v", preview, err)
	}
	d.python.close()
	if err := d.callPython(t.Context(), nil, []byte(testPythonSpider), "inspect", nil, &preview); err != nil || cachedPythonWasm(path) == nil {
		t.Fatalf("未能修复损坏的 Wasm 缓存: %v", err)
	}
	if _, err := e.managePythonRuntime(t.Context(), "remove"); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(d.pythonCacheDir()); !errors.Is(err, os.ErrNotExist) || d.python.program != nil || d.python.verifiedFingerprint != nil {
		t.Fatal("移除运行环境未同步清理缓存")
	}
}
