package core

import (
	"bytes"
	"context"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"
)

const nativeCatalogTTL = 15 * time.Minute
const nativeCatalogFlushDelay = 400 * time.Millisecond

const nativeProviderStatesFile = "provider-states.json"
const nativeCatalogShards = "catalogs-v1"

type nativeCatalogState struct {
	Note         string       `json:"note,omitempty"`
	Layout       string       `json:"layout,omitempty"`
	CategoryMeta *CatalogMeta `json:"categoryMeta,omitempty"`
	UpdatedAt    time.Time    `json:"updatedAt"`
	Page         int          `json:"page"`
	HasMore      bool         `json:"hasMore"`
	Warning      string       `json:"warning,omitempty"`
}

type nativeCatalogDisk struct {
	Version          int                                  `json:"version"`
	Catalogs         map[string][]LibraryDrama            `json:"catalogs"`
	States           map[string]nativeCatalogState        `json:"states"`
	Categories       map[string][]Category                `json:"categories,omitempty"`
	CategoryVersions map[string]string                    `json:"categoryVersions,omitempty"`
	HongguoApp       json.RawMessage                      `json:"hongguoApp,omitempty"`
	ProviderStates   map[string]json.RawMessage           `json:"providerStates,omitempty"`
	Recommendations  map[string]nativeRecommendationState `json:"recommendations,omitempty"`
}

func (engine *nativeEngine) commitProviderStateLocked(source string) {
	source, _, _ = strings.Cut(source, "|")
	p, ok := engine.downloader.provider(source)
	if !ok {
		return
	}
	stateful, ok := providerAs[CatalogStateful](p)
	if !ok {
		return
	}
	if engine.providerStates == nil {
		engine.providerStates = map[string]json.RawMessage{}
	}
	if raw := stateful.CatalogState(); len(raw) > 0 {
		engine.providerStates[p.Descriptor().ID] = raw
	} else {
		delete(engine.providerStates, p.Descriptor().ID)
	}
}

func (engine *nativeEngine) restoreProviderStates(disk nativeCatalogDisk) {
	if engine.downloader == nil {
		return
	}
	states := disk.ProviderStates
	if _, ok := states["hongguo"]; !ok && len(disk.HongguoApp) > 0 {
		if states == nil {
			states = map[string]json.RawMessage{}
		}
		states["hongguo"] = disk.HongguoApp
	}
	if body, err := os.ReadFile(filepath.Join(engine.directory, nativeProviderStatesFile)); err == nil {
		var saved map[string]json.RawMessage
		if json.Unmarshal(body, &saved) == nil {
			states, engine.providerStatesSaved = saved, body
		}
	}
	defer engine.writeProviderStatesLocked()
	for source, raw := range states {
		if p, ok := engine.downloader.provider(source); ok {
			if stateful, ok := providerAs[CatalogStateful](p); ok {
				stateful.RestoreCatalogState(raw)
				engine.commitProviderStateLocked(source)
			}
		}
	}
}

func (engine *nativeEngine) writeProviderStatesLocked() error {
	filtered := make(map[string]json.RawMessage, len(engine.providerStates))
	for source, raw := range engine.providerStates {
		if !engine.skipDiskSourceLocked(source) {
			filtered[source] = raw
		}
	}
	body, err := json.Marshal(filtered)
	if err != nil || len(filtered) == 0 || bytes.Equal(body, engine.providerStatesSaved) {
		return err
	}
	if err = nativeDownloadWrite(filepath.Join(engine.directory, nativeProviderStatesFile), body); err == nil {
		engine.providerStatesSaved = body
	}
	return err
}

