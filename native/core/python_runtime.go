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

var errPythonMissing = errors.New("请在「站源模块 → 手动」下载 Python 运行环境")

type pythonFileFingerprint struct {
	path    string
	size    int64
	modTime time.Time
	info    os.FileInfo
}

type pythonRuntime struct {
	manage              sync.Mutex
	state               sync.Mutex
	fingerprintMu       sync.Mutex
	verifiedFingerprint *pythonFileFingerprint
	checked             bool
	closed              bool
	cancel              context.CancelFunc
	ready               atomic.Bool
	lowMemory           atomic.Bool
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

func verifyPython(reader io.Reader) error {
	hash := sha256.New()
	size, err := io.Copy(hash, io.LimitReader(reader, pythonBytes+1))
	if err != nil {
		return err
	}
	if size != pythonBytes || fmt.Sprintf("%x", hash.Sum(nil)) != pythonDigest {
		return errors.New("Python 运行环境校验失败，请重新下载")
	}
	return nil
}

func (d *Downloader) pythonInstalled() bool {
	if runtime.GOOS == "ios" {
		return false
	}
	file, err := os.Open(d.pythonPath())
	if err != nil {
		return false
	}
	defer file.Close()
	return verifyPython(file) == nil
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
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, pythonURL, nil)
	if err != nil {
		return nil, err
	}
	client := *d.client
	client.Timeout = 150 * time.Second
	resp, err := client.Do(req)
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
		return nil, errors.New("iOS 暂不支持 Python 站源")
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
		}
	}
	return map[string]any{"installed": r.ready.Load(), "version": pythonVersion, "bytes": pythonBytes, "sources": engine.sourceList()}, nil
}
