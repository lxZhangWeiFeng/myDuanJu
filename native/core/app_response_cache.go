package core

import (
	"container/list"
	"context"
	"encoding/json"
	"fmt"
	"sync"
	"time"
)

const nativeDetailCacheTTL = 3 * time.Minute
const nativeDetailCacheEntries = 64
const nativeResponseFetchTimeout = 45 * time.Second

type nativeResponseScope struct {
	source string
	scope  nativeCacheScope
}

type nativeResponseKey struct {
	nativeResponseScope
	sourceID string
	revision uint64
}

type nativeResponseEntry[T any] struct {
	key       nativeResponseKey
	value     T
	expiresAt time.Time
}

type nativeResponseCall[T any] struct {
	done       chan struct{}
	value      T
	err        error
	waiters    int
	cancel     context.CancelFunc
	generation uint64
	cancelled  bool
}

type nativeResponseCache[T any] struct {
	mu          sync.Mutex
	capacity    int
	ttl         time.Duration
	entries     map[nativeResponseKey]*list.Element
	pending     map[nativeResponseKey]*nativeResponseCall[T]
	generations map[nativeResponseScope]uint64
	lru         list.List
	clone       func(T) T
}

type nativeDetailValue struct {
	Drama    LibraryDrama
	Chapters []Chapter
}

func newNativeResponseCache[T any](capacity int, ttl time.Duration, clone func(T) T) nativeResponseCache[T] {
	return nativeResponseCache[T]{capacity: capacity, ttl: ttl, entries: map[nativeResponseKey]*list.Element{},
		pending: map[nativeResponseKey]*nativeResponseCall[T]{}, generations: map[nativeResponseScope]uint64{}, clone: clone}
}

func (cache *nativeResponseCache[T]) getOrFetch(ctx context.Context, key nativeResponseKey, force, cacheResult bool, fetch func(context.Context) (T, error)) (T, error) {
	cache.mu.Lock()
	if cacheResult && !force {
		if element := cache.entries[key]; element != nil {
			entry := element.Value.(*nativeResponseEntry[T])
			if time.Now().Before(entry.expiresAt) {
				cache.lru.MoveToFront(element)
				value := cache.clone(entry.value)
				cache.mu.Unlock()
				return value, nil
			}
			cache.removeLocked(element)
		}
	}
	call := cache.pending[key]
	if call == nil {
		deadline := time.Now().Add(nativeResponseFetchTimeout)
		if upstream, ok := ctx.Deadline(); ok && upstream.Before(deadline) {
			deadline = upstream
		}
		work, cancel := context.WithDeadline(context.WithoutCancel(ctx), deadline)
		call = &nativeResponseCall[T]{done: make(chan struct{}), waiters: 1, cancel: cancel,
			generation: cache.generations[key.nativeResponseScope]}
		cache.pending[key] = call
		go cache.run(work, key, call, cacheResult, fetch)
	} else {
		call.waiters++
	}
	cache.mu.Unlock()
	select {
	case <-ctx.Done():
		cache.removeWaiter(key, call)
		var zero T
		return zero, ctx.Err()
	case <-call.done:
		return cache.clone(call.value), call.err
	}
}

func (cache *nativeResponseCache[T]) run(ctx context.Context, key nativeResponseKey, call *nativeResponseCall[T], cacheResult bool, fetch func(context.Context) (T, error)) {
	var value T
	var err error
	defer func() {
		if recovered := recover(); recovered != nil {
			err = fmt.Errorf("响应缓存请求发生异常：%v", recovered)
		}
		if err == nil {
			err = ctx.Err()
		}
		call.cancel()
		cache.mu.Lock()
		if call.cancelled {
			var zero T
			value, err = zero, context.Canceled
		}
		if cache.pending[key] == call {
			delete(cache.pending, key)
			if cacheResult && err == nil && cache.generations[key.nativeResponseScope] == call.generation {
				cache.addLocked(key, value)
			}
		}
		call.value, call.err = cache.clone(value), err
		close(call.done)
		cache.mu.Unlock()
	}()
	value, err = fetch(ctx)
}

func (cache *nativeResponseCache[T]) removeWaiter(key nativeResponseKey, call *nativeResponseCall[T]) {
	cache.mu.Lock()
	if cache.pending[key] != call {
		cache.mu.Unlock()
		return
	}
	call.waiters--
	cancel := context.CancelFunc(nil)
	if call.waiters == 0 {
		delete(cache.pending, key)
		cancel = call.cancel
	}
	cache.mu.Unlock()
	if cancel != nil {
		cancel()
	}
}

func (cache *nativeResponseCache[T]) addLocked(key nativeResponseKey, value T) {
	if element := cache.entries[key]; element != nil {
		cache.lru.Remove(element)
		delete(cache.entries, key)
	}
	entry := &nativeResponseEntry[T]{key: key, value: cache.clone(value), expiresAt: time.Now().Add(cache.ttl)}
	cache.entries[key] = cache.lru.PushFront(entry)
	for len(cache.entries) > cache.capacity {
		cache.removeLocked(cache.lru.Back())
	}
}

