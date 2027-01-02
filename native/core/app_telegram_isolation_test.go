package core

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"
)

func TestTelegramVideoChunkDiskHit(t *testing.T) {
	manager := telegramTestManager(t)
	cache := manager.media
	payload := []byte("public-video")
	var calls atomic.Int32
	cache.fetch = func(context.Context, *telegramMediaAsset, int64, int) ([]byte, error) {
		calls.Add(1)
		return payload, nil
	}
	load := func() *telegramMediaAsset {
		t.Helper()
		key, _, err := cache.register(t.Context(), "public-disk-video", telegramMediaAsset{size: int64(len(payload)), mime: "video/mp4"})
		if err != nil {
			t.Fatal(err)
		}
		asset, _ := cache.asset(key)
		return asset
	}
	asset := load()
	if data, err := cache.block(t.Context(), asset, 0); err != nil || !bytes.Equal(data, payload) {
		t.Fatalf("initial block=%q err=%v", data, err)
	}
	file := filepath.Join(cache.directory, asset.diskKey+"-0.chunk")
	stamp := time.Unix(100, 0)
	if err := os.Chtimes(file, stamp, stamp); err != nil {
		t.Fatal(err)
	}
	cache.clearMemory()
	asset = load()
	cache.diskMu.RLock()
	data, err := cache.block(t.Context(), asset, 0)
	cache.diskMu.RUnlock()
	if err != nil || !bytes.Equal(data, payload) || calls.Load() != 1 {
		t.Fatalf("disk block=%q calls=%d err=%v", data, calls.Load(), err)
	}
	info, err := os.Stat(file)
	if err != nil || !info.ModTime().Equal(stamp) {
		t.Fatalf("disk read changed cache metadata: info=%v err=%v", info, err)
	}
}

func TestTelegramVideoChunkDiskPrivacy(t *testing.T) {
	for _, scope := range []string{"private", "vault", "incognito-registration", "incognito-runtime", "private-request", "incognito-request"} {
		t.Run(scope, func(t *testing.T) {
			manager := telegramTestManager(t)
			cache := manager.media
			if scope == "incognito-registration" {
				manager.engine.downloader.incognito.Store("all")
			}
			key, _, err := cache.register(t.Context(), scope, telegramMediaAsset{private: scope == "private", size: 32, mime: "video/mp4"})
			if err != nil {
				t.Fatal(err)
			}
			asset, _ := cache.asset(key)
			if scope == "vault" {
				asset.vault = true
			}
			if scope == "incognito-runtime" {
				manager.engine.downloader.incognito.Store("all")
			}
			ctx := t.Context()
			if scope == "private-request" {
				ctx = context.WithValue(ctx, telegramPrivateContextKey{}, true)
			}
			if scope == "incognito-request" {
				ctx = context.WithValue(ctx, nativeIncognitoKey{}, "all")
			}
			cache.fetch = func(context.Context, *telegramMediaAsset, int64, int) ([]byte, error) {
				return []byte("network"), nil
			}
			if _, err := cache.block(ctx, asset, 0); err != nil {
				t.Fatal(err)
			}
			if _, err := os.Stat(cache.directory); !os.IsNotExist(err) {
				t.Fatalf("private read created disk cache: %v", err)
			}
			file := filepath.Join(cache.directory, fmt.Sprintf("%s-%d.chunk", asset.diskKey, telegramChunkSize))
			if err := telegramPrivateWrite(file, []byte("disk")); err != nil {
				t.Fatal(err)
			}
			if data, err := cache.block(ctx, asset, telegramChunkSize); err != nil || string(data) != "network" {
				t.Fatalf("private read used disk: data=%q err=%v", data, err)
			}
			if data, err := os.ReadFile(file); err != nil || string(data) != "disk" {
				t.Fatalf("private read overwrote disk: data=%q err=%v", data, err)
			}
		})
	}
}

