package core

import (
	"context"
	"strings"
)

type nativeIncognitoKey struct{}

type nativeCacheScope uint8

const (
	nativeCacheDisk nativeCacheScope = iota
	nativeCacheMemory
	nativeCacheSkip
)

func validIncognitoMode(mode string) bool {
	return mode == "off" || mode == "adult" || mode == "all"
}

func nativeBaseSource(key string) string {
	base, _, _ := strings.Cut(key, "|")
	return canonicalProviderSource(base)
}

func nativeDramaSource(id string) string {
	if source := SourceFromDramaID(id); source != "" {
		return source
	}
	source, _, ok := strings.Cut(strings.TrimSpace(id), ":")
	if !ok {
		return ""
	}
	return canonicalProviderSource(source)
}

func (d *Downloader) incognitoMode() string {
	if d == nil {
		return "off"
	}
	if mode, ok := d.incognito.Load().(string); ok && validIncognitoMode(mode) {
		return mode
	}
	return "off"
}

func (d *Downloader) isIncognito(source string) bool {
	return d.isIncognitoInMode(d.incognitoMode(), source)
}

func (d *Downloader) isIncognitoInMode(mode, source string) bool {
	switch mode {
	case "all":
		return true
	case "adult":
		base := nativeBaseSource(source)
		if d == nil || base == "" {
			return false
		}
		if p, ok := d.provider(base); ok {
			return p.Descriptor().Adult
		}
		return false
	default:
		return false
	}
}

func (d *Downloader) cacheScope(ctx context.Context, source string) nativeCacheScope {
	mode := d.incognitoMode()
	if d.isIncognitoInMode(mode, source) {
		return nativeCacheMemory
	}
	if requested, _ := ctx.Value(nativeIncognitoKey{}).(string); requested != mode && d.isIncognitoInMode(requested, source) {
		return nativeCacheSkip
	}
	return nativeCacheDisk
}

func (engine *nativeEngine) markIncognitoSourceLocked(source string) {
	base := nativeBaseSource(source)
	if base == "" {
		return
	}
	if engine.incognitoSources == nil {
		engine.incognitoSources = map[string]bool{}
	}
	engine.incognitoSources[base] = true
}

func (engine *nativeEngine) skipDiskSourceLocked(source string) bool {
	base := nativeBaseSource(source)
	return engine.incognitoSources[base] || engine.downloader.isIncognito(base)
}

func (engine *nativeEngine) syncIncognito(mode string, clear bool) {
	if !validIncognitoMode(mode) || engine.downloader == nil {
		return
	}
	engine.incognitoMu.Lock()
	defer engine.incognitoMu.Unlock()
	previous := engine.downloader.incognitoMode()
	changed := previous != mode
	if !changed && !clear {
		return
	}
	engine.mu.Lock()
	defer engine.mu.Unlock()
	if changed {
		engine.downloader.incognito.Store(mode)
	}
	if engine.telegram != nil && (changed && (previous == "all" || mode == "all") || clear && mode == "all") {
		engine.telegram.media.clearMemory()
		engine.telegram.media.diskMu.Lock()
		engine.telegram.media.diskMu.Unlock()
	}
	if clear || (changed && previous != "off") {
		engine.clearIncognitoMemoryLocked()
	}
	for source := range engine.catalogDirty {
		if !engine.skipDiskSourceLocked(source) {
			engine.scheduleCatalogFlushLocked()
			return
		}
	}
	engine.cancelCatalogFlushLocked()
}

func (engine *nativeEngine) clearIncognitoMemoryLocked() {
	if len(engine.incognitoSources) > 0 {
		for key := range engine.catalogs {
			if engine.incognitoSources[nativeBaseSource(key)] {
				delete(engine.catalogs, key)
			}
		}
		for key := range engine.catalogStates {
			if engine.incognitoSources[nativeBaseSource(key)] {
				delete(engine.catalogStates, key)
			}
		}
		for key := range engine.recommendations {
			if engine.incognitoSources[nativeBaseSource(key)] {
				delete(engine.recommendations, key)
			}
		}
		for source := range engine.incognitoSources {
			engine.clearTransientCatalogsLocked(source)
			delete(engine.catalogDirty, source)
			delete(engine.catalogSaveErrors, source)
			delete(engine.categoryOptions, source)
			delete(engine.categoryVersions, source)
			delete(engine.providerStates, source)
		}
		clear(engine.incognitoSources)
	}
	if engine.covers != nil {
		engine.covers.clearMemory()
	}
	engine.clearDramaMemoryCaches()
	if engine.downloader != nil {
		engine.downloader.clearIncognitoRankings()
	}
}

func (d *Downloader) clearIncognitoRankings() {
	cache := &d.rankings
	cache.mu.Lock()
	defer cache.mu.Unlock()
	for key := range cache.incognito {
		delete(cache.pages, key)
	}
	clear(cache.incognito)
}
