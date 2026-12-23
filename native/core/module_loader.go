package core

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"reflect"
	"regexp"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/dop251/goja"
)

const (
	moduleMinAPIVersion = 1
	moduleAPIVersion    = 2
	moduleRuntimeJS     = "js"
	moduleDirectory     = "modules"
	moduleManifest      = "manifest.json"
	moduleEntry         = "main.js"
	moduleEntryBytes    = 4 << 20
	moduleStatePrefix   = "module-"
)

var moduleIDPattern = regexp.MustCompile(`^[a-z0-9][a-z0-9_-]{0,31}$`)

var errModuleLoad = errors.New("站源模块加载失败，请重新安装")

var moduleCapabilityTypes = map[string][]reflect.Type{
	"search":          {reflect.TypeFor[Searcher](), reflect.TypeFor[WarningSearcher]()},
	"account":         {reflect.TypeFor[AccountProvider]()},
	"suggestions":     {reflect.TypeFor[Suggester]()},
	"recommendations": {reflect.TypeFor[Recommender]()},
	"danmaku":         {reflect.TypeFor[DanmakuProvider]()},
	"devices":         {reflect.TypeFor[DeviceProvider]()},
	"rankings":        {reflect.TypeFor[Ranker]()},
	"seasons":         {reflect.TypeFor[SeasonProvider]()},
	"cover":           {reflect.TypeFor[CoverResolver]()},
	"metadata":        {reflect.TypeFor[MetadataEnricher]()},
	"catalogState":    {reflect.TypeFor[CatalogStateful]()},
	"mediaAuth":       {reflect.TypeFor[MediaAuthorizer]()},
}

type ModuleRanking struct {
	ID          string `json:"id"`
	Name        string `json:"name"`
	Description string `json:"description"`
}

type ModuleManifest struct {
	ID                string              `json:"id"`
	Name              string              `json:"name"`
	Version           string              `json:"version"`
	Description       string              `json:"description"`
	Runtime           string              `json:"runtime"`
	PythonSHA256      string              `json:"pythonSha256,omitempty"`
	PythonRequires    *pythonRequirements `json:"pythonRequires,omitempty"`
	API               int                 `json:"api"`
	Hosts             []string            `json:"hosts"`
	DynamicHosts      *ModuleDynamicHosts `json:"dynamicHosts,omitempty"`
	Capabilities      []string            `json:"capabilities"`
	Adult             *bool               `json:"adult"`
	AllowEmptyCatalog bool                `json:"allowEmptyCatalog"`

	Group              string   `json:"group"`
	GroupName          string   `json:"groupName"`
	EntryName          string   `json:"entryName"`
	SkipVIPPrompt      bool     `json:"skipVipPrompt"`
	Aliases            []string `json:"aliases"`
	HostSuffixes       []string `json:"hostSuffixes"`
	BaseURL            string   `json:"baseUrl"`
	NoHostRotation     bool     `json:"noHostRotation"`
	KeepDetailEpisodes bool     `json:"keepDetailEpisodes"`
	ContinuousFeed     bool     `json:"continuousFeed"`
	BrowserFingerprint bool     `json:"browserFingerprint"`

	Rankings       []ModuleRanking `json:"rankings"`
	MediaAuthPaths []string        `json:"mediaAuthPaths"`
}

type jsModule struct {
	pythonRuntime  *pythonRuntime
	pythonPlaying  atomic.Int32
	pythonIssue    atomic.Pointer[pythonDiagnostic]
	manifest       ModuleManifest
	directory      string
	entryInfo      os.FileInfo
	compileOnce    sync.Once
	program        *goja.Program
	compileErr     error
	compileFailed  atomic.Bool
	onCompileError func(error)
	capabilities   map[reflect.Type]bool
	active         atomic.Pointer[jsProvider]
	dynamicMu      sync.RWMutex
	dynamicEntries []dynamicHostEntry
	discovered     map[string]time.Time
}

func (module *jsModule) loadError() error {
	if module.compileFailed.Load() {
		return module.compileErr
	}
	if module.pythonRuntime != nil && !module.pythonRuntime.ready.Load() {
		return errPythonMissing
	}
	return nil
}

