package core

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"time"
)

const nativeCatalogTTL = 15 * time.Minute
const nativeCatalogFlushDelay = 400 * time.Millisecond

const nativeProviderStatesFile = "provider-states.json"

type nativeCatalogState struct {
	PythonLead string    `json:"pythonLead,omitempty"`
	UpdatedAt  time.Time `json:"updatedAt"`
	Page       int       `json:"page"`
	HasMore    bool      `json:"hasMore"`
	Warning    string    `json:"warning,omitempty"`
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
	file, err := os.Open(filepath.Join(engine.cacheDirectory, "catalogs.json"))
	if err != nil {
		return
	}
	defer file.Close()
	body, err := io.ReadAll(io.LimitReader(file, nativeCatalogMaxBytes+1))
	if err != nil || len(body) > nativeCatalogMaxBytes {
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

func (engine *nativeEngine) nativeCached(source string) nativeCatalogResult {
	source = canonicalProviderSource(source)
	engine.mu.Lock()
	items := append([]LibraryDrama{}, engine.catalogs[source]...)
	state, found := engine.catalogStates[source]
	categories, version := engine.categoryOptions[source], engine.categoryVersions[source]
	saveErr := engine.catalogSaveError
	engine.mu.Unlock()
	for index := range items {
		items[index].Cover = engine.downloader.repairCover(items[index])
	}
	age := time.Since(state.UpdatedAt)
	result := nativeCatalogResult{
		Items: items, Page: max(1, state.Page), HasMore: !found || state.HasMore,
		Fresh:   len(items) > 0 && state.Warning == "" && !state.UpdatedAt.IsZero() && age >= 0 && age < nativeCatalogTTL,
		Warning: state.Warning,
	}
	if descriptor, ok := registeredDescriptor(source); ok && descriptor.python {
		if p, ok := engine.downloader.provider(source); ok && len(categories) > 0 && version == providerModuleVersion(p) {
			result.Categories = append([]Category(nil), categories...)
		} else {
			result.Fresh = false
		}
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
	if scope == nativeCacheSkip || !engine.catalogSaveAllowedLocked(ctx) {
		engine.mu.Unlock()
		return nil
	}
	previous := engine.catalogs[source]
	state := engine.catalogStates[source]
	var items []LibraryDrama
	if result.Page == 1 {
		pythonFirstPage := result.Categories != nil || state.PythonLead != ""
		if pythonFirstPage {
			state.Page = 1
			state.PythonLead = result.pythonLead
		}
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
		if !pythonFirstPage && len(previous) > 0 {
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
	engine.catalogs[source] = items
	engine.commitProviderStateLocked(source)
	if result.Warning != "" {
		result.Page = max(1, state.Page)
		result.HasMore = true
	}
	state.Page, state.HasMore = result.Page, result.HasMore
	state.Warning = result.Warning
	if result.Warning == "" {
		state.UpdatedAt = time.Now()
		result.Fresh = true
	}
	engine.catalogStates[source] = state
	if base, _, categorized := strings.Cut(source, "|"); categorized {
		engine.catalogs[base] = mergeNativeCatalog(engine.catalogs[base], items)
	}
	if scope == nativeCacheMemory {
		engine.markIncognitoSourceLocked(source)
		engine.mu.Unlock()
		return nil
	}
	snapshot := engine.takeCatalogSnapshotLocked()
	engine.mu.Unlock()
	err := engine.saveCatalogSnapshot(snapshot)
	result.saveError = err
	if err != nil {
		result.Warning = joinNativeWarnings(result.Warning, err.Error())
		result.Fresh, result.HasMore = false, true
	}
	return err
}

func (engine *nativeEngine) scheduleCatalogFlushLocked() {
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
	catalogs       nativeCatalogDisk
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
	snapshot := engine.takeCatalogSnapshotLocked()
	engine.mu.Unlock()
	return engine.saveCatalogSnapshot(snapshot)
}

func (engine *nativeEngine) takeCatalogSnapshotLocked() nativeCatalogWriteSnapshot {
	engine.cancelCatalogFlushLocked()
	trimNativeCatalogs(engine.catalogs)
	engine.catalogVersion++
	return engine.catalogDiskSnapshotLocked()
}

func (engine *nativeEngine) saveCatalogSnapshot(snapshot nativeCatalogWriteSnapshot) error {
	err, providerStatesBody, providerStatesSaved, written := engine.writeCatalogSnapshot(snapshot)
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
	if written && snapshot.version >= engine.catalogSaveVersion {
		engine.catalogSaveVersion = snapshot.version
		engine.catalogSaveError = err
	}
	return err
}

func (engine *nativeEngine) catalogDiskSnapshotLocked() nativeCatalogWriteSnapshot {
	catalogs := make(map[string][]LibraryDrama, len(engine.catalogs))
	for key, items := range engine.catalogs {
		if engine.skipDiskSourceLocked(key) {
			continue
		}
		copyItems := make([]LibraryDrama, len(items))
		for index, item := range items {
			copyItems[index] = cloneLibraryDrama(item)
		}
		catalogs[key] = copyItems
	}
	states := make(map[string]nativeCatalogState, len(engine.catalogStates))
	for key, state := range engine.catalogStates {
		if !engine.skipDiskSourceLocked(key) {
			states[key] = state
		}
	}
	categories := make(map[string][]Category, len(engine.categoryOptions))
	for key, items := range engine.categoryOptions {
		if !engine.skipDiskSourceLocked(key) {
			categories[key] = append([]Category(nil), items...)
		}
	}
	categoryVersions := make(map[string]string, len(engine.categoryVersions))
	for key, version := range engine.categoryVersions {
		if !engine.skipDiskSourceLocked(key) {
			categoryVersions[key] = version
		}
	}
	recommendations := make(map[string]nativeRecommendationState, len(engine.recommendations))
	for key, state := range engine.recommendations {
		if engine.skipDiskSourceLocked(key) {
			continue
		}
		state.Query = append(json.RawMessage(nil), state.Query...)
		state.Seen = append([]string(nil), state.Seen...)
		recommendations[key] = state
	}
	providerStates, providerSaved := engine.providerStatesSnapshotLocked()
	return nativeCatalogWriteSnapshot{
		catalogs: nativeCatalogDisk{Version: 3, Catalogs: catalogs, States: states, Categories: categories,
			CategoryVersions: categoryVersions, Recommendations: recommendations},
		providerStates: providerStates, providerSaved: providerSaved,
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

func (engine *nativeEngine) writeCatalogSnapshot(snapshot nativeCatalogWriteSnapshot) (error, []byte, bool, bool) {
	engine.catalogWriteMu.Lock()
	defer engine.catalogWriteMu.Unlock()
	if engine.catalogDiskClosed || snapshot.epoch != engine.catalogClearEpoch {
		return nil, nil, false, false
	}
	if snapshot.version <= engine.catalogWriteAttempt {
		return engine.catalogWriteError, nil, false, false
	}
	engine.catalogWriteAttempt = snapshot.version
	body, err := json.Marshal(snapshot.catalogs)
	if err == nil && len(body) > nativeCatalogMaxBytes {
		err = errNativeCatalogLimit
	}
	if err == nil {
		err = writeNativeCacheFileWithoutSync(filepath.Join(engine.cacheDirectory, "catalogs.json"), body)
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
	return err, providerStatesBody, providerStatesSaved, true
}

func moveLegacyNativeCache(directory, cache string) {
	if filepath.Clean(directory) == filepath.Clean(cache) {
		return
	}
	for _, name := range []string{"catalogs.json", "rankings.json", "covers-v1"} {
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
	for _, items := range engine.catalogs {
		for index := range items {
			if items[index].ID != drama.ID {
				continue
			}
			merged := MergeNativeDrama(items[index], drama)
			if !reflect.DeepEqual(items[index], merged) {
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
	engine.scheduleCatalogFlushLocked()
	return nil
}
