package core

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
)

const (
	pythonDependenciesDir  = "python-dependencies"
	pythonDependencyPrefix = "pkg-"
	pythonDependencyExt    = ".wheel"
	pythonWheelRecordMagic = "GUOAPP-WHEEL-1 "
	pythonWheelRecordHead  = len(pythonWheelRecordMagic) + 64 + 1
	pythonDependencyLimit  = 24
	pythonDependencyBytes  = 24 << 20
)

var (
	errPythonWheelIntegrity = errors.New("Python wheel 的 SHA-256 校验失败")
	errPythonWheelName      = errors.New("请使用发布时的纯 Python .whl 文件名")
	errPythonWheelStage     = errors.New("Python 依赖安装预览已失效，请重新选择")
	errPythonWheelQuota     = errors.New("共享 Python 依赖已达数量或空间上限")
)

type pythonDependencyPreview struct {
	pythonDependencyInfo
	Token    string `json:"token"`
	Filename string `json:"filename"`
	Origin   string `json:"origin"`
	Previous string `json:"previous,omitempty"`
}

func (d *Downloader) pythonDependencyRoot() string {
	return filepath.Join(d.cfg.dataDir, pythonDependenciesDir)
}

func (d *Downloader) pythonDependencyPath(id string) string {
	return filepath.Join(d.pythonDependencyRoot(), pythonDependencyPrefix+id+pythonDependencyExt)
}

func readPythonWheelFile(file string, limit int) ([]byte, error) {
	before, err := os.Lstat(file)
	if err != nil {
		return nil, err
	}
	if !before.Mode().IsRegular() {
		return nil, errPythonWheelFormat
	}
	if before.Size() <= 0 || before.Size() > int64(limit) {
		return nil, errPythonWheelLarge
	}
	handle, err := os.Open(file)
	if err != nil {
		return nil, err
	}
	defer handle.Close()
	info, err := handle.Stat()
	if err != nil || !os.SameFile(before, info) || !info.Mode().IsRegular() {
		return nil, errPythonWheelFormat
	}
	return readLimitedBody(handle, limit)
}

func pythonWheelRecord(raw []byte, digest string) []byte {
	record := make([]byte, 0, pythonWheelRecordHead+len(raw))
	record = append(record, pythonWheelRecordMagic...)
	record = append(record, digest...)
	record = append(record, '\n')
	return append(record, raw...)
}

func readPythonWheelRecord(file, expected string) (*pythonWheel, []byte, error) {
	record, err := readPythonWheelFile(file, pythonWheelRecordHead+pythonWheelBytes)
	if err != nil {
		return nil, nil, err
	}
	if len(record) <= pythonWheelRecordHead || string(record[:len(pythonWheelRecordMagic)]) != pythonWheelRecordMagic ||
		record[pythonWheelRecordHead-1] != '\n' {
		return nil, nil, errPythonWheelFormat
	}
	digest := string(record[len(pythonWheelRecordMagic) : pythonWheelRecordHead-1])
	raw := record[pythonWheelRecordHead:]
	if !moduleIndexHash.MatchString(digest) || expected != "" && expected != digest || !verifyModuleDigest(raw, digest) {
		return nil, nil, errPythonWheelIntegrity
	}
	wheel, err := inspectPythonWheel(raw, digest)
	return wheel, record, err
}

func pythonDependencyOwners(inventory pythonImportInventory) map[string]string {
	owners := make(map[string]string)
	for name := range inventory {
		root, _, _ := strings.Cut(name, ".")
		owners[strings.ToLower(root)] = ""
	}
	return owners
}

func registerPythonWheel(wheel *pythonWheel, owners map[string]string) error {
	conflict := ""
	for root := range wheel.roots {
		if _, ok := owners[root]; ok && (conflict == "" || root < conflict) {
			conflict = root
		}
	}
	if conflict != "" {
		if owner := owners[conflict]; owner != "" {
			return fmt.Errorf("导入名 %s 已由 Python 依赖 %s 提供", conflict, owner)
		}
		return fmt.Errorf("导入名 %s 与沙箱内置模块冲突", conflict)
	}
	for root := range wheel.roots {
		owners[root] = wheel.info.ID
	}
	return nil
}

