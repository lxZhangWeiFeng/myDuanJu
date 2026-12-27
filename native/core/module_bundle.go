package core

import (
	"archive/zip"
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"sort"
	"strings"
)

const (
	moduleBundleBytes         = 64 << 20
	moduleBundleExpandedBytes = 128 << 20
	moduleBundleEntries       = 4096
	moduleBundleItems         = 400
)

type nativeModuleBundleItem struct {
	Path   string            `json:"path"`
	ID     string            `json:"id,omitempty"`
	Module *nativeModuleInfo `json:"module,omitempty"`
	Error  string            `json:"error,omitempty"`
}

type moduleBundleCandidate struct {
	path                    string
	manifest, code, archive *zip.File
	err                     error
}

func moduleBundlePath(name string) string {
	name = strings.TrimPrefix(strings.ReplaceAll(name, `\`, "/"), "./")
	if !fs.ValidPath(name) || strings.ContainsAny(name, ":\r\n\x00") {
		return ""
	}
	for _, part := range strings.Split(name, "/") {
		if strings.HasPrefix(part, ".") || part == "__MACOSX" {
			return ""
		}
	}
	return name
}

func moduleBundleCandidates(reader io.ReaderAt, size int64, nested bool) ([]moduleBundleCandidate, error) {
	archive, err := zip.NewReader(reader, size)
	if err != nil && !errors.Is(err, zip.ErrInsecurePath) {
		return nil, errors.New("安装包不是有效的 zip 文件")
	}
	if len(archive.File) > moduleBundleEntries {
		return nil, fmt.Errorf("压缩包内文件超过 %d 个", moduleBundleEntries)
	}
	files := make(map[string]*zip.File)
	duplicates := make(map[string]bool)
	for _, file := range archive.File {
		if !file.Mode().IsRegular() {
			continue
		}
		name := moduleBundlePath(file.Name)
		if name == "" {
			continue
		}
		if _, exists := files[name]; exists {
			duplicates[name] = true
		}
		files[name] = file
	}
	var candidates []moduleBundleCandidate
	for name, file := range files {
		var candidate moduleBundleCandidate
		switch {
		case path.Base(name) == moduleManifest:
			folder, _ := path.Split(name)
			candidate = moduleBundleCandidate{path: name, manifest: file, code: files[folder+moduleEntry]}
			if duplicates[folder+moduleEntry] {
				candidate.err = errors.New("压缩包内有同名文件")
			}
		case nested && strings.EqualFold(path.Ext(name), ".zip"):
			candidate = moduleBundleCandidate{path: name, archive: file}
		default:
			continue
		}
		if duplicates[name] {
			candidate.err = errors.New("压缩包内有同名文件")
		}
		candidates = append(candidates, candidate)
	}
	if len(candidates) > moduleBundleItems {
		return nil, fmt.Errorf("压缩包内候选站源超过 %d 个", moduleBundleItems)
	}
	sort.Slice(candidates, func(i, j int) bool { return candidates[i].path < candidates[j].path })
	return candidates, nil
}

type moduleBundleBudget uint64

func (budget *moduleBundleBudget) read(file *zip.File, limit int) ([]byte, error) {
	if file != nil && file.UncompressedSize64 <= uint64(limit) {
		if file.UncompressedSize64 > uint64(*budget) {
			return nil, errors.New("压缩包内模块解压后过大")
		}
		*budget -= moduleBundleBudget(file.UncompressedSize64)
	}
	return readPackageFile(file, limit)
}

func (candidate moduleBundleCandidate) files(budget *moduleBundleBudget) ([]byte, []byte, error) {
	if candidate.err != nil {
		return nil, nil, candidate.err
	}
	if candidate.archive != nil {
		raw, err := budget.read(candidate.archive, modulePackageBytes)
		if err != nil {
			return nil, nil, err
		}
		inner, err := moduleBundleCandidates(bytes.NewReader(raw), int64(len(raw)), false)
		if err != nil {
			return nil, nil, err
		}
		if len(inner) != 1 {
			return nil, nil, errors.New("内层 ZIP 必须只包含一个站源")
		}
		candidate = inner[0]
		if candidate.err != nil {
			return nil, nil, candidate.err
		}
	}
	manifest, err := budget.read(candidate.manifest, moduleManifestBytes)
	if err != nil {
		return nil, nil, err
	}
	code, err := budget.read(candidate.code, moduleEntryBytes)
	return manifest, code, err
}

func (engine *nativeEngine) prepareModuleBundle(ctx context.Context, file string) (_ []nativeModuleBundleItem, err error) {
	handle, err := os.Open(file)
	if err != nil {
		return nil, errors.New("无法读取所选文件")
	}
	defer handle.Close()
	fileInfo, err := handle.Stat()
	if err != nil {
		return nil, err
	}
	if !fileInfo.Mode().IsRegular() || fileInfo.Size() > moduleBundleBytes {
		return nil, errors.New("安装包过大或无法读取")
	}
	candidates, err := moduleBundleCandidates(handle, fileInfo.Size(), true)
	if err != nil {
		return nil, err
	}
	if len(candidates) == 0 {
		return nil, errors.New("压缩包内没有找到站源")
	}
	folder, err := engine.modulePackageStageDir()
	if err != nil {
		return nil, err
	}
	budget := moduleBundleBudget(moduleBundleExpandedBytes)
	items := make([]nativeModuleBundleItem, 0, len(candidates))
	seen := make(map[string]int)
	staged := make([]string, 0, len(candidates))
	defer func() {
		if err != nil {
			_ = engine.discardModulePackages(staged)
		}
	}()
	for _, candidate := range candidates {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		item := nativeModuleBundleItem{Path: candidate.path}
		manifest, code, issue := candidate.files(&budget)
		var module *jsModule
		if issue == nil {
			module, issue = parseModule(manifest, code)
		}
		if issue == nil {
			issue = moduleConflict(module.manifest)
		}
		if issue != nil {
			item.Error = Truncate(issue.Error(), 1024)
			items = append(items, item)
			continue
		}
		id := module.manifest.ID
		item.ID = id
		if previous, duplicate := seen[id]; duplicate {
			item.Error = fmt.Sprintf("压缩包内站源标识 %q 重复", id)
			if other := &items[previous]; other.Module != nil {
				if err := engine.discardModulePackages([]string{other.Module.Token}); err != nil {
					return nil, err
				}
				other.Module, other.Error = nil, item.Error
			}
		} else {
			packaged, err := zipModuleFiles(manifest, code)
			if err != nil {
				return nil, err
			}
			info, err := engine.stageModulePackage(folder, packaged, module.manifest)
			if err != nil {
				return nil, err
			}
			staged = append(staged, info.Token)
			item.Module = &info
			seen[id] = len(items)
		}
		items = append(items, item)
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	return items, nil
}

func (engine *nativeEngine) discardModulePackages(tokens []string) error {
	if len(tokens) > backupModuleLimit {
		return errors.New("安装包数量过多")
	}
	folder := filepath.Join(engine.cacheDirectory, modulePackageFolder)
	var failure error
	for _, token := range tokens {
		if !modulePackageToken.MatchString(token) {
			continue
		}
		if err := os.Remove(filepath.Join(folder, token+".zip")); err != nil && !errors.Is(err, os.ErrNotExist) && failure == nil {
			failure = err
		}
	}
	return failure
}