func (engine *nativeEngine) loadCatalogCache() {
	var legacyStates nativeCatalogDisk
	defer func() { engine.restoreProviderStates(legacyStates) }()
	defer engine.loadCatalogShards()
	body, err := readNativeCatalogFile(filepath.Join(engine.cacheDirectory, "catalogs.json"))
	if err != nil {
		return
	}
	var disk nativeCatalogDisk
	if json.Unmarshal(body, &disk) == nil && (disk.Version == 2 || disk.Version == 3) {
		if disk.Catalogs != nil {
			engine.catalogs = disk.Catalogs
			trimNativeCatalogs(engine.catalogs)
			for _, items := range engine.catalogs {
				for index := range items {
					items[index] = migrateNativeDrama(items[index])
				}
			}
		}
		if disk.States != nil {
			engine.catalogStates = disk.States
		}
		engine.categoryOptions = disk.Categories
		engine.categoryVersions = disk.CategoryVersions
		engine.recommendations = make(map[string]nativeRecommendationState)
		for key, state := range disk.Recommendations {
			source, genre, current := strings.Cut(key, "|recommendation:")
			if !current {
				source, genre = "hongguo", key
			}
			if recommender, err := engine.recommender(source); err == nil && state.Page > 0 && recommender.ValidRecommendation(genre, state.Query) == nil {
				engine.recommendations[nativeRecommendationKey(source, genre)] = state
			}
		}
		legacyStates = nativeCatalogDisk{HongguoApp: disk.HongguoApp, ProviderStates: disk.ProviderStates}
		return
	}
	var legacy map[string][]LibraryDrama
	if json.Unmarshal(body, &legacy) == nil && legacy != nil {
		engine.catalogs = legacy
		trimNativeCatalogs(engine.catalogs)
		for _, items := range engine.catalogs {
			for index := range items {
				items[index] = migrateNativeDrama(items[index])
			}
		}

	}
}

func readNativeCatalogFile(path string) ([]byte, error) {
	file, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	body, err := io.ReadAll(io.LimitReader(file, nativeCatalogMaxBytes+1))
	if len(body) > nativeCatalogMaxBytes {
		return nil, errNativeCatalogLimit
	}
	return body, err
}

func nativeCatalogShardPath(cache, source string) string {
	return filepath.Join(cache, nativeCatalogShards, hex.EncodeToString([]byte(source))+".json")
}

func replaceNativeCatalogSource[T any](dst map[string]T, src map[string]T, source string) map[string]T {
	if dst == nil {
		dst = make(map[string]T)
	}
	for key := range dst {
		if nativeBaseSource(key) == source {
			delete(dst, key)
		}
	}
	for key, value := range src {
		if nativeBaseSource(key) == source {
			dst[key] = value
		}
	}
	return dst
}

func (engine *nativeEngine) loadCatalogShards() {
	root := filepath.Join(engine.cacheDirectory, nativeCatalogShards)
	files, _ := os.ReadDir(root)
	for _, file := range files {
		name, ok := strings.CutSuffix(file.Name(), ".json")
		if !ok || file.IsDir() {
			continue
		}
		source, err := hex.DecodeString(name)
		if err != nil || len(source) == 0 {
			continue
		}
		body, err := readNativeCatalogFile(filepath.Join(root, file.Name()))
		var disk nativeCatalogDisk
		if err != nil || json.Unmarshal(body, &disk) != nil || disk.Version != 3 {
			continue
		}
		trimNativeCatalogs(disk.Catalogs)
		for _, items := range disk.Catalogs {
			for index := range items {
				items[index] = migrateNativeDrama(items[index])
			}
		}
		for key, state := range disk.Recommendations {
			base, genre, ok := strings.Cut(key, "|recommendation:")
			recommender, err := engine.recommender(base)
			if !ok || err != nil || state.Page <= 0 || recommender.ValidRecommendation(genre, state.Query) != nil {
				delete(disk.Recommendations, key)
			}
		}
		base := string(source)
		engine.catalogs = replaceNativeCatalogSource(engine.catalogs, disk.Catalogs, base)
		engine.catalogStates = replaceNativeCatalogSource(engine.catalogStates, disk.States, base)
		engine.categoryOptions = replaceNativeCatalogSource(engine.categoryOptions, disk.Categories, base)
		engine.categoryVersions = replaceNativeCatalogSource(engine.categoryVersions, disk.CategoryVersions, base)
		engine.recommendations = replaceNativeCatalogSource(engine.recommendations, disk.Recommendations, base)
	}
}

func trimNativeCatalogs(catalogs map[string][]LibraryDrama) {
	for key, items := range catalogs {
		if len(items) > nativeCatalogMaxItems {
			catalogs[key] = append([]LibraryDrama(nil), items[:nativeCatalogMaxItems]...)
		}
	}
}

func migrateNativeDrama(drama LibraryDrama) LibraryDrama {
	if drama.MetadataSchema == 0 && drama.Source == "huangdou" && drama.VIP != nil && !*drama.VIP {
		drama.VIP = nil
	}
	drama.MetadataSchema = 1
	return drama
}

