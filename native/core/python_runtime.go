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
	"runtime"
	"sync"
	"sync/atomic"
	"time"
)

const (
	pythonVersion       = "3.15.2"
	pythonURL           = "https://github.com/brettcannon/cpython-wasi-build/releases/download/v" + pythonVersion + "/python-" + pythonVersion + "-wasi_sdk-33.zip"
	pythonDigest        = "b8a63559c56760bbdc310dedb74fd69d10bcbafae26b705bea0ad353ad256888"
	pythonBytes         = 15528008
	pythonScriptLimit   = 512 << 10
	moduleRuntimePython = "python"
	pythonEntry         = "main.py"
)

var (
	errPythonMissing     = newPythonFailure(pythonRuntimeMissing, "请在「模块 → 手动 → PY 沙箱」下载 Python 运行环境")
	errPythonInvalid     = newPythonFailure(pythonRuntimeInvalid, "Python 运行环境校验失败，请重新下载")
	errPythonUnsupported = newPythonFailure(pythonUnsupported, "iOS 暂不支持 Python 站源")
)

type pythonFileFingerprint struct {
	path    string
	size    int64
	modTime time.Time
	info    os.FileInfo
}

type pythonWarmup struct {
	cancel context.CancelFunc
	done   chan struct{}
}

type pythonRuntime struct {
	manage              sync.Mutex
	state               sync.Mutex
	fingerprintMu       sync.Mutex
	verifiedFingerprint *pythonFileFingerprint
	checked             bool
	closed              bool
	cancel              context.CancelFunc
	warmup              *pythonWarmup
	foreground          int
	ready               atomic.Bool
	lowMemory           atomic.Bool
	dependencyRevision  atomic.Uint64
	previews            pythonPreviewCache
	inventory           pythonInventoryCache
	pythonVM
}

func (d *Downloader) pythonPath() string {
	return filepath.Join(d.cfg.dataDir, "python-runtime.zip")
}

func (d *Downloader) pythonRuntime() *pythonRuntime {
	r := &d.python
	r.state.Lock()
	defer r.state.Unlock()
	if !r.checked && !r.closed && runtime.GOOS != "ios" {
		info, err := os.Stat(d.pythonPath())
		r.ready.Store(err == nil && info.Mode().IsRegular() && info.Size() == pythonBytes)
		r.checked = true
	}
	return r
}

func (r *pythonRuntime) shutdown() {
	r.state.Lock()
	r.closed = true
	if r.cancel != nil {
		r.cancel()
	}
	r.ready.Store(false)
	r.state.Unlock()
	r.close()
}

func (r *pythonRuntime) beginCall() func() {
	r.state.Lock()
	r.foreground++
	if r.warmup != nil {
		r.warmup.cancel()
	}
	r.state.Unlock()
	return func() {
		r.state.Lock()
		r.foreground--
		r.state.Unlock()
	}
}

func (engine *nativeEngine) warmPythonIfIdle() {
	engine.mu.Lock()
	idle := len(engine.playbacks) == 0
	engine.mu.Unlock()
	if idle && engine.downloader.pythonRuntime().ready.Load() {
		engine.downloader.warmPython()
	}
}

func (d *Downloader) warmPython() {
	r := &d.python
	r.state.Lock()
	defer r.state.Unlock()
	if r.closed || !r.ready.Load() || r.lowMemory.Load() || r.warmup != nil || r.foreground != 0 {
		return
	}
	ctx, cancel := context.WithCancel(context.Background())
	warmup := &pythonWarmup{cancel: cancel, done: make(chan struct{})}
	r.warmup = warmup
	go func() {
		defer func() {
			r.state.Lock()
			if r.warmup == warmup {
				r.warmup = nil
			}
			close(warmup.done)
			r.state.Unlock()
		}()
		defer cancel()
		d.precompilePython(ctx)
	}()
}

func (r *pythonRuntime) close() {
	r.previews.clear()
	r.inventory.clear()
	r.state.Lock()
	warmup := r.warmup
	if warmup != nil {
		warmup.cancel()
	}
	r.state.Unlock()
	if warmup != nil {
		<-warmup.done
	}
	r.pythonVM.close()
}

func (r *pythonRuntime) releaseMemory() {
	r.previews.clear()
	r.inventory.clear()
	r.state.Lock()
	if r.warmup != nil {
		r.warmup.cancel()
	}
	r.state.Unlock()
	r.releaseOtherSource("")
}

func verifyPython(reader io.Reader) error {
	hash := sha256.New()
	size, err := io.Copy(hash, io.LimitReader(reader, pythonBytes+1))
	if err != nil {
		return err
	}
	if size != pythonBytes || fmt.Sprintf("%x", hash.Sum(nil)) != pythonDigest {
		return errPythonInvalid
	}
	return nil
}

func (d *Downloader) pythonInstalled() bool {
	if runtime.GOOS == "ios" {
		return false
	}
	file, err := d.openPython()
	if err != nil {
		return false
	}
	file.Close()
	return true
}

func readPythonArchive(reader io.Reader) ([]byte, error) {
	var data bytes.Buffer
	data.Grow(pythonBytes + 1)
	if err := verifyPython(io.TeeReader(reader, &data)); err != nil {
		return nil, err
	}
	return data.Bytes(), nil
}

