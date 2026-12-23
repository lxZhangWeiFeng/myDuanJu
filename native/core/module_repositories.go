package core

import (
	"cmp"
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"
)

const (
	officialRepositoryID   = "official"
	officialRepositoryURL  = "https://raw.githubusercontent.com/guoapp-modules/index/main/index.json"
	moduleRepositoriesFile = "module-repositories.json"
	customRepositoryLimit  = 50
	repositoryConcurrency  = 8
)

var repositoryIDPattern = regexp.MustCompile(`^[a-zA-Z0-9][a-zA-Z0-9_-]{0,63}$`)
var errRepositoryURL = errors.New("请填写有效的 HTTP 或 HTTPS 仓库链接")

type ModuleRepository struct {
	ID         string `json:"id"`
	Name       string `json:"name"`
	URL        string `json:"url"`
	Enabled    bool   `json:"enabled"`
	AutoUpdate bool   `json:"autoUpdate"`
	Priority   int    `json:"priority"`
	Note       string `json:"note,omitempty"`
}

func (r *ModuleRepository) UnmarshalJSON(raw []byte) error {
	type config ModuleRepository
	next := config{Enabled: true, AutoUpdate: true}
	if len(raw) == 0 || raw[0] != '{' || json.Unmarshal(raw, &next) != nil {
		return errors.New("订阅源配置无效")
	}
	*r = ModuleRepository(next)
	return nil
}

func officialModuleRepository() ModuleRepository {
	return ModuleRepository{ID: officialRepositoryID, Name: "官方仓库", URL: officialRepositoryURL, Enabled: true, AutoUpdate: true}
}

func (r ModuleRepository) available() bool {
	return r.ID != officialRepositoryID || onlineModuleRepositoryEnabled()
}

type moduleRepositoryStatus struct {
	ModuleRepository
	BuiltIn      bool   `json:"builtIn"`
	Available    bool   `json:"available"`
	LastSyncedAt int64  `json:"lastSyncedAt,omitempty"`
	LastError    string `json:"lastError,omitempty"`
	ModuleCount  int    `json:"moduleCount"`
}

type moduleRepositories struct {
	mu           sync.Mutex
	config       []ModuleRepository
	cache        map[string]cachedRepositoryIndex
	pending      map[string]*pendingRepositoryIndex
	slots        chan struct{}
	assetHost    string
	assetExpires time.Time
}

func httpModuleURL(address string) (*url.URL, error) {
	if len(address) > 2048 || strings.ContainsAny(address, "\\\t\r\n ") {
		return nil, errRepositoryURL
	}
	u, err := url.Parse(address)
	if err != nil || u.Hostname() == "" || u.User != nil || u.Scheme != "http" && u.Scheme != "https" || strings.HasSuffix(u.Host, ":") {
		return nil, errRepositoryURL
	}
	u.Fragment, u.RawFragment = "", ""
	u.Host = strings.ToLower(u.Host)
	if port := u.Port(); port != "" {
		value, err := strconv.ParseUint(port, 10, 16)
		if err != nil || value == 0 {
			return nil, errRepositoryURL
		}
		u.Host = strings.TrimSuffix(u.Host, ":"+port)
		if !(u.Scheme == "https" && value == 443 || u.Scheme == "http" && value == 80) {
			u.Host += ":" + strconv.FormatUint(value, 10)
		}
	}
	return u, nil
}

func normalizeRepositoryURL(address string) (string, error) {
	u, err := httpModuleURL(strings.TrimSpace(address))
	if err != nil {
		return "", err
	}
	if u.Host != "github.com" && u.Host != "www.github.com" {
		return u.String(), nil
	}
	parts := strings.Split(strings.Trim(u.EscapedPath(), "/"), "/")
	if len(parts) < 2 {
		return "", errRepositoryURL
	}
	repo := parts[0] + "/" + strings.TrimSuffix(parts[1], ".git")
	if !moduleIndexRepo.MatchString(repo) || strings.HasSuffix(repo, "/.") || strings.HasSuffix(repo, "/..") {
		return "", errRepositoryURL
	}
	path := "HEAD/index.json"
	switch {
	case len(parts) == 2:
	case len(parts) >= 5 && (parts[2] == "blob" || parts[2] == "raw"):
		path = strings.Join(parts[3:], "/")
	default:
		return "", errRepositoryURL
	}
	return "https://raw.githubusercontent.com/" + repo + "/" + path, nil
}