func (engine *nativeEngine) nativeCached(source string, transientOnly ...bool) nativeCatalogResult {
	source = canonicalProviderSource(source)
	engine.mu.Lock()
	if cached, found := engine.transientCachedLocked(source); found {
		engine.mu.Unlock()
		for index := range cached.Items {
			cached.Items[index].Cover = engine.downloader.repairCover(cached.Items[index])
		}
		return cached
	}
	if len(transientOnly) > 0 && transientOnly[0] {
		engine.mu.Unlock()
		return nativeCatalogResult{Items: []LibraryDrama{}, Page: 1, HasMore: true}
	}
	items := append([]LibraryDrama{}, engine.catalogs[source]...)
	state, found := engine.catalogStates[source]
	saveErr := engine.catalogSaveErrors[nativeBaseSource(source)]
	engine.mu.Unlock()
	for index := range items {
		items[index].Cover = engine.downloader.repairCover(items[index])
	}
	age := time.Since(state.UpdatedAt)
	result := nativeCatalogResult{
		Items: items, Page: max(1, state.Page), HasMore: !found || state.HasMore,
		Fresh:   len(items) > 0 && state.Warning == "" && !state.UpdatedAt.IsZero() && age >= 0 && age < nativeCatalogTTL,
		Warning: state.Warning, Note: state.Note, Layout: state.Layout, CategoryMeta: normalizeCatalogMeta(state.CategoryMeta),
	}
	if saveErr != nil {
		result.Warning = joinNativeWarnings(result.Warning, saveErr.Error())
		result.saveError = saveErr
		result.Fresh, result.HasMore = false, true
	}
	return result
}

func mergeNativeCatalog(first, second []LibraryDrama) []LibraryDrama {
	items := append([]LibraryDrama{}, first...)
	indices := make(map[string]int, len(items))
	for index, item := range items {
		indices[item.ID] = index
	}
	for _, item := range second {
		if index, found := indices[item.ID]; found {
			items[index] = MergeNativeDrama(items[index], item)
		} else {
			indices[item.ID] = len(items)
			items = append(items, item)
		}
	}
	return items
}

func MergeNativeDrama(previous, fresh LibraryDrama) LibraryDrama {
	previous, fresh = migrateNativeDrama(previous), migrateNativeDrama(fresh)
	if previous.ID != "" && fresh.ID != previous.ID {
		return fresh
	}
	if fresh.Source == "" {
		fresh.Source = previous.Source
	}
	if fresh.SourceID == "" {
		fresh.SourceID = previous.SourceID
	}
	if fresh.Title == "" || fresh.Title == "短剧" {
		fresh.Title = previous.Title
	}
	if fresh.Description == "" {
		fresh.Description = previous.Description
	}
	if fresh.Cover == "" {
		fresh.Cover = previous.Cover
	}
	if fresh.Category == "" || nativeGenericCategory(fresh.Category) && previous.Category != "" && !nativeGenericCategory(previous.Category) {
		fresh.Category = previous.Category
	}
	if fresh.Episodes == 0 {
		fresh.Episodes = previous.Episodes
	}
	if fresh.VIP == nil {
		fresh.VIP = previous.VIP
	}
	if fresh.Heat == "" {
		fresh.Heat = previous.Heat
	}
	if fresh.Views == "" {
		fresh.Views = previous.Views
	}
	if fresh.OnlineDate == "" {
		fresh.OnlineDate = previous.OnlineDate
	}
	if fresh.Score == "" {
		fresh.Score = previous.Score
	}
	if len(fresh.Tags) == 0 {
		fresh.Tags = previous.Tags
	}
	if fresh.ReleaseStatus == "" || fresh.ReleaseStatus == "unknown" {
		fresh.ReleaseStatus = previous.ReleaseStatus
	}
	if fresh.Badge == "" {
		fresh.Badge = previous.Badge
	}
	if fresh.Remark == "" {
		fresh.Remark = previous.Remark
	}
	if fresh.Kind == "" {
		fresh.Kind = previous.Kind
	}
	if fresh.Layout == "" {
		fresh.Layout = previous.Layout
	}
	if fresh.Open == "" {
		fresh.Open = previous.Open
	}
	if fresh.ChildCategory == "" {
		fresh.ChildCategory = previous.ChildCategory
	}
	if fresh.ChildLayout == "" {
		fresh.ChildLayout = previous.ChildLayout
	}
	return fresh
}

