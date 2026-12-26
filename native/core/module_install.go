package core

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

const (
	modulePackageBytes  = 8 << 20
	moduleManifestBytes = 64 << 10
	modulePackageFolder = "module-packages"
	modulePackageTTL    = time.Hour
)

var modulePackageToken = regexp.MustCompile(`^[0-9a-f]{32}$`)

type nativeModuleDynamicHosts struct {
	Mode              string   `json:"mode"`
	Sources           []string `json:"sources,omitempty"`
	Max               int      `json:"max"`
	HTTPSOnly         bool     `json:"httpsOnly"`
	IncludeSubdomains bool     `json:"includeSubdomains,omitempty"`
	Active            []string `json:"active,omitempty"`
}

type nativeModuleInfo struct {
	ID           string                    `json:"id"`
	Name         string                    `json:"name"`
	Version      string                    `json:"version"`
	Runtime      string                    `json:"runtime"`
	Description  string                    `json:"description"`
	API          int                       `json:"api,omitempty"`
	Hosts        []string                  `json:"hosts"`
	DynamicHosts *nativeModuleDynamicHosts `json:"dynamicHosts,omitempty"`
	Capabilities []string                  `json:"capabilities"`
	Adult        bool                      `json:"adult"`
	Installed    bool                      `json:"installed"`
	Previous     string                    `json:"previous,omitempty"`
	Token        string                    `json:"token,omitempty"`
	PythonCheck  *pythonCompatibility      `json:"pythonCompatibility,omitempty"`
	Error        string                    `json:"error,omitempty"`
}

func moduleInfo(manifest ModuleManifest) nativeModuleInfo {
	var dynamic *nativeModuleDynamicHosts
	if cfg := manifest.DynamicHosts; cfg != nil {
		dynamic = &nativeModuleDynamicHosts{
			Mode:              cfg.Mode,
			Sources:           cfg.Sources,
			Max:               cfg.effectiveMax(),
			HTTPSOnly:         cfg.httpsOnly(),
			IncludeSubdomains: cfg.IncludeSubdomains,
		}
	}
	return nativeModuleInfo{
		ID:           manifest.ID,
		Name:         manifest.Name,
		Version:      manifest.Version,
		Runtime:      manifest.Runtime,
		Description:  manifest.Description,
		API:          manifest.API,
		Hosts:        manifest.Hosts,
		DynamicHosts: dynamic,
		Capabilities: manifest.Capabilities,
		Adult:        *manifest.Adult,
	}
}

func (engine *nativeEngine) activeModuleDynamicHosts(module *jsModule) []string {
	if module == nil || module.manifest.DynamicHosts == nil {
		return nil
	}
	if p, ok := engine.downloader.provider(module.manifest.ID); ok {
		if active, ok := p.(*jsProvider); ok {
			return active.module.dynamicHostsSnapshot()
		}
	}
	return engine.downloader.readStoredDynamicHosts(module)
}

func (engine *nativeEngine) modules() ([]nativeModuleInfo, error) {
	entries, err := os.ReadDir(engine.downloader.moduleRoot())
	if errors.Is(err, os.ErrNotExist) {
		return []nativeModuleInfo{}, nil
	}
	if err != nil {
		return nil, err
	}
	items := []nativeModuleInfo{}
	for _, entry := range entries {
		if !entry.IsDir() || strings.HasPrefix(entry.Name(), ".") {
			continue
		}
		module, err := readModule(filepath.Join(engine.downloader.moduleRoot(), entry.Name()))
		if err != nil {
			items = append(items, nativeModuleInfo{ID: entry.Name(), Name: entry.Name(), Error: err.Error()})
			continue
		}
		info := moduleInfo(module.manifest)
		if info.DynamicHosts != nil {
			info.DynamicHosts.Active = engine.activeModuleDynamicHosts(module)
		}
		if module.manifest.Runtime == moduleRuntimePython && !engine.downloader.python.ready.Load() {
			info.Error = errPythonMissing.Error()
		} else if !nativeSourceAvailable(module.manifest.ID) {
			info.Error = "模块未能加载，详见诊断日志"
		}
		items = append(items, info)
	}
	return items, nil
}