func (d *Downloader) readPythonDependencies(ctx context.Context, inventory pythonImportInventory, except string) ([]*pythonWheel, []pythonDependencyInfo, error) {
	root := d.pythonDependencyRoot()
	items := []pythonDependencyInfo{}
	entries, err := os.ReadDir(root)
	if errors.Is(err, os.ErrNotExist) {
		return nil, items, nil
	}
	if err != nil {
		return nil, nil, err
	}
	owners := pythonDependencyOwners(inventory)
	var wheels []*pythonWheel
	var total int
	for _, entry := range entries {
		if err := ctx.Err(); err != nil {
			return nil, nil, err
		}
		name, prefixed := strings.CutPrefix(entry.Name(), pythonDependencyPrefix)
		id, suffixed := strings.CutSuffix(name, pythonDependencyExt)
		if !prefixed || !suffixed || id == "" || pythonDependencyID(id) != id || id == except {
			continue
		}
		item := pythonDependencyInfo{ID: id, Name: id}
		if len(items) >= pythonDependencyLimit {
			if len(items) >= 2*pythonDependencyLimit {
				break
			}
			item.Error = errPythonWheelQuota.Error()
			items = append(items, item)
			continue
		}
		wheel, _, err := readPythonWheelRecord(filepath.Join(root, entry.Name()), "")
		if err != nil || wheel.info.ID != id {
			item.Error = "已安装的 Python 依赖无效，请删除后重新安装"
		} else {
			item = wheel.info
			if total+item.Bytes > pythonDependencyBytes {
				item.Error = errPythonWheelQuota.Error()
			} else {
				total += item.Bytes
				if err := registerPythonWheel(wheel, owners); err != nil {
					item.Error = err.Error()
				} else {
					wheels = append(wheels, wheel)
				}
			}
		}
		items = append(items, item)
	}
	return wheels, items, ctx.Err()
}

func (d *Downloader) validatePythonDependency(ctx context.Context, wheel *pythonWheel) (string, error) {
	inventory, err := d.pythonBaseInventory()
	if err != nil {
		return "", err
	}
	wheels, items, err := d.readPythonDependencies(ctx, inventory, wheel.info.ID)
	if err != nil {
		return "", err
	}
	total := wheel.info.Bytes
	for _, item := range items {
		total += item.Bytes
	}
	if len(items) >= pythonDependencyLimit || total > pythonDependencyBytes {
		return "", errPythonWheelQuota
	}
	owners := pythonDependencyOwners(inventory)
	for _, installed := range wheels {
		if err := registerPythonWheel(installed, owners); err != nil {
			return "", err
		}
	}
	if err := registerPythonWheel(wheel, owners); err != nil {
		return "", err
	}
	var previous string
	old, _, err := readPythonWheelRecord(d.pythonDependencyPath(wheel.info.ID), "")
	if err == nil {
		previous = old.info.Version
	} else if !errors.Is(err, os.ErrNotExist) {
		previous = wheel.info.ID
	}
	return previous, nil
}