func nativeGenericCategory(category string) bool {
	switch category {
	case "短剧", "真人剧", "漫剧", "AI剧", "AI 剧", "AI短剧", "AI 短剧", "AI漫剧", "AI 漫剧":
		return true
	}
	return false
}

type nativeCatalogEpochKey struct{}

func (engine *nativeEngine) withCatalogEpoch(ctx context.Context) context.Context {
	engine.mu.Lock()
	epoch := engine.catalogClearEpoch
	engine.mu.Unlock()
	return context.WithValue(ctx, nativeCatalogEpochKey{}, epoch)
}

func (engine *nativeEngine) catalogSaveAllowedLocked(ctx context.Context) bool {
	epoch, tracked := ctx.Value(nativeCatalogEpochKey{}).(uint64)
	return !engine.catalogClosed && (!tracked || epoch == engine.catalogClearEpoch)
}

func (engine *nativeEngine) saveCatalogCache(ctx context.Context, source string, result *nativeCatalogResult) error {
	engine.mu.Lock()
	scope := engine.downloader.cacheScope(ctx, source)
	revision, tracked := ctx.Value(catalogProviderRevisionKey{}).(uint64)
	if scope == nativeCacheSkip || !engine.catalogSaveAllowedLocked(ctx) || tracked && revision != engine.downloader.providerRevision(nativeBaseSource(source)) {
		engine.mu.Unlock()
		return nil
	}
	requestedPage := result.Page
	explicitTransient, _ := ctx.Value(transientCatalogKey{}).(bool)
	_, transientFound := engine.transientCachedLocked(source)
	if explicitTransient || engine.transientCatalogKeyLocked(source) || !strings.Contains(source, "|") && (slices.ContainsFunc(result.Items, func(item LibraryDrama) bool { return item.Open == "collection" }) || requestedPage > 1 && transientFound) {
		if !explicitTransient && requestedPage > 1 && !transientFound && len(engine.catalogs[source]) > 0 {
			state := engine.catalogStates[source]
			previous := nativeCatalogResult{Items: engine.catalogs[source], Page: max(1, state.Page), HasMore: state.HasMore, Warning: state.Warning, Note: state.Note, Layout: state.Layout, CategoryMeta: state.CategoryMeta}
			engine.saveTransientCatalogLocked(source, &previous)
		}
		engine.saveTransientCatalogLocked(source, result)
		if scope == nativeCacheMemory {
			engine.markIncognitoSourceLocked(source)
		}
		engine.mu.Unlock()
		return nil
	}
	if requestedPage == 1 {
		engine.removeTransientCatalogLocked(source)
	}
	previous := engine.catalogs[source]
	state := engine.catalogStates[source]
	previousPage := state.Page
	var items []LibraryDrama
	if result.Page == 1 {
		items = result.Items
		if len(previous) > 0 {
			old := make(map[string]LibraryDrama, len(previous))
			for _, item := range previous {
				old[item.ID] = item
			}
			for index, item := range items {
				items[index] = MergeNativeDrama(old[item.ID], item)
			}
		}
		if len(previous) > 0 {
			fresh := make(map[string]bool, len(items))
			for _, item := range items {
				fresh[item.ID] = true
			}
			for _, item := range previous {
				if !fresh[item.ID] {
					items = append(items, item)
				}
			}
			result.Items = items
			result.Page = max(1, state.Page)
			descriptor, _ := registeredDescriptor(source)
			if !descriptor.ContinuousFeed && state.Page > 1 {
				result.HasMore = state.HasMore
			}
		}
	} else {
		items = mergeNativeCatalog(previous, result.Items)
		if result.Page < state.Page {
			result.Page, result.HasMore = state.Page, state.HasMore
		}
	}
	engine.catalogs[source] = items[:min(len(items), nativeCatalogMaxItems):min(len(items), nativeCatalogMaxItems)]
	engine.commitProviderStateLocked(source)
	if result.Warning != "" {
		result.Page = max(1, state.Page)
		result.HasMore = true
	}
	state.Page, state.HasMore = result.Page, result.HasMore
	state.Warning = result.Warning
	if result.Warning == "" {
		if requestedPage == 1 {
			state.Note, state.Layout, state.CategoryMeta = result.Note, result.Layout, normalizeCatalogMeta(result.CategoryMeta)
		} else if requestedPage >= previousPage {
			state.Note = result.Note
			if result.Layout != "" {
				state.Layout = result.Layout
			}
			if result.CategoryMeta != nil {
				state.CategoryMeta = normalizeCatalogMeta(result.CategoryMeta)
			}
		}
		state.UpdatedAt = time.Now()
		result.Fresh = true
	}
	engine.catalogStates[source] = state
	if base, _, categorized := strings.Cut(source, "|"); categorized {
		searchable := items
		if slices.ContainsFunc(items, func(item LibraryDrama) bool { return item.Open == "collection" }) {
			searchable = make([]LibraryDrama, 0, len(items))
			for _, item := range items {
				if item.Open != "collection" {
					searchable = append(searchable, item)
				}
			}
		}
		combined := mergeNativeCatalog(engine.catalogs[base], searchable)
		engine.catalogs[base] = combined[:min(len(combined), nativeCatalogMaxItems)]
	}
	if scope == nativeCacheMemory {
		engine.markIncognitoSourceLocked(source)
		engine.mu.Unlock()
		return nil
	}
	engine.scheduleCatalogFlushLocked(source)
	engine.mu.Unlock()
	return nil
}

