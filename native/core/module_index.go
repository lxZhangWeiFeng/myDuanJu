package core

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"regexp"
	"runtime"
	"slices"
	"strings"
	"sync"
	"time"
)

const (
	moduleIndexFormat       = 1
	moduleIndexBytes        = 1 << 20
	moduleFetchTimeout      = 10 * time.Second
	moduleIndexMirrorBudget = 18 * time.Second
	moduleIndexAttemptLimit = 2500 * time.Millisecond
	moduleIndexLimit        = 400
)

var (
	nativeDisableOnlineModuleRepo = ""
	moduleIndexAddresses          = repositoryAddresses(officialRepositoryURL)
	moduleFileAddresses           = append(append([]string{"https://raw.githubusercontent.com/%s/%s/%s"}, jsDelivrModuleAddresses("%s", "%s", "%s")...), githubMirrors("https://raw.githubusercontent.com/%s/%s/%s")...)
	moduleIndexRepo               = regexp.MustCompile(`^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$`)
	moduleIndexTag                = regexp.MustCompile(`^v\d+\.\d+\.\d+$`)
	moduleIndexVersion            = regexp.MustCompile(`^\d{1,9}\.\d{1,9}\.\d{1,9}$`)
	moduleIndexHash               = regexp.MustCompile(`^[0-9a-f]{64}$`)
)

func githubMirrors(address string) []string {
	mirrors := make([]string, 0, len(releaseMirrorPrefixes))
	for _, prefix := range releaseMirrorPrefixes {
		mirrors = append(mirrors, strings.TrimRight(prefix, "/")+"/"+address)
	}
	return mirrors
}

func jsDelivrModuleAddresses(repo, ref, file string) []string {
	asset := "/gh/" + repo + "@" + ref + "/" + file
	return []string{
		"https://cdn.jsdelivr.net" + asset,
		"https://fastly.jsdelivr.net" + asset,
		"https://testingcf.jsdelivr.net" + asset,
	}
}

func repositoryAddresses(address string) []string {
	addresses := []string{address}
	u, err := url.Parse(address)
	if err != nil || u.Host != "raw.githubusercontent.com" || u.User != nil || u.RawQuery != "" {
		return addresses
	}
	parts := strings.SplitN(strings.TrimPrefix(u.EscapedPath(), "/"), "/", 4)
	if len(parts) == 4 && moduleIndexRepo.MatchString(parts[0]+"/"+parts[1]) {
		ref, file := parts[2], parts[3]
		if ref == "refs" {
			ref = ""
			if tail := strings.SplitN(file, "/", 3); len(tail) == 3 && (tail[0] == "heads" || tail[0] == "tags") {
				ref, file = tail[1], tail[2]
			}
		}
		if ref != "" && ref != "HEAD" && file != "" {
			addresses = append(addresses, jsDelivrModuleAddresses(parts[0]+"/"+parts[1], ref, file)...)
		}
	}
	return append(addresses, githubMirrors(address)...)
}

type moduleIndexEntry struct {
	ID                 string            `json:"id"`
	Name               string            `json:"name"`
	Version            string            `json:"version"`
	Description        string            `json:"description"`
	API                int               `json:"api"`
	Adult              bool              `json:"adult"`
	Repo               string            `json:"repo,omitempty"`
	Tag                string            `json:"tag,omitempty"`
	SHA256             map[string]string `json:"sha256,omitempty"`
	Bundled            bool              `json:"bundled,omitempty"`
	Runtime            string            `json:"runtime"`
	RepositoryID       string            `json:"repositoryId,omitempty"`
	RepositoryName     string            `json:"repositoryName,omitempty"`
	RepositoryURL      string            `json:"repositoryUrl,omitempty"`
	RepositoryPriority int               `json:"repositoryPriority,omitempty"`
	packageURL         string
	manifestURL        string
	entryURL           string
	scriptURL          string
	digest             string
}

func (entry moduleIndexEntry) usable() bool {
	return entry.API >= moduleMinAPIVersion && entry.API <= moduleAPIVersion && moduleIDPattern.MatchString(entry.ID) && strings.TrimSpace(entry.Name) != "" &&
		moduleIndexRepo.MatchString(entry.Repo) && !strings.HasSuffix(entry.Repo, "/.") && !strings.HasSuffix(entry.Repo, "/..") && moduleIndexTag.MatchString(entry.Tag) &&
		moduleIndexHash.MatchString(entry.SHA256[moduleManifest]) && moduleIndexHash.MatchString(entry.SHA256[moduleEntry])
}

func prefersIndexEntry(candidate, existing moduleIndexEntry) bool {
	if candidate.API != existing.API {
		return candidate.API > existing.API
	}
	return newerModuleVersion(candidate.Version, existing.Version)
}