func (engine *nativeEngine) prepareModule(ctx context.Context, file, address, indexed string, bundled bool, repository ...string) (nativeModuleInfo, error) {
	if indexed != "" && !bundled {
		var repositoryID string
		if len(repository) > 0 {
			repositoryID = repository[0]
			repository = repository[1:]
		}
		return engine.prepareRepositoryModule(ctx, indexed, repositoryID, repository...)
	}
	var raw []byte
	var err error
	switch {
	case indexed != "":
		modules, _ := readBundledModules()
		if modules[indexed].raw == nil {
			return nativeModuleInfo{}, fmt.Errorf("安装包没有内置 %s", indexed)
		}
		raw, err = zipModuleFiles(modules[indexed].raw, modules[indexed].code)
	case address != "":
		raw, err = engine.downloadModulePackage(ctx, address)
	default:
		raw, err = readModulePackage(file)
	}
	if err != nil {
		return nativeModuleInfo{}, err
	}
	module, err := unpackModule(raw)
	if err != nil {
		return nativeModuleInfo{}, err
	}
	if indexed != "" && module.manifest.ID != indexed {
		return nativeModuleInfo{}, fmt.Errorf("索引里的 %s 实际是模块 %s", indexed, module.manifest.ID)
	}
	return engine.stageValidatedModule(raw, module.manifest)
}

func (engine *nativeEngine) stageValidatedModule(raw []byte, manifest ModuleManifest) (nativeModuleInfo, error) {
	if err := moduleConflict(manifest); err != nil {
		return nativeModuleInfo{}, err
	}
	folder, err := engine.modulePackageStageDir()
	if err != nil {
		return nativeModuleInfo{}, err
	}
	return engine.stageModulePackage(folder, raw, manifest)
}

func (engine *nativeEngine) modulePackageStageDir() (string, error) {
	folder := filepath.Join(engine.cacheDirectory, modulePackageFolder)
	if err := os.MkdirAll(folder, 0o700); err != nil {
		return "", err
	}
	if entries, err := os.ReadDir(folder); err == nil {
		cutoff := time.Now().Add(-modulePackageTTL)
		for _, entry := range entries {
			if info, err := entry.Info(); err == nil && info.ModTime().Before(cutoff) {
				_ = os.Remove(filepath.Join(folder, entry.Name()))
			}
		}
	}
	return folder, nil
}

func (engine *nativeEngine) stageModulePackage(folder string, raw []byte, manifest ModuleManifest) (nativeModuleInfo, error) {
	token := make([]byte, 16)
	_, _ = rand.Read(token)
	info := moduleInfo(manifest)
	info.Token = hex.EncodeToString(token)
	if err := os.WriteFile(filepath.Join(folder, info.Token+".zip"), raw, 0o600); err != nil {
		return nativeModuleInfo{}, err
	}
	if installed, err := readModule(filepath.Join(engine.downloader.moduleRoot(), manifest.ID)); err == nil {
		info.Installed, info.Previous = true, installed.manifest.Version
	}
	return info, nil
}

func (engine *nativeEngine) installModule(token string) (map[string]any, error) {
	return engine.installModulePackage(token, "")
}

func (engine *nativeEngine) installModulePackage(token, restoreID string) (map[string]any, error) {
	if !modulePackageToken.MatchString(token) {
		return nil, errors.New("安装包已失效，请重新选择")
	}
	staged := filepath.Join(engine.cacheDirectory, modulePackageFolder, token+".zip")
	raw, err := os.ReadFile(staged)
	if err != nil {
		return nil, errors.New("安装包已失效，请重新选择")
	}
	manifest, code, err := modulePackageFiles(raw)
	if err != nil {
		return nil, err
	}
	module, err := parseInstalledModule(manifest, code)
	if err != nil {
		return nil, err
	}
	d := engine.downloader
	if module.manifest.Runtime == moduleRuntimePython && !d.pythonRuntime().ready.Load() {
		return nil, errPythonMissing
	}
	loadedModules.Lock()
	defer loadedModules.Unlock()
	if err := moduleConflict(module.manifest); err != nil {
		return nil, err
	}
	id := module.manifest.ID
	if restoreID != "" {
		if restoreID != id {
			return nil, errBackupArchive
		}
		if _, err := os.Lstat(filepath.Join(d.moduleRoot(), id)); !errors.Is(err, os.ErrNotExist) {
			if err != nil {
				return nil, err
			}
			return nil, errors.New("站源已安装，已保留本机版本")
		}
	}
	if err := d.writeModuleEntryLocked(id, module.manifest.entryName(), manifest, code); err != nil {
		return nil, err
	}
	if module.manifest.Runtime == moduleRuntimePython {
		module.directory = filepath.Join(d.moduleRoot(), id)
		module.entryInfo, err = os.Stat(filepath.Join(module.directory, pythonEntry))
		if err != nil {
			return nil, err
		}
	}
	if err := d.markBundledRemoved(id, false); err != nil {
		return nil, err
	}
	_ = os.Remove(staged)
	d.replaceModuleLocked(module)
	engine.clearDramaCaches(id)
	if !registeredProviderSource(id) {
		return nil, errors.New("模块已写入但未能加载，详见诊断日志")
	}
	if module.manifest.Runtime == moduleRuntimePython {
		d.warmPython()
	}
	return map[string]any{"source": id, "sources": engine.sourceList()}, nil
}