func (engine *nativeEngine) scheduleCatalogFlushLocked(sources ...string) {
	for _, source := range sources {
		engine.markCatalogDirtyLocked(source)
	}
	if engine.catalogFlush != nil || engine.catalogClosed {
		return
	}
	epoch := engine.catalogClearEpoch
	var timer *time.Timer
	timer = time.AfterFunc(nativeCatalogFlushDelay, func() {
		engine.mu.Lock()
		if engine.catalogFlush != timer || engine.catalogClearEpoch != epoch {
			engine.mu.Unlock()
			return
		}
		snapshot := engine.takeCatalogSnapshotLocked()
		engine.mu.Unlock()
		_ = engine.saveCatalogSnapshot(snapshot)
	})
	engine.catalogFlush = timer
}

func (engine *nativeEngine) cancelCatalogFlushLocked() {
	if engine.catalogFlush != nil {
		engine.catalogFlush.Stop()
		engine.catalogFlush = nil
	}
}

type nativeCatalogWriteSnapshot struct {
	shards         map[string]nativeCatalogDisk
	dirty          map[string]uint64
	providerStates map[string]json.RawMessage
	providerSaved  []byte
	version        uint64
	epoch          uint64
}

func (engine *nativeEngine) writeCatalogDisk(ctx context.Context) error {
	engine.mu.Lock()
	if !engine.catalogSaveAllowedLocked(ctx) {
		engine.mu.Unlock()
		return nil
	}
	for source, err := range engine.catalogSaveErrors {
		if !errors.Is(err, errNativeCatalogLimit) && !engine.skipDiskSourceLocked(source) {
			engine.markCatalogDirtyLocked(source)
		}
	}
	snapshot := engine.takeCatalogSnapshotLocked()
	engine.mu.Unlock()
	return engine.saveCatalogSnapshot(snapshot)
}

func (engine *nativeEngine) takeCatalogSnapshotLocked() nativeCatalogWriteSnapshot {
	engine.cancelCatalogFlushLocked()
	engine.catalogVersion++
	return engine.catalogDiskSnapshotLocked()
}

func (engine *nativeEngine) saveCatalogSnapshot(snapshot nativeCatalogWriteSnapshot) error {
	err, providerStatesBody, providerStatesSaved, failures := engine.writeCatalogSnapshot(snapshot)
	err = nativeSaveError("剧库", err)
	engine.mu.Lock()
	defer engine.mu.Unlock()
	if snapshot.epoch != engine.catalogClearEpoch || engine.catalogClosed {
		return nil
	}
	if providerStatesSaved && snapshot.version >= engine.providerSaveVersion {
		engine.providerStatesSaved = providerStatesBody
		engine.providerSaveVersion = snapshot.version
	}
	if failures != nil && snapshot.version >= engine.catalogSaveVersion {
		engine.catalogSaveVersion = snapshot.version
		for source, revision := range snapshot.dirty {
			if engine.catalogDirty[source] != revision {
				continue
			}
			delete(engine.catalogDirty, source)
			if failure := failures[source]; failure != nil {
				if engine.catalogSaveErrors == nil {
					engine.catalogSaveErrors = make(map[string]error)
				}
				engine.catalogSaveErrors[source] = nativeSaveError("剧库", failure)
			} else {
				delete(engine.catalogSaveErrors, source)
			}
		}
	}
	return err
}