func TestTelegramDiskQuotaAndPruneThreshold(t *testing.T) {
	cache := telegramTestManager(t).media
	for index, name := range []string{"old.blob", "middle.chunk", "new.chunk"} {
		file := filepath.Join(cache.directory, name)
		if err := telegramPrivateWrite(file, nil); err != nil {
			t.Fatal(err)
		}
		if err := os.Truncate(file, 100<<20); err != nil {
			t.Fatal(err)
		}
		stamp := time.Unix(int64(index+1), 0)
		if err := os.Chtimes(file, stamp, stamp); err != nil {
			t.Fatal(err)
		}
	}
	for index := range 31 {
		if err := cache.writeDisk(t.Context(), filepath.Join(cache.directory, fmt.Sprintf("%d.chunk", index)), []byte{1}); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := os.Stat(filepath.Join(cache.directory, "old.blob")); err != nil {
		t.Fatalf("small writes pruned disk too early: %v", err)
	}
	if err := cache.writeDisk(t.Context(), filepath.Join(cache.directory, "threshold.chunk"), []byte{1}); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(cache.directory, "old.blob")); !os.IsNotExist(err) {
		t.Fatalf("shared blob/chunk quota did not evict oldest: %v", err)
	}
	if cache.diskWriteBytes != 0 || cache.diskWriteCount != 0 {
		t.Fatal("pruning did not reset write counters")
	}
	if err := cache.clear(); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(cache.directory); !os.IsNotExist(err) {
		t.Fatalf("clear retained disk cache: %v", err)
	}
}

func TestTelegramMediaConcurrencyPoolsAreIndependent(t *testing.T) {
	for _, image := range []bool{false, true} {
		t.Run(fmt.Sprint(image), func(t *testing.T) {
			cache := telegramTestManager(t).media
			blocked := cache.imageGate
			if image {
				blocked = cache.videoGate
			}
			for range cap(blocked) {
				blocked <- struct{}{}
			}
			defer func() {
				for range cap(blocked) {
					<-blocked
				}
			}()
			cache.fetch = func(context.Context, *telegramMediaAsset, int64, int) ([]byte, error) {
				return []byte("media"), nil
			}
			key, _, err := cache.register(t.Context(), "separate-pool", telegramMediaAsset{image: image, size: 5})
			if err != nil {
				t.Fatal(err)
			}
			asset, _ := cache.asset(key)
			ctx, cancel := context.WithTimeout(t.Context(), time.Second)
			defer cancel()
			if _, err := cache.block(ctx, asset, 0); err != nil {
				t.Fatalf("other media pool blocked request: %v", err)
			}
			if cap(cache.videoGate) != 6 || cap(cache.imageGate) != 4 || !image && cap(asset.gate) != 3 {
				t.Fatal("incorrect media concurrency budget")
			}
		})
	}
}

func TestTelegramReadCapacityIsIsolated(t *testing.T) {
	engine := &nativeEngine{}
	for index := range 22 {
		action := "detail"
		if index < 6 {
			action = []string{"tgDialogs", "tgChannelSnapshots", "tgMessages", "tgMessagesByIds"}[index%4]
		}
		_, finish, err := engine.beginRead(t.Context(), nativeInput{Action: action, Session: fmt.Sprint(index), Sequence: 1})
		if err != nil {
			t.Fatalf("read %d (%s): %v", index, action, err)
		}
		defer finish()
	}
	for _, action := range []string{"detail", "tgMessages"} {
		if _, finish, err := engine.beginRead(t.Context(), nativeInput{Action: action, Session: action, Sequence: 1}); err == nil {
			finish()
			t.Fatalf("exceeded %s read budget", action)
		}
	}
	if engine.readCount != 16 || engine.telegramReadCount != 6 {
		t.Fatalf("read budgets: standard=%d telegram=%d", engine.readCount, engine.telegramReadCount)
	}
}