func (engine *nativeEngine) uninstallModule(name string) (map[string]any, error) {
	if name == "" || !filepath.IsLocal(name) || filepath.Base(name) != name || strings.HasPrefix(name, ".") {
		return nil, errors.New("模块标识无效")
	}
	d := engine.downloader
	loadedModules.Lock()
	defer loadedModules.Unlock()
	if err := os.RemoveAll(filepath.Join(d.moduleRoot(), name)); err != nil {
		return nil, err
	}
	d.removeModuleDynamicHosts(name)
	if err := d.markBundledRemoved(name, true); err != nil {
		return nil, err
	}
	d.reloadModuleLocked(name)
	engine.clearDramaCaches(name)
	return map[string]any{"sources": engine.sourceList()}, nil
}

func (d *Downloader) writeModuleLocked(id string, manifest, code []byte) error {
	return d.writeModuleEntryLocked(id, moduleEntry, manifest, code)
}

func (d *Downloader) writeModuleEntryLocked(id, entry string, manifest, code []byte) error {
	root := d.moduleRoot()
	temporary := filepath.Join(root, "."+id+".installing")
	if err := os.RemoveAll(temporary); err != nil {
		return err
	}
	if err := os.MkdirAll(temporary, 0o700); err != nil {
		return err
	}
	defer os.RemoveAll(temporary)
	if err := os.WriteFile(filepath.Join(temporary, moduleManifest), manifest, 0o600); err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(temporary, entry), code, 0o600); err != nil {
		return err
	}
	target := filepath.Join(root, id)
	if err := os.RemoveAll(target); err != nil {
		return err
	}
	return os.Rename(temporary, target)
}

func (engine *nativeEngine) downloadModulePackage(ctx context.Context, address string) ([]byte, error) {
	parsed, err := url.Parse(strings.TrimSpace(address))
	if err != nil || (parsed.Scheme != "https" && parsed.Scheme != "http") || parsed.Host == "" {
		return nil, errors.New("请填写以 http:// 或 https:// 开头的安装包地址")
	}
	raw, err := engine.fetchLimited(ctx, parsed.String(), modulePackageBytes)
	if err != nil {
		return nil, fmt.Errorf("下载安装包失败：%w", err)
	}
	return raw, nil
}

func (engine *nativeEngine) fetchLimited(ctx context.Context, address string, limit int) ([]byte, error) {
	raw, _, err := engine.fetchLimitedResource(ctx, address, limit, 0)
	return raw, err
}

func (engine *nativeEngine) fetchLimitedResource(ctx context.Context, address string, limit int, headerTimeout time.Duration) ([]byte, string, error) {
	return engine.fetchResourceWithHeaders(ctx, address, limit, headerTimeout, nil)
}

func (engine *nativeEngine) fetchResourceWithHeaders(ctx context.Context, address string, limit int, headerTimeout time.Duration, headers chan struct{}) ([]byte, string, error) {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
	if err != nil {
		return nil, "", err
	}
	client := engine.downloader.client
	var timer *time.Timer
	if headerTimeout > 0 {
		attempt, cancel := context.WithCancelCause(ctx)
		defer cancel(nil)
		request = request.WithContext(attempt)
		scoped := *client
		scoped.Timeout = 0
		client = &scoped
		timer = time.AfterFunc(headerTimeout, func() { cancel(context.DeadlineExceeded) })
	}
	response, err := client.Do(request)
	if timer != nil {
		timer.Stop()
	}
	if err != nil {
		return nil, "", err
	}
	defer response.Body.Close()
	if err := context.Cause(request.Context()); err != nil {
		return nil, "", err
	}
	if response.StatusCode != http.StatusOK {
		return nil, "", fmt.Errorf("HTTP %d", response.StatusCode)
	}
	if headers != nil {
		close(headers)
	}
	if response.Request != nil && response.Request.URL != nil {
		address = response.Request.URL.String()
	}
	raw, err := readLimitedBody(response.Body, limit)
	return raw, address, err
}