func prefersRepositoryEntry(candidate, existing moduleIndexEntry) bool {
	if newerModuleVersion(candidate.Version, existing.Version) {
		return true
	}
	if newerModuleVersion(existing.Version, candidate.Version) {
		return false
	}
	if candidate.RepositoryPriority != existing.RepositoryPriority {
		return candidate.RepositoryPriority > existing.RepositoryPriority
	}
	return candidate.API > existing.API
}

type repositoryIndex struct {
	name   string
	items  []moduleIndexEntry
	mirror int
}

func parseModuleIndex(raw []byte) ([]moduleIndexEntry, error) {
	index, err := parseRepositoryIndex(raw, officialRepositoryURL, true)
	return index.items, err
}

func parseRepositoryIndex(raw []byte, address string, official bool) (repositoryIndex, error) {
	return parseRepositoryIndexForPlatform(raw, address, official, runtime.GOOS)
}

func moduleRuntimeSupported(runtimeName, platform string) bool {
	return runtimeName == moduleRuntimeJS || runtimeName == moduleRuntimePython && platform != "ios"
}

func parseRepositoryIndexForPlatform(raw []byte, address string, official bool, platform string) (repositoryIndex, error) {
	var input struct {
		Format  int               `json:"format"`
		Name    string            `json:"name"`
		BaseURL string            `json:"baseUrl"`
		Modules []json.RawMessage `json:"modules"`
	}
	if err := json.Unmarshal(raw, &input); err != nil {
		return repositoryIndex{}, errors.New("索引格式无效")
	}
	if input.Format != moduleIndexFormat {
		return repositoryIndex{}, fmt.Errorf("索引格式为第 %d 版，请更新应用", input.Format)
	}
	if input.Modules == nil || !official && len(input.Modules) > moduleIndexLimit {
		return repositoryIndex{}, errors.New("索引模块列表无效或超过 400 个")
	}
	base, err := httpModuleURL(address)
	if err != nil {
		return repositoryIndex{}, err
	}
	if input.BaseURL != "" && !official {
		root, err := resolveRepositoryAsset(base, input.BaseURL)
		if err != nil {
			return repositoryIndex{}, err
		}
		base, _ = url.Parse(root)
		if !strings.HasSuffix(base.Path, "/") {
			base.Path += "/"
			base.RawPath = ""
		}
	}
	name := strings.TrimSpace(input.Name)
	if !validRepositoryName(name) {
		name = ""
	}
	entries := []moduleIndexEntry{}
	positions := map[string]int{}
	for _, raw := range input.Modules {
		entry, ok := parseRepositoryEntry(raw, base, official)
		if !ok || !moduleRuntimeSupported(entry.Runtime, platform) {
			continue
		}
		if pos, exists := positions[entry.ID]; exists {
			prefer := prefersRepositoryEntry(entry, entries[pos])
			if official {
				prefer = prefersIndexEntry(entry, entries[pos])
			}
			if prefer {
				entries[pos] = entry
			}
			continue
		}
		positions[entry.ID] = len(entries)
		entries = append(entries, entry)
	}
	return repositoryIndex{name: name, items: entries}, nil
}

func resolveRepositoryAsset(base *url.URL, value string) (string, error) {
	if value == "" {
		return "", nil
	}
	value = strings.TrimSpace(value)
	if value == "" {
		return "", errRepositoryURL
	}
	reference, err := url.Parse(value)
	if err != nil {
		return "", errRepositoryURL
	}
	u, err := httpModuleURL(base.ResolveReference(reference).String())
	if err != nil {
		return "", err
	}
	if u.Host == "github.com" && (strings.Contains(u.Path, "/blob/") || strings.Contains(u.Path, "/raw/")) {
		return normalizeRepositoryURL(u.String())
	}
	return u.String(), nil
}

