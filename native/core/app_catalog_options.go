package core

import (
	"container/list"
	"context"
	"net/url"
	"slices"
	"strings"
	"time"
)

type CatalogMeta struct {
	ID       string `json:"id,omitempty"`
	Name     string `json:"name,omitempty"`
	Group    string `json:"group,omitempty"`
	Layout   string `json:"layout,omitempty"`
	Cover    any    `json:"cover,omitempty"`
	CoverURL any    `json:"coverUrl,omitempty"`
	Remark   string `json:"remark,omitempty"`
}

type ProviderCatalogPage struct {
	Items        []Drama      `json:"items"`
	HasMore      bool         `json:"hasMore"`
	Warning      string       `json:"warning,omitempty"`
	Note         string       `json:"note,omitempty"`
	Layout       string       `json:"layout,omitempty"`
	CategoryMeta *CatalogMeta `json:"categoryMeta,omitempty"`
}

type FilteredCatalogProvider interface {
	FilteredCatalogPage(context.Context, int, string, map[string]string) (ProviderCatalogPage, error)
}

func normalizeCatalogLayout(layout string) string {
	switch layout {
	case "vertical", "horizontal", "avatar":
		return layout
	}
	return ""
}

func normalizeEntryKind(kind string) string {
	switch kind {
	case "drama", "video", "collection", "author", "actor", "topic":
		return kind
	}
	return ""
}

func normalizeEntryOpen(open string) string {
	switch open {
	case "detail", "play", "collection":
		return open
	}
	return ""
}

func normalizeChildCategory(category string) string {
	if validRemoteCategoryID(category) {
		return category
	}
	return ""
}

func normalizeCatalogMeta(meta *CatalogMeta) *CatalogMeta {
	if meta == nil {
		return nil
	}
	copy := *meta
	copy.Layout = normalizeCatalogLayout(copy.Layout)
	cover := NativeNormalize(Drama{Cover: copy.Cover, CoverURL: copy.CoverURL}).Cover
	copy.Cover, copy.CoverURL = nil, nil
	if cover != "" {
		copy.Cover = cover
	}
	return &copy
}

func validCatalogFilterValue(value string) bool {
	return len(value) <= 128 && !strings.ContainsAny(value, "|\x00\r\n")
}

func normalizeCatalogFilters(filters map[string]string) map[string]string {
	if len(filters) == 0 {
		return nil
	}
	keys := make([]string, 0, len(filters))
	for key := range filters {
		keys = append(keys, key)
	}
	slices.Sort(keys)
	normalized := map[string]string{}
	for _, key := range keys {
		value := filters[key]
		if !categoryFilterKey.MatchString(key) || value == "" || !validCatalogFilterValue(value) {
			continue
		}
		normalized[key] = value
		if len(normalized) == 8 {
			break
		}
	}
	return normalized
}

func filteredNativeCatalogKey(source, category string, filters map[string]string) string {
	if len(filters) == 0 {
		return nativeCatalogKey(source, category)
	}
	query := url.Values{}
	for key, value := range filters {
		query.Set(key, value)
	}
	return canonicalProviderSource(source) + "|" + strings.TrimSpace(category) + "|filters:" + query.Encode()
}

func categoryTreeContains(items []Category, id string) bool {
	for _, item := range items {
		if item.ID == id || categoryTreeContains(item.Children, id) {
			return true
		}
	}
	return false
}

func (engine *nativeEngine) transientCatalogKeyLocked(key string) bool {
	source, category, categorized := strings.Cut(key, "|")
	return categorized && (strings.Contains(category, "|filters:") || (len(engine.categoryOptions[source]) > 0 && !categoryTreeContains(engine.categoryOptions[source], category)))
}

const transientCatalogEntries = 64

type catalogProviderRevisionKey struct{}
type transientCatalogKey struct{}

type transientCatalogEntry struct {
	key       string
	result    nativeCatalogResult
	expiresAt time.Time
	revision  uint64
}

type transientCatalogCache struct {
	entries map[string]*list.Element
	lru     list.List
}

func cloneCatalogResult(result nativeCatalogResult) nativeCatalogResult {
	items := make([]LibraryDrama, len(result.Items))
	for index, item := range result.Items {
		items[index] = cloneLibraryDrama(item)
	}
	result.Items = items
	if result.CategoryMeta != nil {
		meta := *result.CategoryMeta
		result.CategoryMeta = &meta
	}
	return result
}

func (engine *nativeEngine) transientCachedLocked(key string) (nativeCatalogResult, bool) {
	cache := engine.transientCatalogs
	if cache == nil {
		return nativeCatalogResult{}, false
	}
	element := cache.entries[key]
	if element == nil {
		return nativeCatalogResult{}, false
	}
	entry := element.Value.(*transientCatalogEntry)
	if time.Now().After(entry.expiresAt) || entry.revision != engine.downloader.providerRevision(nativeBaseSource(key)) {
		cache.lru.Remove(element)
		delete(cache.entries, key)
		return nativeCatalogResult{}, false
	}
	cache.lru.MoveToFront(element)
	return cloneCatalogResult(entry.result), true
}

func (engine *nativeEngine) removeTransientCatalogLocked(key string) {
	if cache := engine.transientCatalogs; cache != nil {
		if element := cache.entries[key]; element != nil {
			cache.lru.Remove(element)
			delete(cache.entries, key)
		}
	}
}

func (engine *nativeEngine) saveTransientCatalogLocked(key string, result *nativeCatalogResult) {
	if engine.transientCatalogs == nil {
		engine.transientCatalogs = &transientCatalogCache{entries: map[string]*list.Element{}}
	}
	cache := engine.transientCatalogs
	saved := cloneCatalogResult(*result)
	previous, found := engine.transientCachedLocked(key)
	if saved.Page > 1 && found {
		saved.Items = mergeNativeCatalog(previous.Items, saved.Items)
		if saved.Layout == "" {
			saved.Layout = previous.Layout
		}
		if saved.CategoryMeta == nil {
			saved.CategoryMeta = previous.CategoryMeta
		}
		if saved.Page < previous.Page {
			saved.HasMore = previous.HasMore
		}
		saved.Page = max(saved.Page, previous.Page)
	}
	if saved.Warning != "" {
		saved.HasMore = true
	}
	if len(saved.Items) > nativeCatalogMaxItems {
		saved.Items = saved.Items[:nativeCatalogMaxItems]
	}
	saved.Fresh = saved.Warning == ""
	result.Fresh = saved.Fresh
	if element := cache.entries[key]; element != nil {
		cache.lru.Remove(element)
	}
	entry := &transientCatalogEntry{key: key, result: saved, expiresAt: time.Now().Add(nativeCatalogTTL), revision: engine.downloader.providerRevision(nativeBaseSource(key))}
	cache.entries[key] = cache.lru.PushFront(entry)
	for len(cache.entries) > transientCatalogEntries {
		oldest := cache.lru.Back()
		delete(cache.entries, oldest.Value.(*transientCatalogEntry).key)
		cache.lru.Remove(oldest)
	}
}

func (engine *nativeEngine) clearTransientCatalogsLocked(source string) {
	cache := engine.transientCatalogs
	if cache == nil {
		return
	}
	if source == "" {
		engine.transientCatalogs = nil
		return
	}
	for key, element := range cache.entries {
		if nativeBaseSource(key) == source {
			cache.lru.Remove(element)
			delete(cache.entries, key)
		}
	}
}