func readLimitedBody(reader io.Reader, limit int) ([]byte, error) {
	raw, err := io.ReadAll(io.LimitReader(reader, int64(limit)+1))
	if err != nil {
		return nil, err
	}
	if len(raw) > limit {
		if limit >= 1<<20 {
			return nil, fmt.Errorf("文件超过 %d MB", limit>>20)
		}
		return nil, fmt.Errorf("文件超过 %d KB", limit>>10)
	}
	return raw, nil
}

func readModulePackage(file string) ([]byte, error) {
	handle, err := os.Open(file)
	if err != nil {
		return nil, errors.New("无法读取所选文件")
	}
	defer handle.Close()
	raw, err := io.ReadAll(io.LimitReader(handle, modulePackageBytes+1))
	if err != nil {
		return nil, errors.New("无法读取所选文件")
	}
	if len(raw) > modulePackageBytes {
		return nil, fmt.Errorf("安装包超过 %d MB", modulePackageBytes>>20)
	}
	return raw, nil
}

func unpackModule(raw []byte) (*jsModule, error) {
	manifest, code, err := modulePackageFiles(raw)
	if err != nil {
		return nil, err
	}
	return parseModule(manifest, code)
}

func modulePackageFiles(raw []byte) (manifest, code []byte, err error) {
	archive, err := zip.NewReader(bytes.NewReader(raw), int64(len(raw)))
	if err != nil {
		return nil, nil, errors.New("安装包不是有效的 zip 文件")
	}
	files := map[string]*zip.File{}
	var prefixes []string
	for _, file := range archive.File {
		name := strings.TrimPrefix(strings.ReplaceAll(file.Name, `\`, "/"), "./")
		files[name] = file
		if name == moduleManifest {
			prefixes = append(prefixes, "")
		} else if folder, base := path.Split(name); base == moduleManifest && strings.Count(folder, "/") == 1 {
			prefixes = append(prefixes, folder)
		}
	}
	if len(prefixes) != 1 {
		return nil, nil, fmt.Errorf("安装包根目录或唯一的文件夹里应有 %s 和 %s", moduleManifest, moduleEntry)
	}
	if manifest, err = readPackageFile(files[prefixes[0]+moduleManifest], moduleManifestBytes); err != nil {
		return nil, nil, err
	}
	entry, limit := moduleEntry, moduleEntryBytes
	var header struct {
		Runtime string `json:"runtime"`
	}
	if json.Unmarshal(manifest, &header) == nil && header.Runtime == moduleRuntimePython {
		limit = pythonScriptLimit
		if files[prefixes[0]+pythonEntry] != nil {
			entry = pythonEntry
		}
	}
	if code, err = readPackageFile(files[prefixes[0]+entry], limit); err != nil {
		return nil, nil, err
	}
	return manifest, code, nil
}

func readPackageFile(file *zip.File, limit int) ([]byte, error) {
	if file == nil {
		return nil, fmt.Errorf("安装包里缺少 %s", moduleEntry)
	}
	if file.UncompressedSize64 > uint64(limit) {
		return nil, fmt.Errorf("%s 超过 %d KB", path.Base(file.Name), limit>>10)
	}
	reader, err := file.Open()
	if err != nil {
		return nil, fmt.Errorf("无法解压 %s", path.Base(file.Name))
	}
	defer reader.Close()
	data, err := io.ReadAll(io.LimitReader(reader, int64(limit)+1))
	if err != nil {
		return nil, fmt.Errorf("无法解压 %s", path.Base(file.Name))
	}
	if len(data) > limit {
		return nil, fmt.Errorf("%s 超过 %d KB", path.Base(file.Name), limit>>10)
	}
	return data, nil
}
