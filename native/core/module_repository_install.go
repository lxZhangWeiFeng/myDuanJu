package core

import (
	"archive/zip"
	"bytes"
	"context"
	"errors"
	"fmt"
	"path"
	"strings"
	"sync"
	"time"
)

const (
	moduleAssetMirrorBudget  = 30 * time.Second
	moduleAssetHeaderTimeout = 4 * time.Second
)

func (engine *nativeEngine) prepareRepositoryModule(ctx context.Context, id, repositoryID string, expected ...string) (nativeModuleInfo, error) {
	var expectedURL, expectedVersion string
	if len(expected) > 0 {
		expectedURL = expected[0]
	}
	if len(expected) > 1 {
		expectedVersion = expected[1]
	}
	r := engine.lockModuleRepositories()
	repo := r.find(repositoryID)
	r.mu.Unlock()
	if repo.ID == "" {
		return nativeModuleInfo{}, errors.New("订阅源已不存在")
	}
	if expectedURL != "" && expectedURL != repo.URL {
		return nativeModuleInfo{}, errors.New("订阅源地址已变更，请刷新后重试")
	}
	if !repo.available() {
		return nativeModuleInfo{}, errors.New("当前安装包未启用在线仓库")
	}
	index, err := engine.repositoryIndex(ctx, repo, false)
	if err != nil {
		return nativeModuleInfo{}, err
	}
	for _, entry := range index.items {
		if entry.ID != id {
			continue
		}
		if expectedVersion != "" && expectedVersion != entry.Version {
			return nativeModuleInfo{}, errors.New("模块版本已变化，请刷新后重试")
		}
		if entry.Runtime == moduleRuntimePython {
			return engine.prepareRepositoryPython(ctx, entry)
		}
		var raw []byte
		if entry.packageURL != "" {
			raw, err = engine.fetchRepositoryAsset(ctx, entry.packageURL, entry.digest, modulePackageBytes)
		} else {
			raw, err = engine.fetchRepositoryFiles(ctx, repo, index, entry)
		}
		if err != nil {
			return nativeModuleInfo{}, err
		}
		module, err := unpackModule(raw)
		if err != nil {
			return nativeModuleInfo{}, err
		}
		if module.manifest.ID != id {
			return nativeModuleInfo{}, fmt.Errorf("索引里的 %s 实际是模块 %s", id, module.manifest.ID)
		}
		if module.manifest.Version != entry.Version {
			return nativeModuleInfo{}, errors.New("安装包版本与索引不符")
		}
		return engine.stageValidatedModule(raw, module.manifest)
	}
	return nativeModuleInfo{}, fmt.Errorf("模块索引里没有 %s", id)
}

func (engine *nativeEngine) fetchRepositoryAsset(ctx context.Context, address, digest string, limit int) ([]byte, error) {
	candidates := repositoryAddresses(address)
	budget, headerTimeout := moduleFetchTimeout, time.Duration(0)
	if len(candidates) > 1 {
		budget, headerTimeout = moduleAssetMirrorBudget, moduleAssetHeaderTimeout
	}
	ctx, cancel := context.WithTimeout(ctx, budget)
	defer cancel()
	var failure error
	for _, candidate := range candidates {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		data, _, err := engine.fetchLimitedResource(ctx, candidate, limit, headerTimeout)
		if err == nil {
			if verifyModuleDigest(data, digest) {
				return data, nil
			}
			err = errors.New("文件校验不符")
		}
		failure = err
	}
	return nil, failure
}

func (engine *nativeEngine) fetchRepositoryFiles(ctx context.Context, repo ModuleRepository, index repositoryIndex, entry moduleIndexEntry) ([]byte, error) {
	var manifest, code []byte
	var manifestErr, codeErr error
	var group sync.WaitGroup
	if entry.manifestURL != "" {
		group.Go(func() {
			manifest, manifestErr = engine.fetchRepositoryAsset(ctx, entry.manifestURL, entry.SHA256[moduleManifest], moduleManifestBytes)
		})
		group.Go(func() {
			code, codeErr = engine.fetchRepositoryAsset(ctx, entry.entryURL, entry.SHA256[moduleEntry], moduleEntryBytes)
		})
	} else {
		mirror := 0
		if repo.ID == officialRepositoryID {
			mirror = index.mirror
		}
		group.Go(func() {
			manifest, manifestErr = engine.fetchIndexedFile(ctx, entry, mirror, moduleManifest, moduleManifestBytes)
		})
		group.Go(func() { code, codeErr = engine.fetchIndexedFile(ctx, entry, mirror, moduleEntry, moduleEntryBytes) })
	}
	group.Wait()
	if err := errors.Join(manifestErr, codeErr); err != nil {
		return nil, err
	}
	return zipModuleFiles(manifest, code)
}

func (engine *nativeEngine) prepareRepositoryPython(ctx context.Context, entry moduleIndexEntry) (nativeModuleInfo, error) {
	ctx, finish := engine.downloader.timePythonImport(ctx)
	defer finish()
	var script []byte
	var err error
	if entry.scriptURL != "" {
		script, err = engine.fetchRepositoryAsset(ctx, entry.scriptURL, entry.digest, pythonScriptLimit)
	} else {
		var data []byte
		data, err = engine.fetchRepositoryAsset(ctx, entry.packageURL, entry.digest, modulePackageBytes)
		if err == nil {
			script, err = pythonPackageScript(data)
		}
	}
	markPythonImport(ctx, "download")
	if err != nil {
		return nativeModuleInfo{}, err
	}
	return engine.stagePythonScript(ctx, script, entry.Name, &entry)
}

func pythonPackageScript(data []byte) ([]byte, error) {
	archive, err := zip.NewReader(bytes.NewReader(data), int64(len(data)))
	if err != nil {
		return nil, errors.New("Python 安装包不是有效的 zip 文件")
	}
	var script *zip.File
	for _, file := range archive.File {
		name := strings.TrimPrefix(strings.ReplaceAll(file.Name, `\`, "/"), "./")
		folder, base := path.Split(name)
		if base != pythonEntry || strings.Count(folder, "/") > 1 || name != path.Clean(name) || strings.HasPrefix(name, "../") || !file.Mode().IsRegular() {
			continue
		}
		if script != nil {
			return nil, errors.New("Python 安装包包含多个 main.py")
		}
		script = file
	}
	if script == nil {
		return nil, errors.New("Python 安装包缺少 main.py")
	}
	return readPackageFile(script, pythonScriptLimit)
}