func parseRepositoryEntry(raw []byte, base *url.URL, official bool) (moduleIndexEntry, bool) {
	var entry moduleIndexEntry
	input := struct {
		*moduleIndexEntry
		Hashes      json.RawMessage `json:"sha256"`
		URL         string          `json:"url"`
		PackageURL  string          `json:"packageUrl"`
		ManifestURL string          `json:"manifestUrl"`
		EntryURL    string          `json:"entryUrl"`
		ScriptURL   string          `json:"scriptUrl"`
	}{moduleIndexEntry: &entry}
	if json.Unmarshal(raw, &input) != nil {
		return entry, false
	}
	if !official && (!moduleIndexVersion.MatchString(entry.Version) || len(entry.Name) > 256 || strings.ContainsAny(entry.Name, "\x00\n\r")) {
		return entry, false
	}
	entry.Name = strings.TrimSpace(entry.Name)
	entry.Bundled, entry.RepositoryID, entry.RepositoryName, entry.RepositoryURL, entry.RepositoryPriority = false, "", "", "", 0
	if entry.Runtime == "" {
		entry.Runtime = moduleRuntimeJS
	}
	if len(input.Hashes) != 0 && string(input.Hashes) != "null" {
		if input.Hashes[0] == '"' {
			if json.Unmarshal(input.Hashes, &entry.digest) != nil {
				return entry, false
			}
			entry.digest = strings.ToLower(entry.digest)
			if !moduleIndexHash.MatchString(entry.digest) {
				return entry, false
			}
		} else if json.Unmarshal(input.Hashes, &entry.SHA256) != nil {
			return entry, false
		}
		for key, value := range entry.SHA256 {
			if !official {
				value = strings.ToLower(value)
				entry.SHA256[key] = value
			}
			if !moduleIndexHash.MatchString(value) {
				return entry, false
			}
		}
	}
	if input.PackageURL == "" {
		input.PackageURL = input.URL
	}
	direct := input.PackageURL != "" || input.ManifestURL != "" || input.EntryURL != "" || input.ScriptURL != ""
	if !direct || official {
		return entry, !direct && entry.Runtime == moduleRuntimeJS && entry.usable()
	}
	if entry.API == 0 {
		entry.API = moduleAPIVersion
	}
	if !moduleIDPattern.MatchString(entry.ID) || entry.Name == "" ||
		entry.API < moduleMinAPIVersion || entry.API > moduleAPIVersion {
		return entry, false
	}
	switch entry.Runtime {
	case moduleRuntimePython:
		entry.Adult = true
		if (input.PackageURL == "") == (input.ScriptURL == "") || input.EntryURL != "" || input.ManifestURL != "" {
			return entry, false
		}
	case moduleRuntimeJS:
		if input.ScriptURL != "" || (input.PackageURL == "" && (input.EntryURL == "" || input.ManifestURL == "")) ||
			(input.PackageURL != "" && (input.EntryURL != "" || input.ManifestURL != "")) {
			return entry, false
		}
	default:
		return entry, false
	}
	for _, asset := range []struct {
		raw  string
		dest *string
	}{
		{input.PackageURL, &entry.packageURL}, {input.ManifestURL, &entry.manifestURL}, {input.EntryURL, &entry.entryURL}, {input.ScriptURL, &entry.scriptURL},
	} {
		resolved, err := resolveRepositoryAsset(base, asset.raw)
		if err != nil {
			return entry, false
		}
		*asset.dest = resolved
	}
	switch {
	case entry.manifestURL != "":
		if entry.digest != "" || entry.SHA256 != nil && (entry.SHA256[moduleManifest] == "" || entry.SHA256[moduleEntry] == "") {
			return entry, false
		}
	case entry.SHA256 != nil:
		key := "package.zip"
		if entry.scriptURL != "" {
			key = pythonEntry
		}
		entry.digest = entry.SHA256[key]
		if entry.digest == "" {
			return entry, false
		}
	}
	return entry, true
}

func (repo ModuleRepository) indexAddresses() []string {
	if repo.ID == officialRepositoryID {
		return moduleIndexAddresses
	}
	return repositoryAddresses(repo.URL)
}

func repositoryIndexBudget(addresses []string) time.Duration {
	if len(addresses) > 1 {
		return moduleIndexMirrorBudget
	}
	return moduleFetchTimeout
}

func (engine *nativeEngine) fetchRepositoryIndex(ctx context.Context, repo ModuleRepository) (repositoryIndex, error) {
	addresses := repo.indexAddresses()
	official := repo.ID == officialRepositoryID
	ctx, cancel := context.WithTimeout(ctx, repositoryIndexBudget(addresses))
	defer cancel()
	var failures []string
	for mirror, address := range addresses {
		if ctx.Err() != nil {
			break
		}
		attempt := ctx
		stop := func() {}
		if len(addresses) > 1 {
			attempt, stop = context.WithTimeout(ctx, moduleIndexAttemptLimit)
		}
		raw, resolved, err := engine.fetchLimitedResource(attempt, address, moduleIndexBytes, 0)
		stop()
		if err == nil {
			if official || mirror != 0 {
				resolved = repo.URL
			}
			var index repositoryIndex
			if index, err = parseRepositoryIndex(raw, resolved, official); err == nil {
				index.mirror = mirror
				return index, nil
			}
		}
		failures = append(failures, err.Error())
	}
	if ctx.Err() != nil {
		return repositoryIndex{}, fmt.Errorf("读取模块索引失败：%w", ctx.Err())
	}
	return repositoryIndex{}, fmt.Errorf("读取模块索引失败：%s", strings.Join(failures, "；"))
}

