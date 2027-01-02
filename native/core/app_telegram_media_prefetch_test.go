package core

import (
	"context"
	"errors"
	"io"
	"sync/atomic"
	"testing"
)

func TestTelegramMediaReadAheadCancelsOnSeekAndRequestEnd(t *testing.T) {
	manager := telegramTestManager(t)
	started := make(chan int64, 4)
	canceled := make(chan int64, 4)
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
	telegramEventually(t, func() bool { return len(started) == 2 })
	for range 2 {
		if offset := <-started; offset != telegramChunkSize && offset != 2*telegramChunkSize {
			t.Fatalf("unexpected prefetch offset %d", offset)
		}
	}
	if manager.media.prefetch(ctx, asset, 3*telegramChunkSize) || len(manager.media.prefetchGate) != 2 {
		t.Fatal("read-ahead concurrency changed")
	}
	if _, err := reader.Seek(4*telegramChunkSize, io.SeekStart); err != nil {
		t.Fatal(err)
	}
	telegramEventually(t, func() bool { return len(canceled) == 2 && len(manager.media.prefetchGate) == 0 })
	if _, err := reader.Read(output); err != nil {
		t.Fatal(err)
	}
	telegramEventually(t, func() bool { return len(started) == 2 })
	for range 2 {
		if offset := <-started; offset != 5*telegramChunkSize && offset != 6*telegramChunkSize {
			t.Fatalf("seek prefetched stale offset %d", offset)
		}
	}
	cancel()
	telegramEventually(t, func() bool { return len(canceled) == 4 && len(manager.media.prefetchGate) == 0 })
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
