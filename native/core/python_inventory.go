package core

import (
	"archive/zip"
	"context"
	"errors"
	"os"
	"slices"
	"strings"
	"sync"
)

type pythonInventoryCache struct {
	mu       sync.Mutex
	revision uint64
	files    []pythonFileFingerprint
	imports  pythonImportInventory
}

func (c *pythonInventoryCache) clear() {
	c.mu.Lock()
	c.files, c.imports = nil, nil
	c.mu.Unlock()
}

func (d *Downloader) pythonInventoryFiles(runtime *os.File) []pythonFileFingerprint {
	info, err := runtime.Stat()
	if err != nil {
		return nil
	}
	files := []pythonFileFingerprint{{path: runtime.Name(), size: info.Size(), modTime: info.ModTime(), info: info}}
	entries, err := os.ReadDir(d.pythonDependencyRoot())
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil
	}
	for _, entry := range entries {
		name := entry.Name()
		if !strings.HasPrefix(name, pythonDependencyPrefix) || !strings.HasSuffix(name, pythonDependencyExt) {
			continue
		}
		info, err := entry.Info()
		if err != nil || !info.Mode().IsRegular() || len(files) > pythonDependencyLimit {
			return nil
		}
		files = append(files, pythonFileFingerprint{path: name, size: info.Size(), modTime: info.ModTime(), info: info})
	}
	return files
}

func samePythonInventory(a, b []pythonFileFingerprint) bool {
	return len(a) > 0 && slices.EqualFunc(a, b, func(x, y pythonFileFingerprint) bool {
		return x.info.Mode() == y.info.Mode() && pythonFingerprintMatches(&x, y)
	})
}

func (d *Downloader) pythonImportInventory(ctx context.Context) pythonImportInventory {
	c := &d.python.inventory
	c.mu.Lock()
	defer c.mu.Unlock()
	if ctx.Err() != nil {
		return nil
	}
	file, err := d.openPython()
	if err != nil {
		c.files, c.imports = nil, nil
		return nil
	}
	defer file.Close()
	revision := d.python.dependencyRevision.Load()
	files := d.pythonInventoryFiles(file)
	if c.revision == revision && samePythonInventory(c.files, files) {
		return c.imports
	}
	c.files, c.imports = nil, nil
	archive, err := zip.NewReader(file, pythonBytes)
	if err != nil {
		return nil
	}
	inventory := pythonBaseImportInventory(archive)
	wheels, items, err := d.readPythonDependencies(ctx, inventory, "")
	if err != nil {
		return inventory
	}
	for _, wheel := range wheels {
		for name := range wheel.imports {
			inventory[name] = pythonImportShared
		}
	}
	if len(items) == len(wheels) && files != nil &&
		samePythonInventory(files, d.pythonInventoryFiles(file)) && revision == d.python.dependencyRevision.Load() {
		c.revision, c.files, c.imports = revision, files, inventory
	}
	return inventory
}
