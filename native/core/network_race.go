package core

import (
	"context"
	"errors"
	"fmt"
	"time"
)

func raceCandidates[T any](ctx context.Context, count, limit int, stagger time.Duration, attempt func(context.Context, int) (T, error), discard func(T)) (T, error) {
	var zero T
	if count <= 0 {
		return zero, errors.New("没有可竞速的候选地址")
	}
	if limit <= 0 {
		return zero, errors.New("竞速并发上限无效")
	}
	if ctx == nil {
		ctx = context.Background()
	}
	limit = min(limit, count)
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	type result struct {
		value T
		err   error
	}
	results := make(chan result)
	run := func(index int) {
		if ctx.Err() != nil {
			return
		}
		value, err := attempt(ctx, index)
		select {
		case results <- result{value: value, err: err}:
		case <-ctx.Done():
			if discard != nil {
				discard(value)
			}
		}
	}
	var lastErr error
	next, active := 0, 0
	for next < count || active > 0 {
		if err := ctx.Err(); err != nil {
			return zero, err
		}
		for next < count && active < limit {
			go run(next)
			next++
			active++
			if stagger > 0 {
				break
			}
		}
		var timer *time.Timer
		var tick <-chan time.Time
		if next < count && active < limit && stagger > 0 {
			timer = time.NewTimer(stagger)
			tick = timer.C
		}
		select {
		case <-ctx.Done():
			if timer != nil {
				timer.Stop()
			}
			return zero, ctx.Err()
		case <-tick:
		case result := <-results:
			if result.err == nil && ctx.Err() == nil {
				if timer != nil {
					timer.Stop()
				}
				return result.value, nil
			}
			if discard != nil {
				discard(result.value)
			}
			err := ctx.Err()
			var stop interface{ StopRace() bool }
			if err == nil && errors.As(result.err, &stop) && stop.StopRace() {
				err = result.err
			}
			if err != nil {
				if timer != nil {
					timer.Stop()
				}
				return zero, err
			}
			active--
			lastErr = result.err
		}
		if timer != nil {
			timer.Stop()
		}
	}
	if lastErr == nil {
		return zero, fmt.Errorf("没有候选地址连接成功")
	}
	return zero, lastErr
}