func TestStreamLoopbackHealthCache(t *testing.T) {
	stream, err := newNativeStreamServer(&Downloader{})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = stream.server.Close() })
	original := stream.server
	client := &http.Client{Timeout: time.Second}
	response, err := client.Get(stream.address)
	if err != nil {
		t.Fatal(err)
	}
	_ = response.Body.Close()
	if err := original.Close(); err != nil {
		t.Fatal(err)
	}
	if err := stream.ensureLoopback(t.Context()); err != nil {
		t.Fatalf("recently verified listener was probed again: %v", err)
	}
	stream.listenerMu.Lock()
	currentServer := stream.server
	stream.listenerMu.Unlock()
	if currentServer != original {
		t.Fatal("recently verified listener was restarted")
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if err := stream.ensureLoopback(ctx); !errors.Is(err, context.Canceled) {
		t.Fatalf("cached health ignored canceled context: %v", err)
	}
	stream.invalidateLoopbackHealth()
	stream.listenerMu.Lock()
	verified := stream.loopbackVerifiedAt
	stream.listenerMu.Unlock()
	if !verified.IsZero() {
		t.Fatal("health invalidation retained timestamp")
	}
	if err := stream.ensureLoopback(t.Context()); err != nil {
		t.Fatalf("invalidated listener was not probed: %v", err)
	}
	stream.listenerMu.Lock()
	verified = stream.loopbackVerifiedAt
	currentServer = stream.server
	stream.listenerMu.Unlock()
	if currentServer == original || verified.IsZero() || currentServer == nil {
		t.Fatal("restarted listener was not verified")
	}
	original = currentServer
	response, err = client.Get(stream.address)
	if err != nil {
		t.Fatal(err)
	}
	_ = response.Body.Close()
	if err := original.Close(); err != nil {
		t.Fatal(err)
	}
	stream.listenerMu.Lock()
	stream.loopbackVerifiedAt = time.Now().Add(-6 * time.Second)
	stream.listenerMu.Unlock()
	if err := stream.ensureLoopback(t.Context()); err != nil {
		t.Fatalf("expired health was not probed: %v", err)
	}
	stream.listenerMu.Lock()
	currentServer = stream.server
	stream.listenerMu.Unlock()
	if currentServer == original {
		t.Fatal("expired health did not restart listener")
	}
}

func TestTelegramCorruptChunkFallsBackToNetwork(t *testing.T) {
	for _, damaged := range []string{"empty", "short", "oversize", "directory"} {
		t.Run(damaged, func(t *testing.T) {
			cache := telegramTestManager(t).media
			key, _, err := cache.register(t.Context(), damaged, telegramMediaAsset{size: 2 * telegramChunkSize})
			if err != nil {
				t.Fatal(err)
			}
			asset, _ := cache.asset(key)
			file := filepath.Join(cache.directory, asset.diskKey+"-0.chunk")
			data := []byte{}
			switch damaged {
			case "short":
				data = []byte("broken")
			case "oversize":
				data = make([]byte, telegramChunkSize+1)
			}
			if damaged == "directory" {
				err = os.MkdirAll(file, 0700)
			} else {
				err = telegramPrivateWrite(file, data)
			}
			if err != nil {
				t.Fatal(err)
			}
			payload := bytes.Repeat([]byte{7}, telegramChunkSize)
			var calls atomic.Int32
			cache.fetch = func(context.Context, *telegramMediaAsset, int64, int) ([]byte, error) {
				calls.Add(1)
				return payload, nil
			}
			if got, err := cache.block(t.Context(), asset, 0); err != nil || !bytes.Equal(got, payload) {
				t.Fatalf("fallback length=%d err=%v", len(got), err)
			}
			if got, err := os.ReadFile(file); err != nil || !bytes.Equal(got, payload) {
				t.Fatalf("cache repair length=%d err=%v", len(got), err)
			}
			if _, err := cache.block(t.Context(), asset, 0); err != nil || calls.Load() != 1 {
				t.Fatalf("repaired block fetched again: calls=%d err=%v", calls.Load(), err)
			}
		})
	}
}

func TestTelegramChunkDiskWriteFailureKeepsPlayback(t *testing.T) {
	cache := telegramTestManager(t).media
	key, _, err := cache.register(t.Context(), "write-failure", telegramMediaAsset{size: 7})
	if err != nil {
		t.Fatal(err)
	}
	asset, _ := cache.asset(key)
	if err := os.WriteFile(cache.directory, []byte("not a directory"), 0600); err != nil {
		t.Fatal(err)
	}
	var calls atomic.Int32
	cache.fetch = func(context.Context, *telegramMediaAsset, int64, int) ([]byte, error) {
		calls.Add(1)
		return []byte("network"), nil
	}
	for range 2 {
		if got, err := cache.block(t.Context(), asset, 0); err != nil || string(got) != "network" {
			t.Fatalf("write failure interrupted playback: data=%q err=%v", got, err)
		}
	}
	if calls.Load() != 1 {
		t.Fatalf("network calls=%d", calls.Load())
	}
}