func (module *jsModule) compiledProgram() (*goja.Program, error) {
	module.compileOnce.Do(func() {
		if module.program != nil {
			return
		}
		defer func() {
			if module.compileErr != nil {
				module.compileFailed.Store(true)
				if module.onCompileError != nil {
					module.onCompileError(module.compileErr)
				}
			}
		}()
		entryPath := filepath.Join(module.directory, moduleEntry)
		file, err := os.Open(entryPath)
		if err != nil {
			module.compileErr = err
			return
		}
		defer file.Close()
		info, err := file.Stat()
		if err != nil {
			module.compileErr = err
			return
		}
		if module.entryInfo == nil || !os.SameFile(module.entryInfo, info) ||
			info.Size() != module.entryInfo.Size() || !info.ModTime().Equal(module.entryInfo.ModTime()) {
			module.compileErr = errors.New("站源模块已更换，请重试")
			return
		}
		code, err := io.ReadAll(io.LimitReader(file, moduleEntryBytes+1))
		if err != nil {
			module.compileErr = err
			return
		}
		if len(code) > moduleEntryBytes {
			module.compileErr = fmt.Errorf("%s 超过 %d MB", moduleEntry, moduleEntryBytes>>20)
			return
		}
		module.program, module.compileErr = goja.Compile(
			module.manifest.ID+"/"+moduleEntry,
			"(function(module, exports, host) {"+string(code)+"\n})",
			true,
		)
	})
	return module.program, module.compileErr
}

var loadedModules = struct {
	sync.Mutex
	ids map[string]bool
}{ids: map[string]bool{}}

func readModuleManifest(directory string) (*jsModule, error) {
	return readModuleFiles(directory, false)
}

func readModule(directory string) (*jsModule, error) {
	return readModuleFiles(directory, true)
}

func readModuleDefinition(directory string) (*jsModule, error) {
	raw, err := os.ReadFile(filepath.Join(directory, moduleManifest))
	if err != nil {
		return nil, err
	}
	manifest, capabilities, err := parseModuleManifest(raw, true)
	return &jsModule{manifest: manifest, directory: directory, capabilities: capabilities}, err
}

func (module *jsModule) statEntry() error {
	entry := module.manifest.entryName()
	info, err := os.Stat(filepath.Join(module.directory, entry))
	if err != nil {
		return err
	}
	if !info.Mode().IsRegular() {
		return fmt.Errorf("%s 不是常规文件", entry)
	}
	if entry == pythonEntry && (info.Size() == 0 || info.Size() > pythonScriptLimit) {
		return errPythonScript
	}
	if info.Size() > moduleEntryBytes {
		return fmt.Errorf("%s 超过 %d MB", moduleEntry, moduleEntryBytes>>20)
	}
	module.entryInfo = info
	return nil
}

func readModuleFiles(directory string, compileJS bool) (*jsModule, error) {
	module, err := readModuleDefinition(directory)
	if err != nil {
		return nil, err
	}
	if err := module.statEntry(); err != nil {
		return nil, err
	}
	if compileJS && module.manifest.entryName() == moduleEntry {
		code, err := os.ReadFile(filepath.Join(directory, moduleEntry))
		if err != nil {
			return nil, err
		}
		return compileJSModule(module.manifest, module.capabilities, code)
	}
	return module, nil
}

func (manifest *ModuleManifest) entryName() string {
	if manifest.Runtime == moduleRuntimePython {
		return pythonEntry
	}
	return moduleEntry
}