func onlineModuleRepositoryEnabled() bool {
	switch strings.ToLower(strings.TrimSpace(nativeDisableOnlineModuleRepo)) {
	case "1", "true", "yes":
		return false
	default:
		return true
	}
}

type moduleIndexOptions struct {
	force        bool
	updatesOnly  bool
	repositoryID string
}

func (engine *nativeEngine) moduleStore(ctx context.Context, options moduleIndexOptions) (map[string]any, error) {
	r := engine.lockModuleRepositories()
	config := slices.Clone(r.config)
	r.mu.Unlock()
	fetched := make([]repositoryIndex, len(config))
	fetchErrors := make([]error, len(config))
	var group sync.WaitGroup
	for i, repo := range config {
		if !repo.Enabled || !repo.available() || options.updatesOnly && !repo.AutoUpdate || options.repositoryID != "" && repo.ID != options.repositoryID {
			continue
		}
		group.Go(func() { fetched[i], fetchErrors[i] = engine.repositoryIndex(ctx, repo, options.force) })
	}
	group.Wait()
	if err := ctx.Err(); errors.Is(err, context.Canceled) {
		return nil, err
	}
	items := []moduleIndexEntry{}
	if options.repositoryID == "" {
		items = append(items, bundledIndexEntries()...)
	}
	alternatives := []moduleIndexEntry{}
	positions := map[string]int{}
	for i, index := range fetched {
		repo := config[i]
		for _, entry := range index.items {
			entry.RepositoryID, entry.RepositoryName, entry.RepositoryURL, entry.RepositoryPriority = repo.ID, repo.Name, repo.URL, repo.Priority
			if pos, exists := positions[entry.ID]; exists {
				if prefersRepositoryEntry(entry, items[pos]) {
					entry, items[pos] = items[pos], entry
				}
				alternatives = append(alternatives, entry)
				continue
			}
			positions[entry.ID] = len(items)
			items = append(items, entry)
		}
	}
	states := engine.moduleRepositoryStatuses()
	if errors.Is(ctx.Err(), context.DeadlineExceeded) {
		for i, err := range fetchErrors {
			if !errors.Is(err, context.DeadlineExceeded) {
				continue
			}
			for j, state := range states {
				if state.ID == config[i].ID && state.URL == config[i].URL && state.Enabled && state.Available {
					states[j].LastError = PublicError(err).Error()
					break
				}
			}
		}
	}
	result := map[string]any{"items": items, "alternatives": alternatives, "repositories": states}
	for _, state := range states {
		if state.ID == officialRepositoryID && state.Enabled && state.Available && state.LastError != "" && options.repositoryID == "" {
			result["warning"] = state.LastError
			break
		}
	}
	return result, nil
}

func (engine *nativeEngine) fetchIndexedFile(ctx context.Context, entry moduleIndexEntry, mirror int, name string, limit int) ([]byte, error) {
	var failures []string
	for offset := range moduleFileAddresses {
		pattern := moduleFileAddresses[(mirror+offset)%len(moduleFileAddresses)]
		data, err := engine.fetchModuleResource(ctx, fmt.Sprintf(pattern, entry.Repo, entry.Tag, name), limit)
		if err == nil {
			if verifyModuleDigest(data, entry.SHA256[name]) {
				return data, nil
			}
			err = errors.New("文件校验不符")
		}
		failures = append(failures, err.Error())
		if ctx.Err() != nil {
			break
		}
	}
	return nil, fmt.Errorf("下载 %s 的 %s 失败：%s", entry.Name, name, strings.Join(failures, "；"))
}

func verifyModuleDigest(data []byte, digest string) bool {
	if digest == "" {
		return true
	}
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:]) == digest
}

func (engine *nativeEngine) fetchModuleResource(ctx context.Context, address string, limit int) ([]byte, error) {
	ctx, cancel := context.WithTimeout(ctx, moduleFetchTimeout)
	defer cancel()
	return engine.fetchLimited(ctx, address, limit)
}

func zipModuleFiles(manifest, code []byte) ([]byte, error) {
	return zipModuleEntry(manifest, code, moduleEntry)
}

func zipModuleEntry(manifest, code []byte, entry string) ([]byte, error) {
	var buffer bytes.Buffer
	archive := zip.NewWriter(&buffer)
	for _, file := range []struct {
		name string
		data []byte
	}{{moduleManifest, manifest}, {entry, code}} {
		writer, err := archive.Create(file.name)
		if err != nil {
			return nil, err
		}
		if _, err := writer.Write(file.data); err != nil {
			return nil, err
		}
	}
	if err := archive.Close(); err != nil {
		return nil, err
	}
	return buffer.Bytes(), nil
}
