//go:build !ios

package core

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"io"
	"strings"
	"testing"
	"testing/synctest"
	"time"
)

func TestPythonInspectorIsolation(t *testing.T) {
	e := pythonTestEngine(t)
	d, ctx := e.downloader, t.Context()
	r := &d.python
	if err := d.callPython(ctx, nil, nil, "categories", nil, nil); err == nil || r.gate != nil {
		t.Fatal("预检入口允许执行站源方法")
	}
	p := pythonTestProvider(t, d, testPythonSpider+`
    def homeContent(self, flag):
        self.calls += 1
        return {'class':[{'type_id':self.calls,'type_name':'ok'}]}
`)
	if _, err := p.Categories(ctx, false); err != nil {
		t.Fatal(err)
	}
	provider := r.session
	p.module.pythonPlaying.Add(1)
	defer p.module.pythonPlaying.Add(-1)
	inspect := func(ctx context.Context, name string) {
		t.Helper()
		script := "raise Exception('not executed')\nimport " + name + "\n" + minimalPythonSpider +
			"    def getName(self): return '" + name + "'\n    def extra(self):\n        match name:\n            case _: pass\n"
		preview, err := d.previewPython(ctx, []byte(script))
		if err != nil || preview.Name != name || preview.Search ||
			preview.Requirements == nil || len(preview.Requirements.Imports) != 1 || preview.Requirements.Imports[0].Name != name {
			t.Fatal(preview, err)
		}
		if r.session != provider || r.active.Load() != p {
			t.Fatal("预检替换了播放会话")
		}
	}
	inspect(ctx, "first")
	first := r.inspector.session
	for _, tc := range []struct{ script, want string }{
		{"import broken\nclass Spider(:", "SyntaxError"},
		{"import broken\n" + minimalPythonSpider + "return 1", "SyntaxError"},
		{"import broken\nclass Other: pass", "未找到 Spider"},
	} {
		var preview pythonPreview
		err := d.callPython(ctx, nil, []byte(tc.script), "inspect", nil, &preview)
		var business *pythonBusinessError
		if !errors.As(err, &business) || !strings.Contains(err.Error(), tc.want) || r.inspector.session != first {
			t.Fatalf("脚本错误关闭了预检会话或未正确报告：%v", err)
		}
	}
	inspect(ctx, "second")
	if first == nil || first == provider || r.inspector.session != first || first.owner != nil || r.inspector.checks != 5 {
		t.Fatal("预检会话未隔离复用")
	}
	other := context.WithValue(ctx, pythonPreviewScopeKey{}, uint64(2))
	inspect(other, "second")
	if r.inspector.session == first || r.inspector.session == nil {
		t.Fatal("切换用户后复用了旧预检会话")
	}
	for i := range pythonInspectorLimit - 1 {
		inspect(other, fmt.Sprintf("example%d", i))
	}
	if r.inspector.session != nil {
		t.Fatal("预检次数达到上限后未清理")
	}
	r.lowMemory.Store(true)
	inspect(other, "low")
	if r.inspector.session != nil {
		t.Fatal("低内存设备保留了第二个解释器")
	}
	items, err := p.Categories(ctx, false)
	if err != nil || len(items) != 1 || items[0].ID != "2" {
		t.Fatal("播放会话状态丢失", items, err)
	}
}

func TestPythonPrecompileYieldsToPlayback(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		d := &Downloader{}
		r := &d.python
		r.ready.Store(true)
		if err := r.acquire(t.Context()); err != nil {
			t.Fatal(err)
		}
		defer r.unlock()
		d.warmPython()
		warmup := r.warmup
		if warmup == nil {
			t.Fatal("未安排预热")
		}
		ctx, cancel := context.WithCancel(t.Context())
		defer cancel()
		result := make(chan error, 1)
		go func() { result <- d.callPython(ctx, &jsProvider{}, nil, "resolveMedia", nil, nil) }()
		synctest.Wait()
		select {
		case <-warmup.done:
		default:
			t.Fatal("播放请求未取消排队中的预热")
		}
		d.warmPython()
		if r.warmup != nil || !r.ready.Load() {
			t.Fatal("播放等待期间仍安排了预热")
		}
		cancel()
		if err := <-result; !errors.Is(err, context.Canceled) {
			t.Fatal(err)
		}
	})
}

func TestPythonInspectorIdleAndCancellation(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		d := &Downloader{}
		vm := &d.python.pythonVM
		r, w := io.Pipe()
		out, send := io.Pipe()
		defer send.Close()
		defer r.Close()
		s := &pythonSession{input: w, output: out, lines: bufio.NewScanner(out), cancel: func() {}, done: make(chan struct{})}
		close(s.done)
		if err := vm.acquire(t.Context()); err != nil {
			t.Fatal(err)
		}
		vm.inspector.session = s
		vm.scheduleInspectorIdleLocked()
		vm.unlock()
		time.Sleep(pythonInspectorIdle - time.Second)
		if err := vm.acquire(t.Context()); err != nil {
			t.Fatal(err)
		}
		if vm.inspector.session != s {
			t.Fatal("提前释放")
		}
		vm.unlock()
		time.Sleep(2 * time.Second)
		synctest.Wait()
		if err := vm.acquire(t.Context()); err != nil {
			t.Fatal(err)
		}
		defer vm.unlock()
		if vm.inspector.session != nil || vm.inspector.idle != nil {
			t.Fatal("空闲后未释放预检会话")
		}
		in, writer := io.Pipe()
		defer in.Close()
		output, reply := io.Pipe()
		defer reply.Close()
		vm.inspector.session = &pythonSession{input: writer, output: output, lines: bufio.NewScanner(output), cancel: func() {}, done: s.done}
		ctx, cancel := context.WithCancel(t.Context())
		go func() { _, _ = bufio.NewReader(in).ReadString('\n'); cancel() }()
		err := vm.inspectLocked(ctx, d, nil, nil)
		if !errors.Is(err, context.Canceled) || vm.inspector.session != nil {
			t.Fatal("取消后未销毁预检会话", err)
		}
	})
}

func TestPythonInspectorForbidsHostAccess(t *testing.T) {
	for _, line := range []string{`{"hostOp":{"op":"crc32","data":""}}`, `{"fetch":{"method":"GET"}}`} {
		in, out := io.Pipe()
		go func() { _, _ = io.Copy(io.Discard, in) }()
		s := &pythonSession{input: out, lines: bufio.NewScanner(strings.NewReader(line))}
		err := s.exchange(t.Context(), nil, nil, nil)
		out.Close()
		in.Close()
		if err == nil || !strings.Contains(err.Error(), "不允许") {
			t.Fatal(line, err)
		}
	}
}
