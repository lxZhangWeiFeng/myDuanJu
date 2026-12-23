package core

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"runtime"
)

type nativePythonSourceCheck struct {
	ID            string               `json:"id"`
	Name          string               `json:"name"`
	Compatibility *pythonCompatibility `json:"compatibility,omitempty"`
	LastIssue     *pythonDiagnostic    `json:"lastIssue,omitempty"`
	Error         string               `json:"error,omitempty"`
}

func (engine *nativeEngine) checkPythonCompatibility(ctx context.Context) ([]nativePythonSourceCheck, error) {
	if runtime.GOOS == "ios" {
		return nil, errPythonUnsupported
	}
	d := engine.downloader
	items := []nativePythonSourceCheck{}
	entries, err := os.ReadDir(d.moduleRoot())
	if errors.Is(err, os.ErrNotExist) {
		return items, nil
	}
	if err != nil {
		return nil, err
	}
	var inventory pythonImportInventory
	inventoryChecked := false
	for _, entry := range entries {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		if !entry.IsDir() || !moduleIDPattern.MatchString(entry.Name()) {
			continue
		}
		id := entry.Name()
		dir := filepath.Join(d.moduleRoot(), id)
		module, err := readModuleDefinition(dir)
		item := nativePythonSourceCheck{ID: id, Name: id}
		if module != nil && module.manifest.Runtime == moduleRuntimePython {
			if module.manifest.Name != "" {
				item.Name = module.manifest.Name
			}
		} else {
			if err == nil {
				continue
			}
			if info, err := os.Lstat(filepath.Join(dir, pythonEntry)); err != nil || !info.Mode().IsRegular() {
				continue
			}
		}
		if err != nil || module.manifest.ID != id || module.statEntry() != nil {
			item.Error = errPythonScript.Error()
			items = append(items, item)
			continue
		}
		script, err := module.readPythonScript()
		if err != nil {
			item.Error = errPythonScript.Error()
			items = append(items, item)
			continue
		}
		requirements, err := scanPythonRequirements(ctx, script)
		if err != nil {
			return nil, err
		}
		if saved := module.manifest.PythonRequires; requirements.Incomplete && saved != nil && !saved.Incomplete {
			requirements = saved
		}
		if !inventoryChecked {
			inventory = d.pythonImportInventory(ctx)
			inventoryChecked = true
		}
		item.Compatibility = inventory.check(requirements)
		if d.cacheScope(ctx, id) == nativeCacheDisk {
			if provider, ok := d.provider(id); ok {
				if active, ok := provider.(*jsProvider); ok && active.module.manifest.Runtime == moduleRuntimePython &&
					active.module.entryInfo != nil && os.SameFile(active.module.entryInfo, module.entryInfo) &&
					active.module.manifest.Version == module.manifest.Version && active.module.manifest.PythonSHA256 == module.manifest.PythonSHA256 {
					if issue := active.module.pythonIssue.Load(); issue != nil && issue.revision == d.python.dependencyRevision.Load() {
						item.LastIssue = issue
					}
				}
			}
		}
		items = append(items, item)
	}
	return items, ctx.Err()
}