func (engine *nativeEngine) stagePythonDependency(ctx context.Context, raw []byte, filename, digest, origin string) (pythonDependencyPreview, error) {
	id, version := pythonWheelFilename(filename)
	if id == "" {
		return pythonDependencyPreview{}, errPythonWheelName
	}
	if !moduleIndexHash.MatchString(digest) || !verifyModuleDigest(raw, digest) {
		return pythonDependencyPreview{}, errPythonWheelIntegrity
	}
	wheel, err := inspectPythonWheel(raw, digest)
	if err != nil {
		return pythonDependencyPreview{}, err
	}
	if id != wheel.info.ID || !strings.EqualFold(version, wheel.info.Version) {
		return pythonDependencyPreview{}, errPythonWheelFormat
	}
	if err := wheel.verifyContents(ctx); err != nil {
		return pythonDependencyPreview{}, err
	}
	previous, err := engine.downloader.validatePythonDependency(ctx, wheel)
	if err != nil {
		return pythonDependencyPreview{}, err
	}
	r := &engine.downloader.python
	r.state.Lock()
	defer r.state.Unlock()
	if r.closed || ctx.Err() != nil {
		return pythonDependencyPreview{}, context.Canceled
	}
	folder, err := engine.modulePackageStageDir()
	if err != nil {
		return pythonDependencyPreview{}, err
	}
	var random [16]byte
	_, _ = rand.Read(random[:])
	token := hex.EncodeToString(random[:])
	if err := writeNativeCacheFileWithoutSync(filepath.Join(folder, token+pythonDependencyExt), pythonWheelRecord(raw, digest)); err != nil {
		return pythonDependencyPreview{}, err
	}
	return pythonDependencyPreview{pythonDependencyInfo: wheel.info, Token: token, Filename: filename, Origin: origin, Previous: previous}, nil
}

func (engine *nativeEngine) managePythonDependencies(ctx context.Context, input nativeInput) (any, error) {
	if runtime.GOOS == "ios" {
		return nil, errPythonUnsupported
	}
	d := engine.downloader
	r := &d.python
	r.manage.Lock()
	defer r.manage.Unlock()
	switch input.Command {
	case "list":
		inventory, _ := d.pythonBaseInventory()
		_, items, err := d.readPythonDependencies(ctx, inventory, "")
		return map[string]any{"items": items}, err
	case "prepare":
		if input.File == "" {
			raw, filename, digest, err := d.downloadPythonWheel(ctx, input.PackageName, input.Version)
			if err != nil {
				return nil, err
			}
			return engine.stagePythonDependency(ctx, raw, filename, digest, "pypi")
		}
		digest := strings.ToLower(strings.TrimSpace(input.SHA256))
		if !moduleIndexHash.MatchString(digest) {
			return nil, errors.New("请填写发布方提供的 64 位 SHA-256")
		}
		raw, err := readPythonWheelFile(input.File, pythonWheelBytes)
		if err != nil {
			return nil, err
		}
		return engine.stagePythonDependency(ctx, raw, input.Filename, digest, "local")
	case "discard", "install":
		if !modulePackageToken.MatchString(input.Token) {
			return nil, errPythonWheelStage
		}
		file := filepath.Join(engine.cacheDirectory, modulePackageFolder, input.Token+pythonDependencyExt)
		if input.Command == "discard" {
			err := os.Remove(file)
			if errors.Is(err, os.ErrNotExist) {
				err = nil
			}
			return true, err
		}
		if !moduleIndexHash.MatchString(input.SHA256) {
			return nil, errPythonWheelStage
		}
		wheel, record, err := readPythonWheelRecord(file, input.SHA256)
		if errors.Is(err, os.ErrNotExist) {
			return nil, errPythonWheelStage
		}
		if err != nil {
			return nil, err
		}
		if _, err := d.validatePythonDependency(ctx, wheel); err != nil {
			return nil, err
		}
		if err := r.changePythonDependencies(ctx, func() error {
			return writeNativeCacheFile(d.pythonDependencyPath(wheel.info.ID), record)
		}); err != nil {
			return nil, err
		}
		_ = os.Remove(file)
		return wheel.info, nil
	case "remove":
		id := input.PackageName
		if id == "" || pythonDependencyID(id) != id {
			return nil, errPythonWheelFormat
		}
		err := r.changePythonDependencies(ctx, func() error {
			err := os.Remove(d.pythonDependencyPath(id))
			if errors.Is(err, os.ErrNotExist) {
				return nil
			}
			return err
		})
		return true, err
	default:
		return nil, errors.New("未知的 Python 依赖操作")
	}
}