func TestTelegramPrefetchMediaHeadTailAndPrivacy(t *testing.T) {
	for _, scope := range []string{"public", "private", "vault", "incognito", "private-request", "incognito-request", "non-mp4", "small"} {
		t.Run(scope, func(t *testing.T) {
			cache := telegramTestManager(t).media
			size := int64(3*telegramChunkSize + 17)
			mime := "video/mp4"
			if scope == "non-mp4" {
				mime = "video/webm"
			}
			if scope == "small" {
				size = 17
			}
			key, _, err := cache.register(t.Context(), scope, telegramMediaAsset{size: size, mime: mime, private: scope == "private"})
			if err != nil {
				t.Fatal(err)
			}
			asset, _ := cache.asset(key)
			asset.vault = scope == "vault"
			if scope == "incognito" {
				cache.manager.engine.downloader.incognito.Store("all")
			}
			ctx := t.Context()
			if scope == "private-request" {
				ctx = context.WithValue(ctx, telegramPrivateContextKey{}, true)
			}
			if scope == "incognito-request" {
				ctx = context.WithValue(ctx, nativeIncognitoKey{}, "all")
			}
			offsets := make(chan int64, 4)
			cache.fetch = func(ctx context.Context, _ *telegramMediaAsset, offset int64, limit int) ([]byte, error) {
				offsets <- offset
				return bytes.Repeat([]byte{9}, int(min(int64(limit), size-offset))), nil
			}
			request, cancel := context.WithCancel(ctx)
			if err := cache.prefetchMedia(request, key); err != nil {
				t.Fatal(err)
			}
			cancel()
			want := []int64{0}
			if mime == "video/mp4" && size > telegramChunkSize {
				want = append(want, 3*telegramChunkSize)
			}
			for _, offset := range want {
				select {
				case got := <-offsets:
					if got != offset {
						t.Fatalf("offset=%d want=%d", got, offset)
					}
				case <-time.After(3 * time.Second):
					t.Fatal("prefetch did not outlive dispatch")
				}
			}
			deadline := time.Now().Add(3 * time.Second)
			for {
				_, ok := cache.cached(fmt.Sprintf("%s:%d", key, want[len(want)-1]))
				if ok {
					break
				}
				if time.Now().After(deadline) {
					t.Fatal("prefetch did not reach memory cache")
				}
				time.Sleep(time.Millisecond)
			}
			entries, err := os.ReadDir(cache.directory)
			public := scope == "public" || scope == "non-mp4" || scope == "small"
			if public && (err != nil || len(entries) != len(want)) {
				t.Fatalf("public disk entries=%d err=%v", len(entries), err)
			}
			if !public && !os.IsNotExist(err) {
				t.Fatalf("private prefetch wrote disk: %v", err)
			}
			if cache.manager.engine.readCount != 0 || cache.manager.engine.telegramReadCount != 0 {
				t.Fatal("prefetch occupied read capacity")
			}
		})
	}
}

func TestTelegramPrefetchMediaCancelsPrevious(t *testing.T) {
	for _, operation := range []string{"replace", "cancel", "clear", "clear-private"} {
		t.Run(operation, func(t *testing.T) {
			cache := telegramTestManager(t).media
			key, _, err := cache.register(t.Context(), "old", telegramMediaAsset{private: true, size: telegramChunkSize * 4, mime: "video/mp4"})
			if err != nil {
				t.Fatal(err)
			}
			next, _, err := cache.register(t.Context(), "next", telegramMediaAsset{private: true, size: 4})
			if err != nil {
				t.Fatal(err)
			}
			started, canceled, replacement := make(chan struct{}), make(chan struct{}), make(chan struct{})
			cache.fetch = func(ctx context.Context, asset *telegramMediaAsset, offset int64, _ int) ([]byte, error) {
				if asset.key == key {
					if offset != 0 {
						t.Error("canceled source fetched tail")
					}
					close(started)
					<-ctx.Done()
					close(canceled)
					return nil, ctx.Err()
				}
				close(replacement)
				return []byte("next"), nil
			}
			if err := cache.prefetchMedia(t.Context(), key); err != nil {
				t.Fatal(err)
			}
			select {
			case <-started:
			case <-time.After(3 * time.Second):
				t.Fatal("old prefetch did not start")
			}
			switch operation {
			case "replace":
				err = cache.prefetchMedia(t.Context(), next)
			case "cancel":
				err = cache.prefetchMedia(t.Context(), "")
			case "clear":
				cache.clearMemory()
			case "clear-private":
				cache.clearPrivate(nil)
			}
			if err != nil {
				t.Fatal(err)
			}
			select {
			case <-canceled:
			case <-time.After(3 * time.Second):
				t.Fatal("old prefetch was not canceled")
			}
			if operation == "replace" {
				select {
				case <-replacement:
				case <-time.After(3 * time.Second):
					t.Fatal("replacement prefetch did not start")
				}
			}
			telegramEventually(t, func() bool {
				cache.mu.Lock()
				defer cache.mu.Unlock()
				return len(cache.flights) == 0 && len(cache.prefetchGate) == 0
			})
			if _, ok := cache.cached(key + ":0"); ok {
				t.Fatal("canceled data reached memory")
			}
		})
	}
}

