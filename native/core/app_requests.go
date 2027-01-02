package core

import (
	"context"
	"errors"
	"strings"
	"time"
)

type nativeReadRequest struct {
	sequence int64
	cancel   context.CancelFunc
	updated  time.Time
}

func validNativeRead(input nativeInput) bool {
	return input.Sequence > 0 && len(input.Session) > 0 && len(input.Session) <= 128 &&
		strings.IndexFunc(input.Session, func(r rune) bool {
			return !(r >= '0' && r <= '9' || r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || strings.ContainsRune("-_:.", r))
		}) < 0
}

func (engine *nativeEngine) beginRead(ctx context.Context, input nativeInput) (context.Context, func(), error) {
	if !validNativeRead(input) {
		return nil, nil, errors.New("请求标记无效")
	}
	engine.readMu.Lock()
	defer engine.readMu.Unlock()
	engine.prepareReadsLocked()
	previous := engine.reads[input.Session]
	if input.Sequence <= previous.sequence {
		return nil, nil, context.Canceled
	}
	if previous.cancel != nil {
		previous.cancel()
	}
	count, limit := &engine.readCount, 16
	if input.Action == "tgDialogs" || input.Action == "tgChannelSnapshots" || input.Action == "tgMessages" || input.Action == "tgMessagesByIds" {
		count, limit = &engine.telegramReadCount, 6
	}
	if *count >= limit || !engine.makeReadRoomLocked(input.Session) {
		return nil, nil, errors.New("正在处理的请求较多，请稍后重试")
	}
	work, cancel := context.WithCancel(ctx)
	engine.reads[input.Session] = nativeReadRequest{sequence: input.Sequence, cancel: cancel, updated: time.Now()}
	*count++
	finish := func() {
		cancel()
		engine.readMu.Lock()
		defer engine.readMu.Unlock()
		*count--
		if request := engine.reads[input.Session]; request.sequence == input.Sequence {
			request.cancel, request.updated = nil, time.Now()
			engine.reads[input.Session] = request
		}
	}
	return work, finish, nil
}

func (engine *nativeEngine) prepareReadsLocked() {
	if engine.reads == nil {
		engine.reads = map[string]nativeReadRequest{}
	}
	for key, request := range engine.reads {
		if request.cancel == nil && time.Since(request.updated) > 15*time.Minute {
			delete(engine.reads, key)
		}
	}
}

func (engine *nativeEngine) makeReadRoomLocked(session string) bool {
	if len(engine.reads) < 128 || engine.reads[session].sequence > 0 {
		return true
	}
	var oldest string
	var updated time.Time
	for key, request := range engine.reads {
		if request.cancel == nil && (oldest == "" || request.updated.Before(updated)) {
			oldest, updated = key, request.updated
		}
	}
	if oldest == "" {
		return false
	}
	delete(engine.reads, oldest)
	return true
}

func (engine *nativeEngine) cancelRead(input nativeInput) {
	if !validNativeRead(input) {
		return
	}
	engine.readMu.Lock()
	defer engine.readMu.Unlock()
	engine.prepareReadsLocked()
	previous := engine.reads[input.Session]
	if input.Sequence < previous.sequence {
		return
	}
	if previous.cancel != nil {
		previous.cancel()
	}
	if engine.makeReadRoomLocked(input.Session) {
		engine.reads[input.Session] = nativeReadRequest{sequence: input.Sequence, updated: time.Now()}
	}
}
