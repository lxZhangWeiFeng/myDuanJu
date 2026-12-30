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
	"time"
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

func (engine *nativeEngine) pruneModuleBundleExports() {
	entries, err := os.ReadDir(engine.cacheDirectory)
	if err != nil {
		return
	}
	cutoff := time.Now().Add(-modulePackageTTL)
	for _, entry := range entries {
		if !strings.HasPrefix(entry.Name(), "module-bundle-") || !strings.HasSuffix(entry.Name(), ".zip") {
			continue
		}
		if info, err := entry.Info(); err == nil && info.Mode().IsRegular() && info.ModTime().Before(cutoff) {
			_ = os.Remove(filepath.Join(engine.cacheDirectory, entry.Name()))
		}
	}
}

func (engine *nativeEngine) exportModuleBundle(ctx context.Context, ids []string) (_ string, err error) {
	if len(ids) == 0 {
		return "", errors.New("请选择要导出的站源")
	}
	if len(ids) > moduleBundleItems {
		return "", fmt.Errorf("一次最多导出 %d 个站源，请分批导出", moduleBundleItems)
	}
	seen := make(map[string]bool, len(ids))
	for _, id := range ids {
		if !moduleIDPattern.MatchString(id) || seen[id] {
			return "", errors.New("导出站源标识无效或重复")
		}
		seen[id] = true
	}
	ids = append([]string(nil), ids...)
	sort.Strings(ids)
	if err := ctx.Err(); err != nil {
		return "", err
	}
	root, err := os.OpenRoot(engine.downloader.moduleRoot())
	if err != nil {
		return "", errors.New("无法读取已安装站源文件，请检查存储权限")
	}
	defer root.Close()
	engine.pruneModuleBundleExports()
	file, err := os.CreateTemp(engine.cacheDirectory, "module-bundle-*.zip")
	if err != nil {
		return "", errors.New("无法创建站源导出文件，请检查缓存目录与剩余空间")
	}
	archive := zip.NewWriter(file)
	defer func() {
		_ = archive.Close()
		_ = file.Close()
		if err != nil {
			_ = os.Remove(file.Name())
		}
	}()
	write := func(name string, data []byte) error {
		entry, err := archive.Create(name)
		if err != nil {
			return err
		}
		_, err = entry.Write(data)
		return err
	}
	remaining := moduleBundleExpandedBytes
	for _, id := range ids {
		if err := ctx.Err(); err != nil {
			return "", err
		}
		module, err := readBackupModule(root.FS(), id, true)
		if err != nil {
			if errors.Is(err, errBackupArchive) {
				return "", fmt.Errorf("%s：站源文件不完整或已损坏", id)
			}
			return "", fmt.Errorf("%s：%w", id, err)
		}
		remaining -= len(module.raw) + len(module.code)
		if remaining < 0 {
			return "", errors.New("导出的站源文件合计超过 128 MiB")
		}
		if _, err := parseInstalledModule(module.raw, module.code); err != nil {
			return "", fmt.Errorf("%s：%w", id, err)
		}
		if err := write(id+"/"+moduleManifest, module.raw); err != nil {
			return "", err
		}
		if err := write(id+"/"+module.manifest.entryName(), module.code); err != nil {
			return "", err
		}
	}
	if err := archive.Close(); err != nil {
		return "", err
	}
	if err := ctx.Err(); err != nil {
		return "", err
	}
	info, err := file.Stat()
	if err != nil {
		return "", err
	}
	if info.Size() > moduleBundleBytes {
		return "", errors.New("导出压缩包超过 64 MiB")
	}
	if err := file.Close(); err != nil {
		return "", err
	}
	return file.Name(), nil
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
