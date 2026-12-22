//go:build !ios

package core

import (
	"archive/zip"
	"bufio"
	"bytes"
	"context"
	"crypto/rand"
	_ "embed"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/tetratelabs/wazero"
	"github.com/tetratelabs/wazero/imports/wasi_snapshot_preview1"
)

//go:embed python_spider.py
var pythonBridge string

type pythonVM struct {
	once    sync.Once
	gate    chan struct{}
	queueMu sync.Mutex
	waiting int
	resume  chan struct{}
	active  atomic.Pointer[jsProvider]
	runtime wazero.Runtime
	program wazero.CompiledModule
	archive *zip.Reader
	file    *os.File
	cache   wazero.CompilationCache
	session *pythonSession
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
	if owner == nil || owner.module.manifest.ID == source || !vm.active.CompareAndSwap(owner, nil) {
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
	vm.stopSession()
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
	message string
}

func (err *pythonBusinessError) Error() string { return err.message }

func pythonSessionShouldStop(ctx context.Context, afterFuncStopped bool, err error) bool {
	var businessErr *pythonBusinessError
	return !afterFuncStopped || ctx.Err() != nil || err != nil && !errors.As(err, &businessErr)
}

func (vm *pythonVM) scheduleIdleLocked() {
	delay := 3 * time.Minute
	if owner := vm.active.Load(); owner != nil && owner.module.pythonRuntime != nil && owner.module.pythonRuntime.lowMemory.Load() {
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

func (s *pythonSession) stop() {
	s.cancel()
	s.input.Close()
	s.output.Close()
}

func pythonWasm(archive *zip.Reader) ([]byte, error) {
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
		section, err := reader.ReadByte()
		if err == io.EOF {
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
	code, err := pythonWasm(archive)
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

func (vm *pythonVM) start() *pythonSession {
	ctx, cancel := context.WithCancel(context.Background())
	in, input := io.Pipe()
	output, out := io.Pipe()
	lines := bufio.NewScanner(output)
	lines.Buffer(nil, 12<<20)
	s := &pythonSession{input: input, output: output, lines: lines, cancel: cancel, done: make(chan struct{})}
	config := wazero.NewModuleConfig().WithName("").WithFS(vm.archive).
		WithArgs("python", "-B", "-S", "-u", "-c", pythonBridge).WithEnv("PYTHONHOME", "/").
		WithRandSource(rand.Reader).WithSysWalltime().WithSysNanotime().WithStdin(in).WithStdout(out)
	go func() {
		module, err := vm.runtime.InstantiateModule(ctx, vm.program, config)
		if module != nil {
			module.Close(ctx)
		}
		in.CloseWithError(err)
		out.CloseWithError(err)
		close(s.done)
	}()
	return s
}

func (d *Downloader) callPython(ctx context.Context, owner *jsProvider, script []byte, method string, args []any, result any) error {
	vm := &d.python.pythonVM
	if err := vm.acquireCall(ctx, method == "resolveMedia"); err != nil {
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
		var err error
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
	vm.active.Store(owner)
	if vm.runtime == nil {
		if err := vm.compile(ctx, d); err != nil {
			vm.active.Store(nil)
			return err
		}
	}
	if vm.idle != nil {
		vm.idle.Stop()
	}
	defer func() {
		if owner == nil || vm.session == nil || vm.active.Load() == nil {
			vm.release()
			return
		}
		vm.scheduleIdleLocked()
	}()
	request := map[string]any{"method": method, "args": args}
	if owner != nil {
		request["source"] = owner.module.manifest.ID
	}
	if vm.session != nil && vm.session.owner != nil && vm.session.owner != owner {
		vm.stopSession()
	}
	if vm.session == nil {
		vm.session = vm.start()
	}
	s := vm.session
	loading := s.owner == nil
	if loading {
		request["script"] = string(script)
	}
	stop := context.AfterFunc(ctx, s.stop)
	err := s.exchange(ctx, owner, request, result)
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
			Fetch  *pythonRequest  `json:"fetch"`
			HostOp *pythonHostOp   `json:"hostOp"`
			Result json.RawMessage `json:"result"`
			Error  string          `json:"error"`
			Fatal  bool            `json:"fatal"`
		}
		if err := json.Unmarshal(s.lines.Bytes(), &response); err != nil {
			return errors.New("Python 站源返回格式无效")
		}
		if response.Error != "" {
			message := "Python 站源：" + Truncate(response.Error, 512)
			kind, _, _ := strings.Cut(response.Error, ":")
			if response.Fatal || kind == "MemoryError" || kind == "SystemError" || kind == "RecursionError" {
				return errors.New(message)
			}
			return &pythonBusinessError{message: message}
		}
		if response.HostOp != nil {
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