func normalizeModuleRepositories(input []ModuleRepository) ([]ModuleRepository, error) {
	if len(input) > customRepositoryLimit+1 {
		return nil, errors.New("最多可添加 50 个自定义订阅源")
	}
	official := officialModuleRepository()
	items := []ModuleRepository{official}
	ids := make(map[string]bool, len(input))
	urls := map[string]bool{official.URL: true}
	for _, repo := range input {
		if !repositoryIDPattern.MatchString(repo.ID) || repo.ID == "bundled" || ids[repo.ID] {
			return nil, errors.New("订阅源标识无效或重复")
		}
		ids[repo.ID] = true
		if repo.Priority < -9999 || repo.Priority > 9999 {
			return nil, errors.New("订阅源优先级无效")
		}
		if repo.ID == official.ID {
			official.Enabled, official.AutoUpdate, official.Priority = repo.Enabled, repo.AutoUpdate, repo.Priority
			items[0] = official
			continue
		}
		repo.Name, repo.Note = strings.TrimSpace(repo.Name), strings.TrimSpace(repo.Note)
		if !validRepositoryName(repo.Name) {
			return nil, errors.New("请输入 1 至 64 字符的订阅源名称")
		}
		if utf8.RuneCountInString(repo.Note) > 200 {
			return nil, errors.New("订阅源备注不能超过 200 字符")
		}
		address, err := normalizeRepositoryURL(repo.URL)
		if err != nil {
			return nil, err
		}
		if urls[address] {
			return nil, errors.New("该订阅源链接已存在")
		}
		urls[address] = true
		repo.URL = address
		items = append(items, repo)
	}
	if len(items) > customRepositoryLimit+1 {
		return nil, errors.New("最多可添加 50 个自定义订阅源")
	}
	slices.SortStableFunc(items, func(a, b ModuleRepository) int { return cmp.Compare(b.Priority, a.Priority) })
	return items, nil
}

func validRepositoryName(name string) bool {
	return name != "" && utf8.RuneCountInString(name) <= 64 && !strings.ContainsAny(name, "\x00\n\r")
}

func (engine *nativeEngine) repositoryConfigPath() string {
	directory := engine.directory
	if directory == "" {
		directory = engine.downloader.cfg.dataDir
	}
	return filepath.Join(directory, moduleRepositoriesFile)
}

func (engine *nativeEngine) lockModuleRepositories() *moduleRepositories {
	r := &engine.repositories
	r.mu.Lock()
	if r.config == nil {
		r.config = []ModuleRepository{officialModuleRepository()}
		r.cache = make(map[string]cachedRepositoryIndex)
		r.pending = make(map[string]*pendingRepositoryIndex)
		r.slots = make(chan struct{}, repositoryConcurrency)
		file := engine.repositoryConfigPath()
		if info, err := os.Stat(file); err == nil && info.Mode().IsRegular() && info.Size() <= moduleIndexBytes {
			var input []ModuleRepository
			if raw, err := os.ReadFile(file); err == nil && json.Unmarshal(raw, &input) == nil {
				if stored, err := normalizeModuleRepositories(input); err == nil {
					r.config = stored
				}
			}
		}
	}
	return r
}

func (r *moduleRepositories) find(id string) ModuleRepository {
	for _, repo := range r.config {
		if repo.ID == id {
			return repo
		}
	}
	return ModuleRepository{}
}

func (r *moduleRepositories) statuses() []moduleRepositoryStatus {
	out := make([]moduleRepositoryStatus, 0, len(r.config))
	for _, repo := range r.config {
		state := moduleRepositoryStatus{ModuleRepository: repo, BuiltIn: repo.ID == officialRepositoryID, Available: repo.available()}
		if entry, ok := r.cache[repo.ID]; ok {
			state.LastSyncedAt, state.LastError, state.ModuleCount = entry.lastSyncedAt, entry.lastError, entry.moduleCount
		}
		out = append(out, state)
	}
	return out
}

func (engine *nativeEngine) moduleRepositoryStatuses() []moduleRepositoryStatus {
	r := engine.lockModuleRepositories()
	defer r.mu.Unlock()
	return r.statuses()
}

func (engine *nativeEngine) persistModuleRepositories(r *moduleRepositories, next []ModuleRepository) ([]moduleRepositoryStatus, error) {
	config, err := normalizeModuleRepositories(next)
	if err != nil {
		return nil, err
	}
	raw, err := json.Marshal(config)
	if err == nil {
		err = nativeDownloadWrite(engine.repositoryConfigPath(), raw)
	}
	if err != nil {
		return nil, errors.New("未能保存订阅源，原设置保持不变")
	}
	old := r.config
	r.config = config
	for _, repo := range old {
		current := r.find(repo.ID)
		if current.URL != repo.URL {
			delete(r.cache, repo.ID)
		}
		if current.URL != repo.URL || !current.Enabled {
			if pending := r.pending[repo.ID]; pending != nil {
				pending.cancel()
				delete(r.pending, repo.ID)
			}
		}
	}
	return r.statuses(), nil
}

func (engine *nativeEngine) saveModuleRepositories(next []ModuleRepository) ([]moduleRepositoryStatus, error) {
	r := engine.lockModuleRepositories()
	defer r.mu.Unlock()
	return engine.persistModuleRepositories(r, next)
}

