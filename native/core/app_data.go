package core

import (
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
)

func nativeTreeSize(root string) int64 {
	var total int64
	_ = filepath.WalkDir(root, func(_ string, entry fs.DirEntry, err error) error {
		if err != nil || entry.IsDir() || entry.Type()&os.ModeSymlink != 0 {
			return nil
		}
		if info, err := entry.Info(); err == nil {
			total += info.Size()
		}
		return nil
	})
	return total
}

func nativeClearDirectory(directory string, except ...string) []string {
	entries, err := os.ReadDir(directory)
	if err != nil {
		if os.IsNotExist(err) {
			return nil
		}
		return []string{directory + "：" + err.Error()}
	}
	var leftover []string
	for _, entry := range entries {
		if slices.Contains(except, entry.Name()) {
			continue
		}
		path := filepath.Join(directory, entry.Name())
		if err := os.RemoveAll(path); err != nil {
			leftover = append(leftover, path+"："+err.Error())
		}
	}
	return leftover
}

func (cache *nativeCoverCache) clear() error {
	cache.cancelPending()
	cache.diskMu.Lock()
	cache.mu.Lock()
	cancels := cache.cancelPendingLocked()
	clear(cache.entries)
	clear(cache.diskNodes)
	cache.diskLRU.Init()
	cache.size = 0
	clear(cache.memory)
	cache.memoryLRU.Init()
	cache.memorySize = 0
	cache.mu.Unlock()
	for _, cancel := range cancels {
		cancel()
	}
	err := os.RemoveAll(cache.directory)
	cache.diskMu.Unlock()
	return err
}

func (engine *nativeEngine) cacheBytes() int64 {
	return nativeTreeSize(engine.cacheDirectory)
}

func (engine *nativeEngine) clearCache() error {
	engine.downloads.mu.Lock()
	root := engine.downloads.root
	engine.downloads.mu.Unlock()
	if nativePathInside(engine.cacheDirectory, engine.directory) || nativePathInside(engine.cacheDirectory, root) {
		return errors.New("缓存目录包含应用数据，无法清理")
	}
	engine.mu.Lock()
	defer engine.mu.Unlock()
	engine.catalogWriteMu.Lock()
	defer engine.catalogWriteMu.Unlock()
	engine.catalogClearEpoch++
	clear(engine.catalogDirty)
	engine.cancelCatalogFlushLocked()
	engine.catalogWriteError = nil
	clear(engine.catalogSaveErrors)
	if engine.downloader != nil {
		unlockRankings := engine.downloader.rankings.beginDiskClear()
		defer unlockRankings()
	}
	var telegramErr error
	except := []string{filepath.Base(engine.covers.directory)}
	if engine.telegram != nil {
		telegramErr = engine.telegram.media.clear()
		except = append(except, filepath.Base(engine.telegram.media.directory))
	}
	coverErr := engine.covers.clear()
	engine.clearTransientCatalogsLocked("")
	engine.clearAllDramaCaches()
	leftover := nativeClearDirectory(engine.cacheDirectory, except...)
	if coverErr != nil || telegramErr != nil || len(leftover) > 0 {
		return errors.New("部分缓存正在使用，未能全部清理")
	}
	return nil
}

func (engine *nativeEngine) deleteAllData() ([]string, error) {
	manager := engine.downloads
	engine.mu.Lock()
	defer engine.mu.Unlock()
	manager.mu.Lock()
	if manager.moving {
		manager.mu.Unlock()
		return nil, errors.New("下载目录正在处理，请稍后重试")
	}
	if len(manager.converting) > 0 {
		manager.mu.Unlock()
		return nil, errors.New("请等待下载的分集处理完成后再删除")
	}
	engine.cancelCatalogFlushLocked()
	engine.catalogClosed = true
	engine.catalogVersion++
	engine.catalogSaveVersion = engine.catalogVersion
	engine.providerSaveVersion = engine.catalogVersion
	engine.catalogWriteMu.Lock()
	engine.catalogDiskClosed = true
	if engine.catalogVersion > engine.catalogWriteAttempt {
		engine.catalogWriteAttempt = engine.catalogVersion
	}
	engine.catalogWriteMu.Unlock()
	engine.clearTransientCatalogsLocked("")
	engine.clearAllDramaCaches()
	manager.moving = true
	for _, cancel := range manager.active {
		cancel()
	}
	root := manager.root
	manager.mu.Unlock()
	manager.workers.Wait()
	var leftover []string
	if engine.telegram != nil {
		engine.telegram.operationMu.Lock()
		defer engine.telegram.operationMu.Unlock()
		resumeTelegram := engine.telegram.suspendConnections()
		defer resumeTelegram()
		engine.telegram.stop()
		if err := engine.telegram.media.clear(); err != nil {
			leftover = append(leftover, err.Error())
		}
		engine.telegram.mu.Lock()
		engine.telegram.credentials = telegramCredentials{}
		engine.telegram.status = telegramAuthStatus{State: "unconfigured"}
		clear(engine.telegram.channels)
		clear(engine.telegram.users)
		clear(engine.telegram.details)
		engine.telegram.mu.Unlock()
	}
	if engine.store != nil {
		if err := engine.store.close(); err != nil {
			leftover = append(leftover, err.Error())
		}
	}
	if filepath.IsAbs(root) && filepath.Dir(root) != root {
		if err := os.RemoveAll(root); err != nil {
			leftover = append(leftover, root+"："+err.Error())
		}
	}
	leftover = append(leftover, nativeClearDirectory(engine.cacheDirectory)...)
	leftover = append(leftover, nativeClearDirectory(engine.directory)...)
	if engine.store != nil {
		return leftover, engine.store.reopen()
	}
	return leftover, nil
}