func (cache *nativeResponseCache[T]) removeLocked(element *list.Element) {
	if element == nil {
		return
	}
	entry := element.Value.(*nativeResponseEntry[T])
	delete(cache.entries, entry.key)
	cache.lru.Remove(element)
}

func (cache *nativeResponseCache[T]) clearSource(source string) {
	cache.clear(func(scope nativeResponseScope) bool { return source == "" || scope.source == source })
}

func (cache *nativeResponseCache[T]) clearScope(scope nativeCacheScope) {
	cache.clear(func(key nativeResponseScope) bool { return key.scope == scope })
}

func (cache *nativeResponseCache[T]) clearAll() {
	cache.clear(func(nativeResponseScope) bool { return true })
}

func (cache *nativeResponseCache[T]) clear(match func(nativeResponseScope) bool) {
	cache.mu.Lock()
	for key := range cache.entries {
		if match(key.nativeResponseScope) {
			cache.removeLocked(cache.entries[key])
		}
	}
	var cancels []context.CancelFunc
	for key, call := range cache.pending {
		if match(key.nativeResponseScope) {
			delete(cache.pending, key)
			call.cancelled = true
			cache.generations[key.nativeResponseScope]++
			cancels = append(cancels, call.cancel)
		}
	}
	for scope := range cache.generations {
		if match(scope) {
			cache.generations[scope]++
		}
	}
	cache.mu.Unlock()
	for _, cancel := range cancels {
		cancel()
	}
}

func cloneLibraryDrama(drama LibraryDrama) LibraryDrama {
	drama.Tags = append([]string(nil), drama.Tags...)
	if drama.VIP != nil {
		vip := *drama.VIP
		drama.VIP = &vip
	}
	return drama
}

func cloneNativeDetail(value nativeDetailValue) nativeDetailValue {
	value.Drama = cloneLibraryDrama(value.Drama)
	value.Chapters = cloneNativeChapters(value.Chapters)
	return value
}

func cloneNativeSeasons(seasons []nativeSeason) []nativeSeason {
	copySeasons := make([]nativeSeason, len(seasons))
	for index, season := range seasons {
		copySeasons[index] = nativeSeason{Number: season.Number, Drama: cloneLibraryDrama(season.Drama)}
	}
	return copySeasons
}

func cloneNativeValue(value any) any {
	switch value := value.(type) {
	case nil, bool, string, int, int8, int16, int32, int64, uint, uint8, uint16, uint32, uint64, float32, float64, json.Number:
		return value
	case json.RawMessage:
		return append(json.RawMessage(nil), value...)
	case []byte:
		return append([]byte(nil), value...)
	case []string:
		return append([]string(nil), value...)
	case []bool:
		return append([]bool(nil), value...)
	case []int:
		return append([]int(nil), value...)
	case []int64:
		return append([]int64(nil), value...)
	case []float64:
		return append([]float64(nil), value...)
	case []any:
		cloned := make([]any, len(value))
		for index, item := range value {
			cloned[index] = cloneNativeValue(item)
		}
		return cloned
	case []map[string]any:
		cloned := make([]map[string]any, len(value))
		for index, item := range value {
			cloned[index] = cloneNativeValue(item).(map[string]any)
		}
		return cloned
	case map[string]string:
		cloned := make(map[string]string, len(value))
		for key, item := range value {
			cloned[key] = item
		}
		return cloned
	case map[string]bool:
		cloned := make(map[string]bool, len(value))
		for key, item := range value {
			cloned[key] = item
		}
		return cloned
	case map[string]int:
		cloned := make(map[string]int, len(value))
		for key, item := range value {
			cloned[key] = item
		}
		return cloned
	case map[string]int64:
		cloned := make(map[string]int64, len(value))
		for key, item := range value {
			cloned[key] = item
		}
		return cloned
	case map[string]float64:
		cloned := make(map[string]float64, len(value))
		for key, item := range value {
			cloned[key] = item
		}
		return cloned
	case map[string]any:
		cloned := make(map[string]any, len(value))
		for key, item := range value {
			cloned[key] = cloneNativeValue(item)
		}
		return cloned
	case map[string]json.RawMessage:
		cloned := make(map[string]json.RawMessage, len(value))
		for key, item := range value {
			cloned[key] = append(json.RawMessage(nil), item...)
		}
		return cloned
	case map[string][]string:
		cloned := make(map[string][]string, len(value))
		for key, item := range value {
			cloned[key] = append([]string(nil), item...)
		}
		return cloned
	case []Drama:
		cloned := make([]Drama, len(value))
		for index, drama := range value {
			cloned[index] = cloneDrama(drama)
		}
		return cloned
	case []Chapter:
		return cloneNativeChapters(value)
	case []nativeSeason:
		return cloneNativeSeasons(value)
	case *bool:
		if value == nil {
			return (*bool)(nil)
		}
		cloned := *value
		return &cloned
	case *Drama:
		if value == nil {
			return (*Drama)(nil)
		}
		cloned := cloneDrama(*value)
		return &cloned
	case *Chapter:
		if value == nil {
			return (*Chapter)(nil)
		}
		cloned := cloneChapter(*value)
		return &cloned
	case *pythonEpisode:
		if value == nil {
			return (*pythonEpisode)(nil)
		}
		return &pythonEpisode{Backups: append([]pythonRoute(nil), value.Backups...)}
	case *sortMetadataState:
		if value == nil {
			return (*sortMetadataState)(nil)
		}
		cloned := *value
		return &cloned
	default:
		return value
	}
}