func parseModuleManifest(raw []byte, installed bool) (ModuleManifest, map[reflect.Type]bool, error) {
	var manifest ModuleManifest
	if err := json.Unmarshal(raw, &manifest); err != nil {
		return manifest, nil, fmt.Errorf("%s 无法解析：%w", moduleManifest, err)
	}
	if installed && manifest.Runtime == moduleRuntimePython {
		return parsePythonManifest(manifest)
	}
	if !moduleIDPattern.MatchString(manifest.ID) {
		return manifest, nil, errors.New("模块标识只能用小写字母、数字、下划线和连字符，最长 32 个字符")
	}
	if strings.TrimSpace(manifest.Name) == "" {
		return manifest, nil, errors.New("模块缺少名称")
	}
	if manifest.Runtime != moduleRuntimeJS {
		return manifest, nil, fmt.Errorf("不支持的模块运行时 %q", manifest.Runtime)
	}
	if manifest.API < moduleMinAPIVersion || manifest.API > moduleAPIVersion {
		return manifest, nil, fmt.Errorf("模块接口版本为 %d，当前应用支持 %d~%d", manifest.API, moduleMinAPIVersion, moduleAPIVersion)
	}
	if manifest.Adult == nil {
		return manifest, nil, errors.New("模块缺少 adult 声明")
	}
	if err := validateDynamicHosts(&manifest); err != nil {
		return manifest, nil, err
	}
	capabilities := map[reflect.Type]bool{}
	for _, name := range manifest.Capabilities {
		types, known := moduleCapabilityTypes[name]
		if !known {
			return manifest, nil, fmt.Errorf("未知的模块能力 %q", name)
		}
		for _, capability := range types {
			capabilities[capability] = true
		}
	}
	if capabilities[reflect.TypeFor[MediaAuthorizer]()] != (len(manifest.MediaAuthPaths) > 0) {
		return manifest, nil, errors.New("媒体鉴权能力与 mediaAuthPaths 须同时声明")
	}
	for _, path := range manifest.MediaAuthPaths {
		if !strings.HasPrefix(path, "/") {
			return manifest, nil, errors.New("mediaAuthPaths 的每一项须以 / 开头")
		}
	}
	rankings := map[string]bool{}
	for _, ranking := range manifest.Rankings {
		if strings.TrimSpace(ranking.ID) == "" || strings.TrimSpace(ranking.Name) == "" || rankings[ranking.ID] {
			return manifest, nil, errors.New("榜单缺少标识、名称或标识重复")
		}
		rankings[ranking.ID] = true
	}
	return manifest, capabilities, nil
}

func parseModule(raw, code []byte) (*jsModule, error) {
	manifest, capabilities, err := parseModuleManifest(raw, false)
	if err != nil {
		return nil, err
	}
	return compileJSModule(manifest, capabilities, code)
}

func parseInstalledModule(raw, code []byte) (*jsModule, error) {
	manifest, capabilities, err := parseModuleManifest(raw, true)
	if err != nil {
		return nil, err
	}
	if manifest.Runtime == moduleRuntimePython {
		if err := verifyPythonScript(manifest, code); err != nil {
			return nil, err
		}
		return &jsModule{manifest: manifest, capabilities: capabilities}, nil
	}
	return compileJSModule(manifest, capabilities, code)
}

func compileJSModule(manifest ModuleManifest, capabilities map[reflect.Type]bool, code []byte) (*jsModule, error) {
	if len(code) > moduleEntryBytes {
		return nil, fmt.Errorf("%s 超过 %d MB", moduleEntry, moduleEntryBytes>>20)
	}
	program, err := goja.Compile(manifest.ID+"/"+moduleEntry, "(function(module, exports, host) {"+string(code)+"\n})", true)
	if err != nil {
		return nil, err
	}
	return &jsModule{manifest: manifest, program: program, capabilities: capabilities}, nil
}

func (module *jsModule) descriptor() SourceDescriptor {
	var rankings []RankingBoard
	for _, ranking := range module.manifest.Rankings {
		rankings = append(rankings, RankingBoard{ID: ranking.ID, Source: module.manifest.ID, Name: ranking.Name, Description: ranking.Description})
	}
	var matchesHost func(string) bool
	if module.manifest.DynamicHosts != nil {
		matchesHost = module.allowsDynamicHost
	}
	staticHosts := module.manifest.Hosts
	if module.manifest.Runtime == moduleRuntimePython {
		staticHosts = nil
	}
	return SourceDescriptor{
		Rankings:          rankings,
		ID:                module.manifest.ID,
		Name:              module.manifest.Name,
		Description:       module.manifest.Description,
		AllowEmptyCatalog: module.manifest.AllowEmptyCatalog,
		ValidCategory:     module.validCategory,
		loadError:         module.loadError,

		Group:              module.manifest.Group,
		GroupName:          module.manifest.GroupName,
		EntryName:          module.manifest.EntryName,
		Adult:              *module.manifest.Adult,
		SkipVIPPrompt:      module.manifest.SkipVIPPrompt,
		Aliases:            module.manifest.Aliases,
		HostSuffixes:       module.manifest.HostSuffixes,
		StaticHosts:        staticHosts,
		MatchesHost:        matchesHost,
		BaseURL:            module.manifest.BaseURL,
		NoHostRotation:     module.manifest.NoHostRotation,
		KeepDetailEpisodes: module.manifest.KeepDetailEpisodes,
		ContinuousFeed:     module.manifest.ContinuousFeed,
		BrowserFingerprint: module.manifest.BrowserFingerprint,
		python:             module.manifest.Runtime == moduleRuntimePython,
	}
}

func (module *jsModule) allowsHost(host string) bool {
	return module.allowsStaticHost(host) || module.allowsDynamicHost(host)
}

