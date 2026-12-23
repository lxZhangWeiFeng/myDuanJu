//go:build !ios

package core

import (
	"archive/zip"
	"bufio"
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	_ "embed"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/tetratelabs/wazero"
	"github.com/tetratelabs/wazero/imports/wasi_snapshot_preview1"
)

//go:embed python_spider.py
var pythonBridge string

//go:embed python_inspector.py
var pythonInspectorBridge string

type pythonVM struct {
	once               sync.Once
	gate               chan struct{}
	queueMu            sync.Mutex
	waiting            int
	resume             chan struct{}
	active             atomic.Pointer[jsProvider]
	runtime            wazero.Runtime
	program            wazero.CompiledModule
	archive            *zip.Reader
	file               *os.File
	cache              wazero.CompilationCache
	session            *pythonSession
	inspector          pythonInspectionSession
	idle               *time.Timer
	dependencies       []*pythonWheel
	dependenciesLoaded bool
}

type pythonInspectionSession struct {
	session *pythonSession
	epoch   uint64
	checks  int
	idle    *time.Timer
}

type pythonSession struct {
	owner  *jsProvider
	input  *io.PipeWriter
	output *io.PipeReader
	lines  *bufio.Scanner
	cancel context.CancelFunc
	done   chan struct{}
}

func (vm *pythonVM) acquire(ctx context.Context) error {
	vm.once.Do(func() { vm.gate = make(chan struct{}, 1) })
	select {
	case vm.gate <- struct{}{}:
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

func (vm *pythonVM) unlock() { <-vm.gate }

func (vm *pythonVM) acquireCall(ctx context.Context, playback bool) error {
	if playback {
		vm.queueMu.Lock()
		if vm.waiting == 0 {
			vm.resume = make(chan struct{})
		}
		vm.waiting++
		vm.queueMu.Unlock()
		err := vm.acquire(ctx)
		vm.queueMu.Lock()
		vm.waiting--
		if vm.waiting == 0 {
			close(vm.resume)
			vm.resume = nil
		}
		vm.queueMu.Unlock()
		return err
	}
	for {
		if err := vm.acquire(ctx); err != nil {
			return err
		}
		vm.queueMu.Lock()
		resume := vm.resume
		vm.queueMu.Unlock()
		if resume == nil {
			return nil
		}
		vm.unlock()
		select {
		case <-resume:
		case <-ctx.Done():
			return ctx.Err()
		}
	}
}

func (vm *pythonVM) close() {
	vm.acquire(context.Background())
	defer vm.unlock()
	vm.release()
}

func (vm *pythonVM) releaseOtherSource(source string) {
	owner := vm.active.Load()
	if owner == nil && source != "" || owner != nil && (owner.module.manifest.ID == source || !vm.active.CompareAndSwap(owner, nil)) {
		return
	}
	go func() {
		vm.acquire(context.Background())
		defer vm.unlock()
		if vm.active.Load() == nil {
			vm.release()
		}
	}()
}

func (vm *pythonVM) release() {
	vm.active.Store(nil)
	if vm.idle != nil {
		vm.idle.Stop()
		vm.idle = nil
	}
	vm.stopInspector()
	vm.resetDependencies()
	if vm.runtime != nil {
		vm.runtime.Close(context.Background())
		vm.runtime, vm.program, vm.archive = nil, nil, nil
	}
	if vm.cache != nil {
		vm.cache.Close(context.Background())
		vm.cache = nil
	}
	if vm.file != nil {
		vm.file.Close()
		vm.file = nil
	}
}

type pythonBusinessError struct {
	cause error
}

func (err *pythonBusinessError) Error() string { return err.cause.Error() }
func (err *pythonBusinessError) Unwrap() error { return err.cause }

func pythonSessionShouldStop(ctx context.Context, afterFuncStopped bool, err error) bool {
	var businessErr *pythonBusinessError
	return !afterFuncStopped || ctx.Err() != nil || err != nil && !errors.As(err, &businessErr)
}

func (vm *pythonVM) scheduleIdleLocked(lowMemory bool) {
	delay := 3 * time.Minute
	if lowMemory {
		delay = 30 * time.Second
	}
	var timer *time.Timer
	timer = time.AfterFunc(delay, func() {
		vm.acquire(context.Background())
		defer vm.unlock()
		if vm.idle != timer {
			return
		}
		if owner := vm.active.Load(); owner != nil && owner.module.pythonPlaying.Load() > 0 &&
			owner.module.pythonRuntime != nil && !owner.module.pythonRuntime.lowMemory.Load() {
			timer.Reset(3 * time.Minute)
			return
		}
		vm.release()
	})
	vm.idle = timer
}

func (vm *pythonVM) stopSession() {
	if s := vm.session; s != nil {
		s.stop()
		<-s.done
		vm.session = nil
	}
}

func (vm *pythonVM) stopInspector() {
	if timer := vm.inspector.idle; timer != nil {
		timer.Stop()
	}
	if s := vm.inspector.session; s != nil {
		s.stop()
		<-s.done
	}
	vm.inspector = pythonInspectionSession{}
}

const (
	pythonInspectorIdle    = 20 * time.Second
	pythonInspectorLimit   = 32
	pythonInspectorTimeout = 30 * time.Second
)

func (vm *pythonVM) inspectLocked(ctx context.Context, d *Downloader, script []byte, result any) error {
	low := d.python.lowMemory.Load()
	epoch := pythonPreviewScope(ctx)
	if low || vm.inspector.epoch != epoch {
		vm.stopInspector()
	}
	if low && vm.session != nil && vm.session.owner.module.pythonPlaying.Load() == 0 {
		vm.active.Store(nil)
		vm.stopSession()
	}
	if timer := vm.inspector.idle; timer != nil {
		timer.Stop()
	}
	ctx, cancel := context.WithTimeout(ctx, pythonInspectorTimeout)
	defer cancel()
	if vm.inspector.session == nil {
		s, err := vm.start(ctx, d, false)
		if err != nil {
			return err
		}
		vm.inspector = pythonInspectionSession{session: s, epoch: epoch}
	}
	s := vm.inspector.session
	stop := context.AfterFunc(ctx, s.stop)
	err := s.exchange(ctx, nil, map[string]string{"method": "inspect", "script": string(script)}, result)
	if vm.inspector.checks == 0 {
		markPythonImport(ctx, "startAndInspect")
	} else {
		markPythonImport(ctx, "inspect")
	}
	vm.inspector.checks++
	if pythonSessionShouldStop(ctx, stop(), err) || low || d.python.lowMemory.Load() || vm.inspector.checks >= pythonInspectorLimit {
		vm.stopInspector()
	} else {
		vm.scheduleInspectorIdleLocked()
	}
	if ctx.Err() != nil {
		return ctx.Err()
	}
	return err
}

func (vm *pythonVM) scheduleInspectorIdleLocked() {
	var timer *time.Timer
	timer = time.AfterFunc(pythonInspectorIdle, func() {
		vm.acquire(context.Background())
		defer vm.unlock()
		if vm.inspector.idle == timer {
			vm.stopInspector()
		}
	})
	vm.inspector.idle = timer
}

func (vm *pythonVM) resetDependencies() {
	vm.stopSession()
	vm.dependencies, vm.dependenciesLoaded = nil, false
}

func (r *pythonRuntime) changePythonDependencies(ctx context.Context, change func() error) error {
	if err := r.acquireCall(ctx, false); err != nil {
		return err
	}
	defer r.unlock()
	r.state.Lock()
	defer r.state.Unlock()
	if r.closed || ctx.Err() != nil {
		return context.Canceled
	}
	if err := change(); err != nil {
		return err
	}
	r.resetDependencies()
	r.dependencyRevision.Add(1)
	return nil
}

func (s *pythonSession) stop() {
	s.cancel()
	s.input.Close()
	s.output.Close()
}

const (
	pythonWasmBytes  = 7886922
	pythonWasmDigest = "d22e872c28327cc64b3f455f02fc4c669793fc658d42bffa30bb382ef5010c5d"
)

func (d *Downloader) precompilePython(ctx context.Context) {
	r := &d.python
	vm := &r.pythonVM
	if vm.acquireCall(ctx, false) != nil {
		return
	}
	defer vm.unlock()
	if ctx.Err() != nil || !r.ready.Load() || r.lowMemory.Load() || vm.runtime != nil {
		return
	}
	if err := vm.compile(ctx, d); err != nil {
		return
	}
	if ctx.Err() != nil || !r.ready.Load() || r.lowMemory.Load() {
		vm.release()
		return
	}
	vm.scheduleIdleLocked(false)
}

func cachedPythonWasm(path string) []byte {
	file, err := os.Open(path)
	if err != nil {
		return nil
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Size() != pythonWasmBytes {
		return nil
	}
	code := make([]byte, pythonWasmBytes)
	if _, err := io.ReadFull(file, code); err != nil || fmt.Sprintf("%x", sha256.Sum256(code)) != pythonWasmDigest {
		return nil
	}
	return code
}

func pythonWasm(ctx context.Context, archive *zip.Reader, dir string) ([]byte, error) {
	path := filepath.Join(dir, "python.wasm")
	if dir != "" {
		if code := cachedPythonWasm(path); code != nil {
			return code, nil
		}
	}
	file, err := archive.Open("python.wasm")
	if err != nil {
		return nil, err
	}
	defer file.Close()
	reader := bufio.NewReader(file)
	var code bytes.Buffer
	code.Grow(8 << 20)
	if _, err := io.CopyN(&code, reader, 8); err != nil {
		return nil, err
	}
	for {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		section, err := reader.ReadByte()
		if err == io.EOF {
			if dir != "" && code.Len() == pythonWasmBytes && fmt.Sprintf("%x", sha256.Sum256(code.Bytes())) == pythonWasmDigest {
				_ = writeNativeCacheFileWithoutSync(path, code.Bytes())
			}
			return code.Bytes(), nil
		}
		if err != nil {
			return nil, err
		}
		size, err := binary.ReadUvarint(reader)
		if err != nil {
			return nil, err
		}
		var dst io.Writer = io.Discard
		if section != 0 {
			code.WriteByte(section)
			code.Write(binary.AppendUvarint(nil, size))
			dst = &code
		}
		if _, err := io.CopyN(dst, reader, int64(size)); err != nil {
			return nil, err
		}
	}
}

func (vm *pythonVM) compile(ctx context.Context, d *Downloader) error {
	file, err := d.openPython()
	if err != nil {
		d.python.ready.Store(false)
		return err
	}
	vm.file = file
	defer func() {
		if vm.runtime == nil {
			vm.release()
		}
	}()
	archive, err := zip.NewReader(file, pythonBytes)
	if err != nil {
		return err
	}
	code, err := pythonWasm(ctx, archive, d.pythonCacheDir())
	if err != nil {
		return err
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	if dir := d.pythonCacheDir(); dir != "" && os.MkdirAll(dir, 0700) == nil {
		vm.cache, _ = wazero.NewCompilationCacheWithDir(dir)
	}
	err = vm.compileModule(ctx, code)
	if err != nil && vm.cache != nil && ctx.Err() == nil {
		vm.cache.Close(context.Background())
		vm.cache = nil
		err = vm.compileModule(ctx, code)
	}
	if err == nil {
		vm.archive = archive
	}
	return err
}

func (vm *pythonVM) compileModule(ctx context.Context, code []byte) error {
	config := wazero.NewRuntimeConfig().WithMemoryLimitPages(1536).WithCloseOnContextDone(true).WithDebugInfoEnabled(false)
	if vm.cache != nil {
		config = config.WithCompilationCache(vm.cache)
	}
	r := wazero.NewRuntimeWithConfig(ctx, config)
	if _, err := wasi_snapshot_preview1.Instantiate(ctx, r); err != nil {
		r.Close(ctx)
		return err
	}
	program, err := r.CompileModule(ctx, code)
	if err != nil {
		r.Close(ctx)
		return fmt.Errorf("无法加载 Python 运行环境：%w", err)
	}
	vm.runtime, vm.program = r, program
	return nil
}

func (vm *pythonVM) start(work context.Context, d *Downloader, useDependencies bool) (*pythonSession, error) {
	mounts := wazero.NewFSConfig().WithFSMount(vm.archive, "/")
	bridge := pythonInspectorBridge
	var paths []string
	if useDependencies {
		bridge = pythonBridge
		if !vm.dependenciesLoaded {
			wheels, _, err := d.readPythonDependencies(work, pythonBaseImportInventory(vm.archive), "")
			if work.Err() != nil {
				return nil, work.Err()
			}
			if err == nil {
				vm.dependencies = wheels
			}
			vm.dependenciesLoaded = true
		}
		for _, wheel := range vm.dependencies {
			mount := "/guo-deps/" + wheel.info.ID
			mounts = mounts.WithFSMount(wheel.archive, mount)
			paths = append(paths, mount)
		}
	}
	ctx, cancel := context.WithCancel(context.Background())
	in, input := io.Pipe()
	output, out := io.Pipe()
	lines := bufio.NewScanner(output)
	lines.Buffer(nil, 12<<20)
	s := &pythonSession{input: input, output: output, lines: lines, cancel: cancel, done: make(chan struct{})}
	config := wazero.NewModuleConfig().WithName("").WithFSConfig(mounts).
		WithArgs("python", "-B", "-S", "-u", "-c", bridge).WithEnv("PYTHONHOME", "/").
		WithRandSource(rand.Reader).WithSysWalltime().WithSysNanotime().WithStdin(in).WithStdout(out)
	if len(paths) > 0 {
		config = config.WithEnv("GUOAPP_PYTHON_DEPS", strings.Join(paths, ":"))
	}
	go func() {
		module, err := vm.runtime.InstantiateModule(ctx, vm.program, config)
		if module != nil {
			module.Close(ctx)
		}
		in.CloseWithError(err)
		out.CloseWithError(err)
		close(s.done)
	}()
	return s, nil
}

func (d *Downloader) callPython(ctx context.Context, owner *jsProvider, script []byte, method string, args []any, result any) error {
	if (owner == nil) != (method == "inspect") || owner == nil && len(args) != 0 {
		return errors.New("无效的 Python 预检请求")
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	finish := d.python.beginCall()
	defer finish()
	vm := &d.python.pythonVM
	timing, _ := ctx.Value(pythonDiscoveryKey{}).(*pythonDiscoveryTiming)
	started := time.Now()
	err := vm.acquireCall(ctx, method == "resolveMedia")
	if timing != nil {
		timing.queue += time.Since(started)
	}
	if owner == nil {
		markPythonImport(ctx, "queue")
	}
	if err != nil {
		return err
	}
	defer vm.unlock()
	if err := ctx.Err(); err != nil {
		return err
	}
	if !d.pythonRuntime().ready.Load() {
		return errPythonMissing
	}
	if owner != nil && (vm.session == nil || vm.session.owner != owner) {
		module := owner.module
		if module.compileFailed.Load() {
			return errModuleLoad
		}
		script, err = module.readPythonScript()
		if err != nil {
			module.compileErr = err
			module.compileFailed.Store(true)
			if module.onCompileError != nil {
				module.onCompileError(err)
			}
			return errModuleLoad
		}
	}
	if owner != nil {
		vm.stopInspector()
		vm.active.Store(owner)
	}
	if vm.runtime == nil {
		started = time.Now()
		err := vm.compile(ctx, d)
		if timing != nil {
			timing.compile += time.Since(started)
		}
		if owner == nil {
			markPythonImport(ctx, "compile")
		}
		if err != nil {
			vm.active.Store(nil)
			return err
		}
	}
	if vm.idle != nil {
		vm.idle.Stop()
	}
	if owner == nil {
		defer vm.scheduleIdleLocked(d.python.lowMemory.Load())
		return vm.inspectLocked(ctx, d, script, result)
	}
	defer func() {
		if vm.session == nil || vm.active.Load() == nil {
			vm.release()
			return
		}
		vm.scheduleIdleLocked(d.python.lowMemory.Load())
	}()
	request := map[string]any{"method": method, "args": args, "source": owner.module.manifest.ID}
	if vm.session != nil && vm.session.owner != owner {
		vm.stopSession()
	}
	if vm.session == nil {
		if timing != nil {
			timing.starting = time.Now()
			defer timing.finishStartup()
		}
		session, err := vm.start(ctx, d, true)
		if err != nil {
			return err
		}
		vm.session = session
	}
	s := vm.session
	loading := s.owner == nil
	if loading {
		request["script"] = string(script)
	}
	stop := context.AfterFunc(ctx, s.stop)
	err = s.exchange(ctx, owner, request, result)
	stopped := stop()
	if loading && err != nil || pythonSessionShouldStop(ctx, stopped, err) {
		vm.stopSession()
	} else if loading {
		s.owner = owner
	}
	if ctx.Err() != nil {
		return ctx.Err()
	}
	return err
}

func (s *pythonSession) exchange(ctx context.Context, owner *jsProvider, request any, result any) error {
	encoder := json.NewEncoder(s.input)
	fetches, operations := 0, 0
	for {
		if err := ctx.Err(); err != nil {
			return err
		}
		if err := encoder.Encode(request); err != nil {
			return fmt.Errorf("无法发送 Python 站源请求：%w", err)
		}
		if !s.lines.Scan() {
			if err := s.lines.Err(); err != nil {
				return fmt.Errorf("Python 运行异常：%w", err)
			}
			return errors.New("Python 站源意外退出")
		}
		var response struct {
			Fetch      *pythonRequest  `json:"fetch"`
			HostOp     *pythonHostOp   `json:"hostOp"`
			Result     json.RawMessage `json:"result"`
			Error      string          `json:"error"`
			ErrorCode  string          `json:"errorCode"`
			Dependency string          `json:"dependency"`
			Fatal      bool            `json:"fatal"`
		}
		if err := json.Unmarshal(s.lines.Bytes(), &response); err != nil {
			return errors.New("Python 站源返回格式无效")
		}
		if response.Error != "" {
			failure := pythonExecutionError(response.Error, response.ErrorCode, response.Dependency)
			kind, _, _ := strings.Cut(response.Error, ":")
			if response.Fatal || kind == "MemoryError" || kind == "SystemError" || kind == "RecursionError" {
				return failure
			}
			return &pythonBusinessError{cause: failure}
		}
		if response.HostOp != nil {
			if owner == nil {
				return errors.New("预检时不允许宿主运算")
			}
			if operations >= pythonHostOpLimit {
				return errors.New("Python 站源宿主运算次数过多")
			}
			operations++
			request = response.HostOp.run()
			continue
		}
		if len(s.lines.Bytes()) > 8<<20 {
			return errors.New("Python 站源返回数据过大")
		}
		if response.Fetch == nil {
			return json.Unmarshal(response.Result, result)
		}
		if owner == nil {
			return errors.New("预览时不允许站源访问网络")
		}
		if fetches >= 32 {
			return errors.New("Python 站源单次请求次数过多")
		}
		fetches++
		request = owner.pythonFetch(ctx, *response.Fetch)
	}
}
