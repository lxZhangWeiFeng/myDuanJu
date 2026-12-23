package core

import (
	"context"
	"crypto/sha256"
	"strings"
	"sync"
)

const pythonPreviewLimit = 64

type pythonPreviewScopeKey struct{}

func pythonPreviewScope(ctx context.Context) uint64 {
	epoch, _ := ctx.Value(pythonPreviewScopeKey{}).(uint64)
	return epoch
}

type pythonPreviewKey struct {
	epoch  uint64
	digest [sha256.Size]byte
}

type pythonPreviewEntry struct {
	done    chan struct{}
	preview pythonPreview
	err     error
}

type pythonPreviewCache struct {
	mu      sync.Mutex
	entries map[pythonPreviewKey]*pythonPreviewEntry
	order   []pythonPreviewKey
}

func (c *pythonPreviewCache) clear() {
	c.mu.Lock()
	c.entries, c.order = nil, nil
	c.mu.Unlock()
}

func (c *pythonPreviewCache) inspect(ctx context.Context, script []byte, run func(context.Context, []byte) (pythonPreview, error)) (pythonPreview, error) {
	key := pythonPreviewKey{epoch: pythonPreviewScope(ctx), digest: sha256.Sum256(script)}
	for {
		if err := ctx.Err(); err != nil {
			return pythonPreview{}, err
		}
		c.mu.Lock()
		if existing := c.entries[key]; existing != nil {
			c.mu.Unlock()
			select {
			case <-ctx.Done():
				return pythonPreview{}, ctx.Err()
			case <-existing.done:
				markPythonImport(ctx, "cachedOrJoined")
				if err := ctx.Err(); err != nil {
					return pythonPreview{}, err
				}
				if existing.err == context.Canceled || existing.err == context.DeadlineExceeded {
					continue
				}
				return existing.preview, existing.err
			}
		}
		if c.entries == nil {
			c.entries = make(map[pythonPreviewKey]*pythonPreviewEntry)
		}
		entry := &pythonPreviewEntry{done: make(chan struct{})}
		c.entries[key] = entry
		c.mu.Unlock()

		preview, err := run(ctx, script)
		if ctx.Err() != nil {
			err = ctx.Err()
		}
		c.mu.Lock()
		if c.entries[key] == entry {
			if err != nil || len(preview.Name) > 256 {
				delete(c.entries, key)
			} else {
				preview.Name = strings.Clone(preview.Name)
				if len(c.order) == pythonPreviewLimit {
					delete(c.entries, c.order[0])
					c.order = c.order[1:]
				}
				c.order = append(c.order, key)
			}
		}
		entry.preview, entry.err = preview, err
		close(entry.done)
		c.mu.Unlock()
		return preview, err
	}
}