func (d *Downloader) pythonCacheDir() string {
	if !filepath.IsAbs(d.cfg.cacheDir) {
		return ""
	}
	return filepath.Join(d.cfg.cacheDir, "python-wasm")
}

func (d *Downloader) openPython() (*os.File, error) {
	path := d.pythonPath()
	file, err := os.Open(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil, errPythonMissing
	}
	if err != nil {
		return nil, err
	}
	info, err := file.Stat()
	if err != nil {
		file.Close()
		return nil, err
	}
	if !info.Mode().IsRegular() || info.Size() != pythonBytes {
		file.Close()
		return nil, errPythonInvalid
	}
	if err := d.python.verifyOpenedFile(file, path, info); err != nil {
		file.Close()
		return nil, err
	}
	return file, nil
}

func (runtime *pythonRuntime) verifyOpenedFile(file *os.File, path string, info os.FileInfo) error {
	fingerprint := pythonFileFingerprint{path: filepath.Clean(path), size: info.Size(), modTime: info.ModTime(), info: info}
	runtime.fingerprintMu.Lock()
	defer runtime.fingerprintMu.Unlock()
	if pythonFingerprintMatches(runtime.verifiedFingerprint, fingerprint) {
		return nil
	}
	if err := verifyPython(file); err != nil {
		return err
	}
	runtime.verifiedFingerprint = &fingerprint
	return nil
}

func pythonFingerprintMatches(cached *pythonFileFingerprint, current pythonFileFingerprint) bool {
	return cached != nil && cached.info != nil && current.info != nil &&
		cached.path == current.path && cached.size == current.size && cached.modTime.Equal(current.modTime) &&
		os.SameFile(cached.info, current.info)
}

func (runtime *pythonRuntime) clearVerifiedFingerprint() {
	runtime.fingerprintMu.Lock()
	runtime.verifiedFingerprint = nil
	runtime.fingerprintMu.Unlock()
}

func (d *Downloader) downloadPython(ctx context.Context) ([]byte, error) {
	ctx, cancel := context.WithTimeout(ctx, 150*time.Second)
	defer cancel()
	var last error
	for _, address := range append([]string{pythonURL}, githubMirrors(pythonURL)...) {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		data, err := d.downloadPythonFrom(ctx, address)
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		if err == nil {
			return data, nil
		}
		last = err
	}
	return nil, last
}

func (d *Downloader) downloadPythonFrom(ctx context.Context, address string) ([]byte, error) {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
	if err != nil {
		return nil, err
	}
	client := *d.client
	client.Timeout = 150 * time.Second
	headerTimeout := time.AfterFunc(moduleFetchTimeout, cancel)
	resp, err := client.Do(req)
	headerTimeout.Stop()
	if err != nil {
		return nil, fmt.Errorf("下载 Python 运行环境失败：%w", PublicError(err))
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("下载 Python 运行环境失败，HTTP %d", resp.StatusCode)
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if resp.ContentLength > 0 && resp.ContentLength != pythonBytes {
		return nil, errPythonInvalid
	}
	return readPythonArchive(resp.Body)
}

func (d *Downloader) installPython(ctx context.Context) error {
	r := &d.python
	r.state.Lock()
	if r.closed {
		r.state.Unlock()
		return context.Canceled
	}
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	r.cancel = cancel
	r.state.Unlock()
	raw, err := d.downloadPython(ctx)
	r.state.Lock()
	defer r.state.Unlock()
	r.cancel = nil
	if ctx.Err() != nil {
		return ctx.Err()
	}
	if err != nil {
		return err
	}
	r.fingerprintMu.Lock()
	if err := writeNativeCacheFile(d.pythonPath(), raw); err != nil {
		r.fingerprintMu.Unlock()
		return err
	}
	r.verifiedFingerprint = nil
	r.fingerprintMu.Unlock()
	r.ready.Store(true)
	return nil
}

func (engine *nativeEngine) managePythonRuntime(ctx context.Context, command string) (map[string]any, error) {
	if runtime.GOOS == "ios" {
		return nil, errPythonUnsupported
	}
	d := engine.downloader
	r := &d.python
	r.manage.Lock()
	defer r.manage.Unlock()
	r.state.Lock()
	if r.closed || ctx.Err() != nil {
		r.state.Unlock()
		return nil, context.Canceled
	}
	switch command {
	case "status", "install":
		r.ready.Store(d.pythonInstalled())
	case "remove":
		r.ready.Store(false)
		r.clearVerifiedFingerprint()
	default:
		r.state.Unlock()
		return nil, errors.New("未知的 Python 运行环境操作")
	}
	r.checked = true
	r.state.Unlock()
	if !r.ready.Load() {
		r.close()
		if command == "remove" {
			if err := os.Remove(d.pythonPath()); err != nil && !errors.Is(err, os.ErrNotExist) {
				r.state.Lock()
				r.ready.Store(!r.closed && d.pythonInstalled())
				r.state.Unlock()
				return nil, err
			}
			if dir := d.pythonCacheDir(); dir != "" {
				_ = os.RemoveAll(dir)
			}
		}
		if command == "install" {
			if err := d.installPython(ctx); err != nil {
				return nil, err
			}
			engine.warmPythonIfIdle()
		}
	}
	return map[string]any{"installed": r.ready.Load(), "version": pythonVersion, "bytes": pythonBytes, "sources": engine.sourceList()}, nil
}