func cloneDrama(drama Drama) Drama {
	if drama.VIP != nil {
		vip := *drama.VIP
		drama.VIP = &vip
	}
	drama.Cover = cloneNativeValue(drama.Cover)
	drama.CoverURL = cloneNativeValue(drama.CoverURL)
	drama.CoverURLSnake = cloneNativeValue(drama.CoverURLSnake)
	drama.Image = cloneNativeValue(drama.Image)
	drama.ImageURL = cloneNativeValue(drama.ImageURL)
	drama.ImageURLSnake = cloneNativeValue(drama.ImageURLSnake)
	drama.Img = cloneNativeValue(drama.Img)
	drama.Pic = cloneNativeValue(drama.Pic)
	drama.Picture = cloneNativeValue(drama.Picture)
	drama.Poster = cloneNativeValue(drama.Poster)
	drama.Thumb = cloneNativeValue(drama.Thumb)
	drama.Thumbnail = cloneNativeValue(drama.Thumbnail)
	drama.TotalEpisode = cloneNativeValue(drama.TotalEpisode)
	drama.TotalEpisodeSnake = cloneNativeValue(drama.TotalEpisodeSnake)
	drama.ChapterCount = cloneNativeValue(drama.ChapterCount)
	drama.ChapterCountSnake = cloneNativeValue(drama.ChapterCountSnake)
	drama.EpisodeCount = cloneNativeValue(drama.EpisodeCount)
	drama.EpisodeCountSnake = cloneNativeValue(drama.EpisodeCountSnake)
	drama.Total = cloneNativeValue(drama.Total)
	drama.Episodes = cloneNativeValue(drama.Episodes)
	drama.Duration = cloneNativeValue(drama.Duration)
	drama.Tags = append([]string(nil), drama.Tags...)
	if drama.SortMetadata != nil {
		metadata := *drama.SortMetadata
		drama.SortMetadata = &metadata
	}
	return drama
}

func cloneChapter(chapter Chapter) Chapter {
	chapter.CurrentEpisode = append(json.RawMessage(nil), chapter.CurrentEpisode...)
	if chapter.Python != nil {
		chapter.Python = &pythonEpisode{Backups: append([]pythonRoute(nil), chapter.Python.Backups...)}
	}
	if chapter.Vertical != nil {
		vertical := *chapter.Vertical
		chapter.Vertical = &vertical
	}
	return chapter
}

func cloneRankingPageDeep(page RankingPage) RankingPage {
	items := page.Items
	page.Items = make([]RankingItem, len(items))
	for index, item := range items {
		item.Drama = cloneDrama(item.Drama)
		page.Items[index] = item
	}
	return page
}

func cloneNativeChapters(chapters []Chapter) []Chapter {
	cloned := make([]Chapter, len(chapters))
	for index, chapter := range chapters {
		cloned[index] = cloneChapter(chapter)
	}
	return cloned
}

func (engine *nativeEngine) detailResponses() *nativeResponseCache[nativeDetailValue] {
	engine.responseCacheMu.Lock()
	defer engine.responseCacheMu.Unlock()
	if engine.detailCache == nil {
		cache := newNativeResponseCache[nativeDetailValue](nativeDetailCacheEntries, nativeDetailCacheTTL, cloneNativeDetail)
		engine.detailCache = &cache
	}
	return engine.detailCache
}

func (engine *nativeEngine) seasonResponses() *nativeResponseCache[[]nativeSeason] {
	engine.responseCacheMu.Lock()
	defer engine.responseCacheMu.Unlock()
	if engine.seasonsCache == nil {
		cache := newNativeResponseCache[[]nativeSeason](nativeDetailCacheEntries, nativeDetailCacheTTL, cloneNativeSeasons)
		engine.seasonsCache = &cache
	}
	return engine.seasonsCache
}

func (engine *nativeEngine) clearDramaCaches(source string) {
	engine.detailResponses().clearSource(source)
	engine.seasonResponses().clearSource(source)
}

func (engine *nativeEngine) clearDramaMemoryCaches() {
	engine.detailResponses().clearScope(nativeCacheMemory)
	engine.seasonResponses().clearScope(nativeCacheMemory)
}

func (engine *nativeEngine) clearAllDramaCaches() {
	engine.clearDramaCaches("")
}