func (d *Downloader) loadModules() {
	loadedModules.Lock()
	defer loadedModules.Unlock()
	for id := range loadedModules.ids {
		Unregister(id)
	}
	clear(loadedModules.ids)
	d.installBundledModulesLocked()
	entries, err := os.ReadDir(d.moduleRoot())
	if err != nil {
		if !errors.Is(err, fs.ErrNotExist) {
			d.recordModuleFailure("", err)
		}
		return
	}
	for _, entry := range entries {
		if entry.IsDir() && !strings.HasPrefix(entry.Name(), ".") {
			d.registerModuleLocked(entry.Name())
		}
	}
}

func (d *Downloader) moduleRoot() string { return filepath.Join(d.cfg.dataDir, moduleDirectory) }

func (d *Downloader) reloadModuleLocked(id string) {
	if _, err := os.Stat(filepath.Join(d.moduleRoot(), id)); err != nil {
		if loadedModules.ids[id] {
			Unregister(id)
			delete(loadedModules.ids, id)
		}
		return
	}
	module, err := readModule(filepath.Join(d.moduleRoot(), id))
	if err == nil && module.manifest.ID != id {
		err = fmt.Errorf("模块文件夹名应与标识 %q 一致", module.manifest.ID)
	}
	if err == nil {
		err = moduleConflict(module.manifest)
	}
	if err != nil {
		d.recordModuleFailure(id, err)
		return
	}
	d.replaceModuleLocked(module)
}

func (d *Downloader) replaceModuleLocked(module *jsModule) {
	id := module.manifest.ID
	var state json.RawMessage
	var carriedHosts []string
	var carriedDiscovered []string
	if previous, ok := d.provider(id); ok {
		if stateful, ok := providerAs[CatalogStateful](previous); ok {
			state = stateful.CatalogState()
		}
		if prevJS, ok := previous.(*jsProvider); ok &&
			prevJS.module.manifest.DynamicHosts != nil &&
			module.manifest.DynamicHosts != nil &&
			prevJS.module.manifest.DynamicHosts.fingerprint() == module.manifest.DynamicHosts.fingerprint() {
			carriedHosts = prevJS.module.dynamicHostsSnapshot()
			carriedDiscovered = prevJS.module.discoveredHostsSnapshot()
		}
	}
	d.loadModuleDynamicHosts(module)
	if len(carriedHosts) > 0 && len(module.dynamicHostsSnapshot()) == 0 {
		module.restoreDynamicHosts(carriedHosts)
	}
	if len(carriedDiscovered) > 0 {
		module.recordDiscoveredHosts(carriedDiscovered...)
	}
	if module.manifest.Runtime == moduleRuntimePython {
		module.pythonRuntime = d.pythonRuntime()
	}
	Replace(module.descriptor(), module.provider)
	loadedModules.ids[id] = true
	if len(state) > 0 {
		if next, ok := d.provider(id); ok {
			if stateful, ok := providerAs[CatalogStateful](next); ok {
				stateful.RestoreCatalogState(state)
			}
		}
	}
}

func (d *Downloader) registerModuleLocked(name string) {
	module, err := readModuleManifest(filepath.Join(d.moduleRoot(), name))
	if err == nil && module.manifest.ID != name {
		err = fmt.Errorf("模块文件夹名应与标识 %q 一致", module.manifest.ID)
	}
	if err == nil {
		err = moduleConflict(module.manifest)
	}
	if err != nil {
		d.recordModuleFailure(name, err)
		return
	}
	module.onCompileError = func(err error) { d.recordModuleFailure(name, err) }
	d.loadModuleDynamicHosts(module)
	if module.manifest.Runtime == moduleRuntimePython {
		module.pythonRuntime = d.pythonRuntime()
	}
	Register(module.descriptor(), module.provider)
	loadedModules.ids[module.manifest.ID] = true
}

func moduleConflict(manifest ModuleManifest) error {
	for _, name := range append([]string{manifest.ID}, manifest.Aliases...) {
		if owner, taken := registeredStaticSource(name); taken && owner != manifest.ID {
			return fmt.Errorf("模块标识或别名 %q 与已有站源 %q 重复", name, owner)
		}
	}
	return nil
}

func (d *Downloader) recordModuleFailure(module string, err error) {
	d.recordDiagnostic(diagnosticEvent{Time: time.Now(), Level: "error", Event: "module_load", Source: module, Message: err.Error()})
}
