package core

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func moduleBundleFixture(t *testing.T) (string, string) {
	t.Helper()
	root := filepath.Join("..", "module_example", "jsexample")
	manifest, err := os.ReadFile(filepath.Join(root, moduleManifest))
	if err != nil {
		t.Fatal(err)
	}
	code, err := os.ReadFile(filepath.Join(root, moduleEntry))
	if err != nil {
		t.Fatal(err)
	}
	return string(manifest), string(code)
}

func TestModuleBundleInstallsOnlySelected(t *testing.T) {
	manifest, code := moduleBundleFixture(t)
	first := strings.ReplaceAll(manifest, "jsexample", "bundle-first")
	second := strings.ReplaceAll(manifest, "jsexample", "bundle-second")
	inner, err := zipModuleFiles([]byte(second), []byte(code))
	if err != nil {
		t.Fatal(err)
	}
	file := testModulePackage(t, "", map[string]string{
		"bundle/a/manifest.json": first,
		"bundle/a/main.js":       code,
		"bundle/b.zip":           string(inner),
		"bundle/c/manifest.json": first,
		"__MACOSX/manifest.json": second,
	})
	engine := &nativeEngine{downloader: &Downloader{cfg: Config{dataDir: t.TempDir()}}, cacheDirectory: t.TempDir()}
	t.Cleanup(func() {
		for _, id := range []string{"bundle-first", "bundle-second"} {
			if _, err := engine.uninstallModule(id); err != nil {
				t.Error(err)
			}
		}
	})
	ctx := context.Background()
	if _, err := engine.prepareModule(ctx, file, "", "", false); err == nil {
		t.Fatal("single package entry accepted a bundle")
	}
	items, err := engine.prepareModuleBundle(ctx, file)
	if err != nil || len(items) != 3 {
		t.Fatalf("preview = %+v, %v", items, err)
	}
	a, b, broken := items[0], items[1], items[2]
	if a.Module == nil || a.Module.ID != "bundle-first" || a.Module.Token == "" ||
		b.Module == nil || b.Module.ID != "bundle-second" || b.Module.Token == "" ||
		broken.Module != nil || !strings.Contains(broken.Error, moduleEntry) {
		t.Fatalf("unexpected preview: %+v", items)
	}
	if nativeSourceAvailable(a.Module.ID) || nativeSourceAvailable(b.Module.ID) {
		t.Fatal("preview enabled a source")
	}
	if _, err := engine.installModule(b.Module.Token); err != nil {
		t.Fatal(err)
	}
	if err := engine.discardModulePackages([]string{a.Module.Token, b.Module.Token}); err != nil {
		t.Fatal(err)
	}
	if _, err := engine.installModule(a.Module.Token); err == nil {
		t.Fatal("discarded module could be installed")
	}
	if nativeSourceAvailable(a.Module.ID) || !nativeSourceAvailable(b.Module.ID) {
		t.Fatal("only the selected source should be available")
	}
}

func TestModuleBundleCandidateLimit(t *testing.T) {
	manifest, code := moduleBundleFixture(t)
	files := make(map[string]string)
	for i := range 400 {
		id := fmt.Sprintf("bundle-limit-%d", i)
		files[id+"/"+moduleManifest] = strings.ReplaceAll(manifest, "jsexample", id)
		files[id+"/"+moduleEntry] = code
	}
	engine := &nativeEngine{downloader: &Downloader{cfg: Config{dataDir: t.TempDir()}}, cacheDirectory: t.TempDir()}
	ctx := context.Background()
	items, err := engine.prepareModuleBundle(ctx, testModulePackage(t, "", files))
	if err != nil || len(items) != 400 {
		t.Fatalf("400 candidates: got %d items, %v", len(items), err)
	}
	tokens := make([]string, 0, len(items))
	for _, item := range items {
		if item.Module == nil || item.Module.Token == "" || item.Error != "" {
			t.Fatalf("invalid candidate: %+v", item)
		}
		tokens = append(tokens, item.Module.Token)
	}
	if err := engine.discardModulePackages(tokens); err != nil {
		t.Fatal(err)
	}
	staged, err := os.ReadDir(filepath.Join(engine.cacheDirectory, modulePackageFolder))
	if err != nil || len(staged) != 0 {
		t.Fatalf("discarded stages = %v, %v", staged, err)
	}

	files["overflow/"+moduleManifest] = manifest
	files["overflow/"+moduleEntry] = code
	if _, err := engine.prepareModuleBundle(ctx, testModulePackage(t, "", files)); err == nil || err.Error() != "压缩包内候选站源超过 400 个" {
		t.Fatalf("401 candidates: %v", err)
	}
}

func TestModuleBundleRejectsDuplicateIDs(t *testing.T) {
	manifest, code := moduleBundleFixture(t)
	file := testModulePackage(t, "", map[string]string{
		"first/manifest.json":  manifest,
		"first/main.js":        code,
		"second/manifest.json": manifest,
		"second/main.js":       code,
	})
	engine := &nativeEngine{downloader: &Downloader{cfg: Config{dataDir: t.TempDir()}}, cacheDirectory: t.TempDir()}
	items, err := engine.prepareModuleBundle(context.Background(), file)
	if err != nil || len(items) != 2 {
		t.Fatalf("preview = %+v, %v", items, err)
	}
	for _, item := range items {
		if item.ID != "jsexample" || item.Module != nil || !strings.Contains(item.Error, "重复") {
			t.Fatalf("duplicate item = %+v", item)
		}
	}
	staged, err := os.ReadDir(filepath.Join(engine.cacheDirectory, modulePackageFolder))
	if err != nil || len(staged) != 0 {
		t.Fatalf("discarded stages = %v, %v", staged, err)
	}
}
