package core

import (
	"context"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"strconv"
	"sync/atomic"
	"testing"
	"time"
)

func TestTelegramMP4StartupPrefetchesTailBeforeHeadCompletes(t *testing.T) {
	manager := telegramTestManager(t)
	tailReady := make(chan int64, 3)
	manager.media.fetch = func(ctx context.Context, asset *telegramMediaAsset, offset int64, limit int) ([]byte, error) {
		if offset == telegramChunkSize || offset == 4*telegramChunkSize || offset == 5*telegramChunkSize {
			select {
			case tailReady <- offset:
			default:
			}
		}
		if offset == 0 {
			ready := map[int64]bool{}
			for len(ready) < 3 {
				select {
				case offset := <-tailReady:
					ready[offset] = true
				case <-ctx.Done():
					return nil, ctx.Err()
				}
			}
		}
		return make([]byte, limit), nil
	}
	key, _, err := manager.media.register(context.Background(), "mp4-startup", telegramMediaAsset{
		size: 6 * telegramChunkSize, name: "video.mp4", mime: "video/mp4",
	})
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	request := httptest.NewRequest(http.MethodGet, "/tg/"+key, nil).WithContext(ctx)
	request.RemoteAddr = "127.0.0.1:12345"
	request.Header.Set("Range", "bytes=0-"+strconv.Itoa(6*telegramChunkSize-1))
	response := httptest.NewRecorder()
	manager.media.serve(response, request, key)
	if response.Code != http.StatusPartialContent || response.Body.Len() != 6*telegramChunkSize {
		t.Fatalf("startup did not fetch head and tail concurrently: status=%d bytes=%d", response.Code, response.Body.Len())
	}
}

func TestTelegramMediaReadAheadCancelsOnSeekAndRequestEnd(t *testing.T) {
	manager := telegramTestManager(t)
	started := make(chan int64, 8)
	canceled := make(chan int64, 8)
	manager.media.fetch = func(ctx context.Context, asset *telegramMediaAsset, offset int64, limit int) ([]byte, error) {
		if offset == 0 || offset == 4*telegramChunkSize {
			return make([]byte, limit), nil
		}
		started <- offset
		<-ctx.Done()
		canceled <- offset
		return nil, ctx.Err()
	}
	key, _, err := manager.media.register(context.Background(), "read-ahead-seek", telegramMediaAsset{size: 8 * telegramChunkSize, mime: "video/mp4"})
	if err != nil {
		t.Fatal(err)
	}
	asset, _ := manager.media.asset(key)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	reader := &telegramMediaReader{ctx: ctx, cache: manager.media, asset: asset, readAhead: true}
	output := make([]byte, 64<<10)
	if _, err := reader.Read(output); err != nil {
		t.Fatal(err)
	}
	telegramEventually(t, func() bool { return len(started) == 3 })
	for range 3 {
		if offset := <-started; offset != telegramChunkSize && offset != 2*telegramChunkSize && offset != 3*telegramChunkSize {
			t.Fatalf("unexpected prefetch offset %d", offset)
		}
	}
	if len(manager.media.prefetchGate) != 3 || cap(manager.media.prefetchGate) != 4 {
		t.Fatal("read-ahead concurrency changed")
	}
	if _, err := reader.Seek(4*telegramChunkSize, io.SeekStart); err != nil {
		t.Fatal(err)
	}
	telegramEventually(t, func() bool { return len(canceled) == 3 && len(manager.media.prefetchGate) == 0 })
	if _, err := reader.Read(output); err != nil {
		t.Fatal(err)
	}
	telegramEventually(t, func() bool { return len(started) == 3 })
	for range 3 {
		if offset := <-started; offset != 5*telegramChunkSize && offset != 6*telegramChunkSize && offset != 7*telegramChunkSize {
			t.Fatalf("seek prefetched stale offset %d", offset)
		}
	}
	cancel()
	telegramEventually(t, func() bool { return len(canceled) == 6 && len(manager.media.prefetchGate) == 0 })
	if _, err := reader.Read(output); !errors.Is(err, context.Canceled) {
		t.Fatalf("canceled read returned %v", err)
	}
}

func TestTelegramMediaReadAheadSkipsProbesAndDownloads(t *testing.T) {
	for _, test := range []struct {
		name      string
		readAhead bool
		size      int
	}{{"probe", true, 1024}, {"download", false, 64 << 10}} {
		t.Run(test.name, func(t *testing.T) {
			manager := telegramTestManager(t)
			var requests atomic.Int32
			manager.media.fetch = func(ctx context.Context, asset *telegramMediaAsset, offset int64, limit int) ([]byte, error) {
				requests.Add(1)
				return make([]byte, limit), nil
			}
			key, _, err := manager.media.register(context.Background(), test.name, telegramMediaAsset{size: 4 * telegramChunkSize, mime: "video/mp4"})
			if err != nil {
				t.Fatal(err)
			}
			asset, _ := manager.media.asset(key)
			reader := &telegramMediaReader{ctx: context.Background(), cache: manager.media, asset: asset, readAhead: test.readAhead}
			if _, err := reader.Read(make([]byte, test.size)); err != nil {
				t.Fatal(err)
			}
			if requests.Load() != 1 || reader.cancelPrefetch != nil {
				t.Fatal("non-streaming read started prefetch")
			}
		})
	}
}

func TestTelegramMediaReadAheadFailureRetriesOnDemand(t *testing.T) {
	manager := telegramTestManager(t)
	var attempts atomic.Int32
	manager.media.fetch = func(ctx context.Context, asset *telegramMediaAsset, offset int64, limit int) ([]byte, error) {
		if offset == telegramChunkSize && attempts.Add(1) == 1 {
			return nil, errors.New("temporary fetch failure")
		}
		return make([]byte, limit), nil
	}
	key, _, err := manager.media.register(context.Background(), "read-ahead-retry", telegramMediaAsset{size: 2 * telegramChunkSize, mime: "video/mp4"})
	if err != nil {
		t.Fatal(err)
	}
	asset, _ := manager.media.asset(key)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	reader := &telegramMediaReader{ctx: ctx, cache: manager.media, asset: asset, readAhead: true}
	output := make([]byte, 64<<10)
	if _, err := reader.Read(output); err != nil {
		t.Fatal(err)
	}
	telegramEventually(t, func() bool { return attempts.Load() == 1 && len(manager.media.prefetchGate) == 0 })
	if _, err := reader.Seek(telegramChunkSize, io.SeekStart); err != nil {
		t.Fatal(err)
	}
	if _, err := reader.Read(output); err != nil {
		t.Fatal(err)
	}
	if attempts.Load() != 2 {
		t.Fatal("failed prefetch was not retried")
	}
}