func (engine *nativeEngine) saveModuleRepository(repo ModuleRepository) ([]moduleRepositoryStatus, error) {
	r := engine.lockModuleRepositories()
	defer r.mu.Unlock()
	next := slices.Clone(r.config)
	if repo.ID == "" {
		var id [12]byte
		if _, err := rand.Read(id[:]); err != nil {
			return nil, err
		}
		repo.ID = "repo_" + hex.EncodeToString(id[:])
		next = append(next, repo)
	} else if i := slices.IndexFunc(next, func(current ModuleRepository) bool { return current.ID == repo.ID }); i >= 0 {
		next[i] = repo
	} else {
		return nil, errors.New("订阅源已不存在")
	}
	return engine.persistModuleRepositories(r, next)
}

func (engine *nativeEngine) deleteModuleRepository(id string) ([]moduleRepositoryStatus, error) {
	if id == officialRepositoryID {
		return nil, errors.New("不能删除官方仓库")
	}
	r := engine.lockModuleRepositories()
	defer r.mu.Unlock()
	if r.find(id).ID == "" {
		return nil, errors.New("订阅源已不存在")
	}
	next := slices.DeleteFunc(slices.Clone(r.config), func(current ModuleRepository) bool { return current.ID == id })
	return engine.persistModuleRepositories(r, next)
}

type moduleRepositoryProbe struct {
	Name        string `json:"name"`
	URL         string `json:"url"`
	ModuleCount int    `json:"moduleCount"`
}

func (engine *nativeEngine) testModuleRepository(ctx context.Context, address string) (moduleRepositoryProbe, error) {
	address, err := normalizeRepositoryURL(address)
	if err != nil {
		return moduleRepositoryProbe{}, err
	}
	r := engine.lockModuleRepositories()
	slots := r.slots
	r.mu.Unlock()
	repo := ModuleRepository{URL: address}
	ctx, cancel := context.WithTimeout(ctx, repositoryIndexBudget(repo.indexAddresses()))
	defer cancel()
	index, err := engine.fetchRepositoryWithSlot(ctx, slots, repo)
	return moduleRepositoryProbe{Name: index.name, URL: address, ModuleCount: len(index.items)}, err
}

type cachedRepositoryIndex struct {
	index        repositoryIndex
	err          error
	expires      time.Time
	lastSyncedAt int64
	lastError    string
	moduleCount  int
}

type pendingRepositoryIndex struct {
	done   chan struct{}
	cancel context.CancelFunc
	index  repositoryIndex
	err    error
}

func (engine *nativeEngine) repositoryIndex(ctx context.Context, repo ModuleRepository, force bool) (repositoryIndex, error) {
	r := engine.lockModuleRepositories()
	current := r.find(repo.ID)
	if current.URL != repo.URL || !current.Enabled || !current.available() {
		r.mu.Unlock()
		return repositoryIndex{}, errors.New("该订阅源未启用或已变更")
	}
	cached := r.cache[repo.ID]
	if !force && time.Now().Before(cached.expires) {
		r.mu.Unlock()
		return cached.index, cached.err
	}
	pending := r.pending[repo.ID]
	if pending == nil {
		work, cancel := context.WithCancel(context.WithoutCancel(ctx))
		pending = &pendingRepositoryIndex{done: make(chan struct{}), cancel: cancel}
		r.pending[repo.ID] = pending
		go func() {
			defer cancel()
			pending.index, pending.err = engine.fetchRepositoryWithSlot(work, r.slots, repo)
			r.mu.Lock()
			defer r.mu.Unlock()
			if r.pending[repo.ID] == pending {
				delete(r.pending, repo.ID)
				cached.index, cached.err = pending.index, pending.err
				now := time.Now()
				if pending.err == nil {
					cached.lastSyncedAt, cached.moduleCount = now.UnixMilli(), len(pending.index.items)
					cached.lastError, cached.expires = "", now.Add(time.Minute)
				} else {
					cached.lastError, cached.expires = PublicError(pending.err).Error(), now.Add(10*time.Second)
				}
				r.cache[repo.ID] = cached
			}
			close(pending.done)
		}()
	}
	r.mu.Unlock()
	select {
	case <-ctx.Done():
		return repositoryIndex{}, ctx.Err()
	case <-pending.done:
		return pending.index, pending.err
	}
}

func (engine *nativeEngine) fetchRepositoryWithSlot(ctx context.Context, slots chan struct{}, repo ModuleRepository) (repositoryIndex, error) {
	select {
	case slots <- struct{}{}:
		defer func() { <-slots }()
	case <-ctx.Done():
		return repositoryIndex{}, ctx.Err()
	}
	return engine.fetchRepositoryIndex(ctx, repo)
}
