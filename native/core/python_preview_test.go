package core

import (
	"context"
	"errors"
	"fmt"
	"sync/atomic"
	"testing"
	"testing/synctest"
)

func TestPythonPreviewCache(t *testing.T) {
	var c pythonPreviewCache
	var calls int
	run := func(ctx context.Context, script []byte) (pythonPreview, error) {
		calls++
		if len(script) == 0 {
			return pythonPreview{}, errPythonInspect
		}
		return pythonPreview{Name: string(script)}, nil
	}
	ctx := t.Context()
	for _, key := range []string{"a", "a", "b", "", ""} {
		v, err := c.inspect(ctx, []byte(key), run)
		if v.Name != key || (err != nil) != (key == "") {
			t.Fatal(v, err)
		}
	}
	if calls != 4 {
		t.Fatal(calls)
	}
	other := context.WithValue(ctx, pythonPreviewScopeKey{}, uint64(1))
	_, _ = c.inspect(other, []byte("a"), run)
	c.clear()
	_, _ = c.inspect(other, []byte("a"), run)
	if calls != 6 {
		t.Fatal("用户切换或清理后仍复用", calls)
	}
	for n := range pythonPreviewLimit + 3 {
		_, _ = c.inspect(ctx, []byte(fmt.Sprint(n)), run)
	}
	if len(c.entries) != pythonPreviewLimit || len(c.order) != pythonPreviewLimit {
		t.Fatal("预检缓存未限制数量")
	}
}

func TestPythonPreviewCoalescesAndCancels(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		var c pythonPreviewCache
		var calls atomic.Int32
		run := func(ctx context.Context, script []byte) (pythonPreview, error) {
			if calls.Add(1) == 1 {
				<-ctx.Done()
				return pythonPreview{}, ctx.Err()
			}
			return pythonPreview{Name: "ok"}, nil
		}
		request := func(ctx context.Context) <-chan error {
			done := make(chan error, 1)
			go func() { _, err := c.inspect(ctx, []byte("same"), run); done <- err }()
			return done
		}
		ctx, cancel := context.WithCancel(t.Context())
		defer cancel()
		first := request(ctx)
		synctest.Wait()
		wait, stop := context.WithCancel(t.Context())
		second := request(wait)
		third := request(t.Context())
		synctest.Wait()
		stop()
		if !errors.Is(<-second, context.Canceled) || calls.Load() != 1 {
			t.Fatal("等待者未独立取消或重复解析")
		}
		cancel()
		if !errors.Is(<-first, context.Canceled) || <-third != nil || calls.Load() != 2 {
			t.Fatal("首个调用取消后无法重新预检")
		}
	})
}
