package core

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"unicode/utf8"
)

const (
	backupConfigFile  = "backup.json"
	backupConfigBytes = 8 << 20
	backupModuleLimit = 1000
)

var errBackupArchive = errors.New("备份压缩包损坏或站源文件不完整")

func backupModuleIDs(body []byte) ([]string, error) {
	var config struct {
		App     string
		Schema  int
		Modules []string
	}
	if len(body) > backupConfigBytes || !utf8.Valid(body) || json.Unmarshal(body, &config) != nil ||
		config.App != "zhenguojian" || config.Schema != 1 || len(config.Modules) == 0 || len(config.Modules) > backupModuleLimit {
		return nil, errBackupArchive
	}
	seen := make(map[string]bool)
	for _, id := range config.Modules {
		if !moduleIDPattern.MatchString(id) || seen[id] {
			return nil, errBackupArchive
		}
		seen[id] = true
	}
	return config.Modules, nil
}

func readBackupFile(files fs.FS, name string, limit int) ([]byte, error) {
	info, err := fs.Lstat(files, name)
	if err != nil || !info.Mode().IsRegular() || info.Size() > int64(limit) {
		return nil, errBackupArchive
	}
	file, err := files.Open(name)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	return readLimitedBody(file, limit)
}

func readBackupModule(files fs.FS, id string, installed bool) (bundledModule, error) {
	if installed {
		loadedModules.Lock()
		defer loadedModules.Unlock()
	}
	dir, err := fs.Lstat(files, id)
	if err != nil || !dir.IsDir() {
		return bundledModule{}, errBackupArchive
	}
	raw, err := readBackupFile(files, id+"/"+moduleManifest, moduleManifestBytes)
	var manifest ModuleManifest
	if err != nil || json.Unmarshal(raw, &manifest) != nil || manifest.ID != id {
		return bundledModule{}, errBackupArchive
	}
	entry, limit := manifest.entryName(), moduleEntryBytes
	if !installed && manifest.Runtime == "python" {
		entry, limit = "main.py", 512<<10
	}
	code, err := readBackupFile(files, id+"/"+entry, limit)
	if err != nil {
		return bundledModule{}, errBackupArchive
	}
	return bundledModule{manifest: manifest, raw: raw, code: code}, nil
}

func visitBackupModules(ctx context.Context, files fs.FS, ids []string, installed bool, visit func(bundledModule) error) error {
	remaining := moduleBundleExpandedBytes
	for _, id := range ids {
		if err := ctx.Err(); err != nil {
			return err
		}
		entry, err := readBackupModule(files, id, installed)
		if err != nil {
			return fmt.Errorf("%s：%w", id, err)
		}
		remaining -= len(entry.raw) + len(entry.code)
		if remaining < 0 {
			return errors.New("备份中的站源文件合计超过 128 MiB")
		}
		if !installed && entry.manifest.Runtime == "python" {
			if len(entry.code) == 0 || !utf8.Valid(entry.code) || bytes.IndexByte(entry.code, 0) >= 0 {
				return errBackupArchive
			}
			continue
		}
		module, err := parseInstalledModule(entry.raw, entry.code)
		if err != nil {
			return fmt.Errorf("%s：%w", id, err)
		}
		entry.manifest = module.manifest
		if err := visit(entry); err != nil {
			return err
		}
	}
	return nil
}

func (engine *nativeEngine) exportBackupArchive(ctx context.Context, body []byte) (_ string, err error) {
	ids, err := backupModuleIDs(body)
	if err != nil {
		return "", err
	}
	root, err := os.OpenRoot(engine.downloader.moduleRoot())
	if err != nil {
		return "", err
	}
	defer root.Close()
	file, err := os.CreateTemp(engine.cacheDirectory, "backup-*.zip")
	if err != nil {
		return "", err
	}
	defer func() {
		if err != nil {
			_ = file.Close()
			_ = os.Remove(file.Name())
		}
	}()
	archive := zip.NewWriter(file)
	write := func(name string, data []byte) error {
		entry, err := archive.Create(name)
		if err != nil {
			return err
		}
		_, err = entry.Write(data)
		return err
	}
	if err := write(backupConfigFile, body); err != nil {
		return "", err
	}
	err = visitBackupModules(ctx, root.FS(), ids, true, func(module bundledModule) error {
		prefix := moduleDirectory + "/" + module.manifest.ID + "/"
		if err := write(prefix+moduleManifest, module.raw); err != nil {
			return err
		}
		return write(prefix+module.manifest.entryName(), module.code)
	})
	if err != nil {
		return "", err
	}
	if err := archive.Close(); err != nil {
		return "", err
	}
	info, err := file.Stat()
	if err != nil {
		return "", err
	}
	if info.Size() > moduleBundleBytes {
		return "", errors.New("备份压缩包超过 64 MiB")
	}
	return file.Name(), file.Close()
}

func (engine *nativeEngine) prepareBackupArchive(ctx context.Context, name string) (_ string, _ []nativeModuleInfo, err error) {
	file, err := os.Open(name)
	if err != nil {
		return "", nil, err
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Size() > moduleBundleBytes {
		return "", nil, errors.New("备份文件过大或无法读取")
	}
	archive, err := zip.NewReader(file, info.Size())
	if err != nil || len(archive.File) > 1+2*backupModuleLimit {
		return "", nil, errBackupArchive
	}
	seen := make(map[string]bool)
	for _, entry := range archive.File {
		if !entry.Mode().IsRegular() || moduleBundlePath(entry.Name) != entry.Name || seen[entry.Name] {
			return "", nil, errBackupArchive
		}
		seen[entry.Name] = true
	}
	body, err := readBackupFile(archive, backupConfigFile, backupConfigBytes)
	if err != nil {
		return "", nil, errBackupArchive
	}
	ids, err := backupModuleIDs(body)
	if err != nil || len(archive.File) != 1+2*len(ids) {
		return "", nil, errBackupArchive
	}
	files, err := fs.Sub(archive, moduleDirectory)
	if err != nil {
		return "", nil, err
	}
	folder, err := engine.modulePackageStageDir()
	if err != nil {
		return "", nil, err
	}
	var staged []string
	defer func() {
		if err != nil {
			_ = engine.discardModulePackages(staged)
		}
	}()
	var items []nativeModuleInfo
	supported := make([]string, 0, len(ids))
	err = visitBackupModules(ctx, files, ids, false, func(module bundledModule) error {
		supported = append(supported, module.manifest.ID)
		_, err := os.Lstat(filepath.Join(engine.downloader.moduleRoot(), module.manifest.ID))
		if err == nil {
			return nil
		}
		if !errors.Is(err, os.ErrNotExist) {
			return err
		}
		raw, err := zipModuleEntry(module.raw, module.code, module.manifest.entryName())
		if err != nil {
			return err
		}
		item, err := engine.stageModulePackage(folder, raw, module.manifest)
		if err != nil {
			return err
		}
		staged = append(staged, item.Token)
		items = append(items, item)
		return nil
	})
	if err != nil {
		return "", nil, err
	}
	if len(supported) != len(ids) {
		var config map[string]json.RawMessage
		if json.Unmarshal(body, &config) != nil {
			return "", nil, errBackupArchive
		}
		config["modules"], err = json.Marshal(supported)
		if err != nil {
			return "", nil, err
		}
		var updated bytes.Buffer
		encoder := json.NewEncoder(&updated)
		encoder.SetEscapeHTML(false)
		if err := encoder.Encode(config); err != nil {
			return "", nil, err
		}
		body = bytes.TrimSpace(updated.Bytes())
	}
	return string(body), items, ctx.Err()
}