func (engine *nativeEngine) markCatalogDirtyLocked(source string) {
	if engine.catalogDirty == nil {
		engine.catalogDirty = make(map[string]uint64)
	}
	engine.catalogDirty[nativeBaseSource(source)] = engine.catalogVersion + 1
}

func copyNativeCatalogValues[T any](values map[string]T, shards map[string]nativeCatalogDisk, set func(*nativeCatalogDisk, string, T)) {
	for key, value := range values {
		if shard, ok := shards[nativeBaseSource(key)]; ok {
			set(&shard, key, value)
			shards[nativeBaseSource(key)] = shard
		}
	}
}

func (engine *nativeEngine) catalogDiskSnapshotLocked() nativeCatalogWriteSnapshot {
	shards := make(map[string]nativeCatalogDisk)
	dirty := make(map[string]uint64)
	for source, revision := range engine.catalogDirty {
		if engine.skipDiskSourceLocked(source) {
			continue
		}
		dirty[source] = revision
		shards[source] = nativeCatalogDisk{Version: 3,
			Catalogs: make(map[string][]LibraryDrama), States: make(map[string]nativeCatalogState),
			Categories: make(map[string][]Category), CategoryVersions: make(map[string]string),
			Recommendations: make(map[string]nativeRecommendationState)}
	}
	copyNativeCatalogValues(engine.catalogs, shards, func(disk *nativeCatalogDisk, key string, items []LibraryDrama) {
		copyItems := make([]LibraryDrama, min(len(items), nativeCatalogMaxItems))
		for index, item := range items[:len(copyItems)] {
			copyItems[index] = cloneLibraryDrama(item)
		}
		disk.Catalogs[key] = copyItems
	})
	copyNativeCatalogValues(engine.catalogStates, shards, func(disk *nativeCatalogDisk, key string, state nativeCatalogState) {
		state.CategoryMeta = normalizeCatalogMeta(state.CategoryMeta)
		disk.States[key] = state
	})
	copyNativeCatalogValues(engine.categoryOptions, shards, func(disk *nativeCatalogDisk, key string, items []Category) {
		disk.Categories[key] = cloneCategories(items)
	})
	copyNativeCatalogValues(engine.categoryVersions, shards, func(disk *nativeCatalogDisk, key, version string) {
		disk.CategoryVersions[key] = version
	})
	copyNativeCatalogValues(engine.recommendations, shards, func(disk *nativeCatalogDisk, key string, state nativeRecommendationState) {
		state.Query, state.Seen = slices.Clone(state.Query), slices.Clone(state.Seen)
		disk.Recommendations[key] = state
	})
	providerStates, providerSaved := engine.providerStatesSnapshotLocked()
	return nativeCatalogWriteSnapshot{
		shards: shards, dirty: dirty, providerStates: providerStates, providerSaved: providerSaved,
		version: engine.catalogVersion, epoch: engine.catalogClearEpoch,
	}
}

func (engine *nativeEngine) providerStatesSnapshotLocked() (map[string]json.RawMessage, []byte) {
	states := make(map[string]json.RawMessage, len(engine.providerStates))
	for source, raw := range engine.providerStates {
		if !engine.skipDiskSourceLocked(source) {
			states[source] = append(json.RawMessage(nil), raw...)
		}
	}
	return states, append([]byte(nil), engine.providerStatesSaved...)
}

func (engine *nativeEngine) writeCatalogSnapshot(snapshot nativeCatalogWriteSnapshot) (error, []byte, bool, map[string]error) {
	engine.catalogWriteMu.Lock()
	defer engine.catalogWriteMu.Unlock()
	if engine.catalogDiskClosed || snapshot.epoch != engine.catalogClearEpoch {
		return nil, nil, false, nil
	}
	if snapshot.version <= engine.catalogWriteAttempt {
		return engine.catalogWriteError, nil, false, nil
	}
	engine.catalogWriteAttempt = snapshot.version
	failures := make(map[string]error)
	var err error
	for source, shard := range snapshot.shards {
		body, writeErr := json.Marshal(shard)
		if writeErr == nil && len(body) > nativeCatalogMaxBytes {
			writeErr = errNativeCatalogLimit
		}
		if writeErr == nil {
			writeErr = writeNativeCacheFileWithoutSync(nativeCatalogShardPath(engine.cacheDirectory, source), body)
		}
		if writeErr != nil {
			failures[source] = writeErr
			err = errors.Join(err, writeErr)
		}
	}
	states, saved := snapshot.providerStates, snapshot.providerSaved
	providerStatesBody := []byte(nil)
	providerStatesSaved := false
	if len(states) > 0 {
		var stateErr error
		providerStatesBody, stateErr = json.Marshal(states)
		if stateErr == nil && !bytes.Equal(providerStatesBody, saved) {
			stateErr = nativeDownloadWrite(filepath.Join(engine.directory, nativeProviderStatesFile), providerStatesBody)
		}
		providerStatesSaved = stateErr == nil
		if err == nil {
			err = stateErr
		}
	}
	engine.catalogWriteError = err
	return err, providerStatesBody, providerStatesSaved, failures
}

