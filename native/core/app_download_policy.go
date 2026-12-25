package core

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"sync"
	"time"
)

type nativeDownloadPolicy struct {
	mu          sync.Mutex
	concurrency int
	rate        int64
	active      int
	activities  map[string]int
	changed     chan struct{}
	tokens      float64
	refilled    time.Time
}

func (policy *nativeDownloadPolicy) signalLocked() {
	if policy.changed != nil {
		close(policy.changed)
	}
	policy.changed = make(chan struct{})
}

func (policy *nativeDownloadPolicy) limitLocked() int {
	limit := policy.concurrency
	if limit == 0 {
		limit = 6
	}
	for _, activity := range policy.activities {
		limit = min(limit, activity)
	}
	return limit
}

func (policy *nativeDownloadPolicy) update(input nativeInput) error {
	activity := 0
	switch input.PlaybackState {
	case "", "idle", "paused", "local", "closed":
	case "startup", "buffering":
		activity = 1
	case "playing":
		activity = 2
	default:
		return errors.New("播放下载策略无效")
	}
	policy.mu.Lock()
	defer policy.mu.Unlock()
	if input.HLSConcurrency != nil {
		policy.concurrency = max(1, min(*input.HLSConcurrency, 8))
	}
	if input.SpeedLimitKBps != nil {
		rate := int64(max(0, min(*input.SpeedLimitKBps, 102400))) * 1024
		if rate != policy.rate {
			policy.rate, policy.tokens, policy.refilled = rate, 0, time.Now()
		}
	}
	if input.PlaybackState != "" {
		if policy.activities == nil {
			policy.activities = make(map[string]int)
		}
		owner := input.PlaybackSession
		if owner == "" {
			owner = "default"
		}
		if activity == 0 {
			delete(policy.activities, owner)
		} else {
			policy.activities[owner] = activity
		}
	}
	policy.signalLocked()
	return nil
}

func (policy *nativeDownloadPolicy) acquire(ctx context.Context) error {
	for {
		if err := ctx.Err(); err != nil {
			return err
		}
		policy.mu.Lock()
		if policy.active < policy.limitLocked() {
			policy.active++
			policy.mu.Unlock()
			return nil
		}
		if policy.changed == nil {
			policy.changed = make(chan struct{})
		}
		changed := policy.changed
		policy.mu.Unlock()
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-changed:
		}
	}
}

func (policy *nativeDownloadPolicy) release() {
	policy.mu.Lock()
	policy.active--
	policy.signalLocked()
	policy.mu.Unlock()
}

func (policy *nativeDownloadPolicy) waitBytes(ctx context.Context, count int) error {
	for {
		if err := ctx.Err(); err != nil {
			return err
		}
		policy.mu.Lock()
		rate := policy.rate
		if rate == 0 || count <= 0 {
			policy.mu.Unlock()
			return nil
		}
		now := time.Now()
		if policy.refilled.IsZero() {
			policy.refilled = now
		}
		capacity := float64(64 << 10)
		policy.tokens = min(capacity, policy.tokens+now.Sub(policy.refilled).Seconds()*float64(rate))
		policy.refilled = now
		if policy.tokens >= float64(count) {
			policy.tokens -= float64(count)
			policy.mu.Unlock()
			return nil
		}
		wait := time.Duration((float64(count) - policy.tokens) / float64(rate) * float64(time.Second))
		if policy.changed == nil {
			policy.changed = make(chan struct{})
		}
		changed := policy.changed
		policy.mu.Unlock()
		timer := time.NewTimer(max(wait, time.Millisecond))
		select {
		case <-ctx.Done():
			timer.Stop()
			return ctx.Err()
		case <-changed:
			timer.Stop()
		case <-timer.C:
		}
	}
}

type nativeDownloadHTTPError struct {
	status int
}

func (failure nativeDownloadHTTPError) Error() string {
	return fmt.Sprintf("媒体服务器返回 HTTP %d，请稍后重试", failure.status)
}

func nativeDownloadRetryable(err error) bool {
	if err == nil || errors.Is(err, context.Canceled) || errors.Is(err, errNativeStorageSpace) {
		return false
	}
	var status nativeDownloadHTTPError
	if errors.As(err, &status) {
		return status.status >= 500 && status.status <= 599 || status.status == 408 || status.status == 429
	}
	var network net.Error
	return errors.As(err, &network) || errors.Is(err, context.DeadlineExceeded) ||
		errors.Is(err, io.ErrUnexpectedEOF) || errors.Is(err, io.EOF)
}

func (manager *nativeDownloads) retryDelay(ctx context.Context, retry int) error {
	delay := []time.Duration{time.Second, 3 * time.Second, 7 * time.Second}[retry]
	if manager.retryWait != nil {
		return manager.retryWait(ctx, delay)
	}
	timer := time.NewTimer(delay)
	defer timer.Stop()
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-timer.C:
		return nil
	}
}