func TestTelegramPrefetchMediaDispatch(t *testing.T) {
	manager := telegramTestManager(t)
	nativeState.Lock()
	previous := nativeState.engine
	nativeState.engine = manager.engine
	nativeState.Unlock()
	t.Cleanup(func() {
		nativeState.Lock()
		nativeState.engine = previous
		nativeState.Unlock()
	})
	key, _, err := manager.media.register(t.Context(), "dispatch", telegramMediaAsset{private: true, size: 4})
	if err != nil {
		t.Fatal(err)
	}
	started, canceled := make(chan struct{}), make(chan struct{})
	manager.media.fetch = func(ctx context.Context, _ *telegramMediaAsset, _ int64, _ int) ([]byte, error) {
		close(started)
		<-ctx.Done()
		close(canceled)
		return nil, ctx.Err()
	}
	if result, err := nativeDispatch(nativeInput{Action: "tgPrefetchMedia", MediaKey: key}); err != nil || result != true {
		t.Fatalf("dispatch=%v err=%v", result, err)
	}
	select {
	case <-started:
	case <-time.After(3 * time.Second):
		t.Fatal("dispatch did not start background prefetch")
	}
	if result, err := nativeDispatch(nativeInput{Action: "tgPrefetchMedia"}); err != nil || result != true {
		t.Fatalf("cancel dispatch=%v err=%v", result, err)
	}
	select {
	case <-canceled:
	case <-time.After(3 * time.Second):
		t.Fatal("empty dispatch did not cancel prefetch")
	}
	if manager.engine.readCount != 0 || manager.engine.telegramReadCount != 0 {
		t.Fatal("dispatch occupied read capacity")
	}
	telegramEventually(t, func() bool {
		manager.media.mu.Lock()
		defer manager.media.mu.Unlock()
		return len(manager.media.flights) == 0 && len(manager.media.prefetchGate) == 0
	})
}

func TestTelegramImageCorruptAndWriteFailureFallback(t *testing.T) {
	cache := telegramTestManager(t).media
	payload := []byte("valid-image")
	key, _, err := cache.register(t.Context(), "corrupt-img", telegramMediaAsset{image: true, size: int64(len(payload)), mime: "image/jpeg"})
	if err != nil {
		t.Fatal(err)
	}
	asset, _ := cache.asset(key)
	file := filepath.Join(cache.directory, asset.diskKey+".blob")
	if err := telegramPrivateWrite(file, []byte("bad")); err != nil {
		t.Fatal(err)
	}
	var calls atomic.Int32
	cache.fetch = func(context.Context, *telegramMediaAsset, int64, int) ([]byte, error) {
		calls.Add(1)
		return payload, nil
	}
	if got, err := cache.image(t.Context(), asset); err != nil || !bytes.Equal(got, payload) {
		t.Fatalf("corrupt image fallback=%q err=%v", got, err)
	}
	if got, err := os.ReadFile(file); err != nil || !bytes.Equal(got, payload) {
		t.Fatalf("repaired image=%q err=%v", got, err)
	}
	cache2 := telegramTestManager(t).media
	key2, _, err := cache2.register(t.Context(), "ro-img", telegramMediaAsset{image: true, size: int64(len(payload)), mime: "image/jpeg"})
	if err != nil {
		t.Fatal(err)
	}
	asset2, _ := cache2.asset(key2)
	if err := os.WriteFile(cache2.directory, []byte("file"), 0600); err != nil {
		t.Fatal(err)
	}
	cache2.fetch = func(context.Context, *telegramMediaAsset, int64, int) ([]byte, error) {
		return payload, nil
	}
	if got, err := cache2.image(t.Context(), asset2); err != nil || !bytes.Equal(got, payload) {
		t.Fatalf("image write failure broke response: got=%q err=%v", got, err)
	}
}