func moveLegacyNativeCache(directory, cache string) {
	if filepath.Clean(directory) == filepath.Clean(cache) {
		return
	}
	for _, name := range []string{"catalogs.json", nativeCatalogShards, "rankings.json", "covers-v1", "tg-media-v1"} {
		legacy, target := filepath.Join(directory, name), filepath.Join(cache, name)
		if _, err := os.Lstat(target); os.IsNotExist(err) && os.Rename(legacy, target) == nil {
			continue
		}
		_ = os.RemoveAll(legacy)
	}
}

func writeNativeCacheFile(path string, data []byte) error {
	return writeNativeCacheFileAtomic(path, data, true)
}

func writeNativeCacheFileWithoutSync(path string, data []byte) error {
	return writeNativeCacheFileAtomic(path, data, false)
}

func writeNativeCacheFileAtomic(path string, data []byte, syncFile bool) error {
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return err
	}
	temporary, err := os.CreateTemp(filepath.Dir(path), ".cache-write-*")
	if err != nil {
		return err
	}
	defer os.Remove(temporary.Name())
	_, writeErr := temporary.Write(data)
	if writeErr == nil && syncFile {
		writeErr = temporary.Sync()
	}
	closeErr := temporary.Close()
	if writeErr != nil {
		return writeErr
	}
	if closeErr != nil {
		return closeErr
	}
	return os.Rename(temporary.Name(), path)
}

func (engine *nativeEngine) saveDetailMetadata(ctx context.Context, drama LibraryDrama) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	engine.mu.Lock()
	defer engine.mu.Unlock()
	if err := ctx.Err(); err != nil {
		return err
	}
	if !engine.catalogSaveAllowedLocked(ctx) {
		return nil
	}
	source := canonicalProviderSource(drama.Source)
	if source == "" {
		source = SourceFromDramaID(drama.ID)
	}
	scope := engine.downloader.cacheScope(ctx, source)
	if scope == nativeCacheSkip {
		return nil
	}
	changed := false
	for key, items := range engine.catalogs {
		if key != source && !strings.HasPrefix(key, source+"|") {
			continue
		}
		for index := range items {
			if items[index].ID != drama.ID {
				continue
			}
			merged := MergeNativeDrama(items[index], drama)
			if !sameLibraryDrama(items[index], merged) {
				items[index] = merged
				changed = true
			}
		}
	}
	if !changed {
		return nil
	}
	if scope == nativeCacheMemory {
		engine.markIncognitoSourceLocked(source)
		return nil
	}
	engine.scheduleCatalogFlushLocked(source)
	return nil
}

func sameLibraryDrama(a, b LibraryDrama) bool {
	return a.MetadataSchema == b.MetadataSchema && a.ID == b.ID && a.Source == b.Source &&
		a.SourceID == b.SourceID && a.Title == b.Title && a.Description == b.Description &&
		a.Cover == b.Cover && a.Episodes == b.Episodes && a.Category == b.Category &&
		(a.VIP == b.VIP || a.VIP != nil && b.VIP != nil && *a.VIP == *b.VIP) &&
		a.Heat == b.Heat && a.Views == b.Views && a.OnlineDate == b.OnlineDate && a.Score == b.Score &&
		slices.Equal(a.Tags, b.Tags) && a.ReleaseStatus == b.ReleaseStatus && a.Badge == b.Badge &&
		a.Remark == b.Remark && a.Kind == b.Kind && a.Layout == b.Layout && a.Open == b.Open && a.ChildCategory == b.ChildCategory && a.ChildLayout == b.ChildLayout
}
