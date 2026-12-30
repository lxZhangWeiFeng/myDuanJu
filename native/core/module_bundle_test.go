package core

import (
	"archive/zip"
	"bytes"
	"context"
	"errors"
	"fmt"
	"math/rand"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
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

func assertNoModuleBundleExports(t *testing.T, engine *nativeEngine) {
	t.Helper()
	files, err := filepath.Glob(filepath.Join(engine.cacheDirectory, "module-bundle-*.zip"))
	if err != nil || len(files) != 0 {
		t.Fatalf("导出失败后仍有临时 ZIP：%v %v", files, err)
	}
}

func TestExportModuleBundleRoundTrip(t *testing.T) {
	src, dst := backupEngine(t), backupEngine(t)
	manifest, code := moduleBundleFixture(t)
	ids := []string{"bundle-export-z", "bundle-export-a"}
	original := slices.Clone(ids)
	expected := make(map[string]string)
	for _, id := range ids {
		raw := strings.ReplaceAll(manifest, "jsexample", id)
		if err := src.downloader.writeModuleLocked(id, []byte(raw), []byte(code)); err != nil {
			t.Fatal(err)
		}
		expected[id+"/"+moduleManifest] = raw
		expected[id+"/"+moduleEntry] = code
		for _, name := range []string{"account.json", "cookies.json", "cache.json", "preferences.json", backupConfigFile} {
			if err := os.WriteFile(filepath.Join(src.downloader.moduleRoot(), id, name), []byte("private"), 0o600); err != nil {
				t.Fatal(err)
			}
		}
	}
	file, err := src.exportModuleBundle(t.Context(), ids)
	if err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(ids, original) {
		t.Fatalf("导出修改了调用方的列表：%v", ids)
	}
	archive, err := zip.OpenReader(file)
	if err != nil {
		t.Fatal(err)
	}
	defer archive.Close()
	var names []string
	for _, entry := range archive.File {
		names = append(names, entry.Name)
		body, err := readPackageFile(entry, moduleEntryBytes)
		if want, ok := expected[entry.Name]; err != nil || !ok || string(body) != want || !entry.Mode().IsRegular() {
			t.Fatalf("ZIP 内容异常：%s %v", entry.Name, err)
		}
	}
	wantNames := []string{
		"bundle-export-a/manifest.json", "bundle-export-a/main.js",
		"bundle-export-z/manifest.json", "bundle-export-z/main.js",
	}
	if !slices.Equal(names, wantNames) {
		t.Fatalf("ZIP 目录或顺序不符合约定：%v", names)
	}
	slices.Reverse(ids)
	second, err := src.exportModuleBundle(t.Context(), ids)
	if err != nil {
		t.Fatal(err)
	}
	firstBytes, err := os.ReadFile(file)
	if err != nil {
		t.Fatal(err)
	}
	secondBytes, err := os.ReadFile(second)
	if err != nil || !bytes.Equal(firstBytes, secondBytes) {
		t.Fatal("相同站源的 ZIP 不确定", err)
	}
	items, err := dst.prepareModuleBundle(t.Context(), file)
	if err != nil || len(items) != len(ids) {
		t.Fatalf("导入预览失败：%+v %v", items, err)
	}
	t.Cleanup(func() {
		for _, id := range ids {
			if _, err := dst.uninstallModule(id); err != nil {
				t.Error(err)
			}
		}
	})
	for _, item := range items {
		if item.Module == nil || item.Error != "" || item.Module.Token == "" {
			t.Fatalf("导入候选异常：%+v", item)
		}
		id := item.Module.ID
		if _, err := dst.installModule(item.Module.Token); err != nil {
			t.Fatal(err)
		}
		if !nativeSourceAvailable(id) {
			t.Fatalf("站源未加载：%s", id)
		}
		directory := filepath.Join(dst.downloader.moduleRoot(), id)
		module, err := readModuleFiles(directory, true)
		if err != nil || module.program == nil {
			t.Fatalf("安装后无法编译站源：%s %v", id, err)
		}
		for _, name := range []string{moduleManifest, moduleEntry} {
			body, err := os.ReadFile(filepath.Join(directory, name))
			if err != nil || string(body) != expected[id+"/"+name] {
				t.Fatalf("安装后文件不一致：%s/%s %v", id, name, err)
			}
		}
	}
}

func TestExportModuleBundleSingleSourceCompatibility(t *testing.T) {
	src, dst := backupEngine(t), backupEngine(t)
	manifest, code := moduleBundleFixture(t)
	const id = "bundle-export-single"
	manifest = strings.ReplaceAll(manifest, "jsexample", id)
	if err := src.downloader.writeModuleLocked(id, []byte(manifest), []byte(code)); err != nil {
		t.Fatal(err)
	}
	file, err := src.exportModuleBundle(t.Context(), []string{id})
	if err != nil {
		t.Fatal(err)
	}
	single, err := dst.prepareModule(t.Context(), file, "", "", false)
	if err != nil || single.ID != id || single.Token == "" {
		t.Fatalf("单源预览失败：%+v %v", single, err)
	}
	items, err := dst.prepareModuleBundle(t.Context(), file)
	if err != nil || len(items) != 1 || items[0].Module == nil || items[0].Module.ID != id || items[0].Module.Token == "" || items[0].Error != "" {
		t.Fatalf("多源预览失败：%+v %v", items, err)
	}
	if err := dst.discardModulePackages([]string{single.Token, items[0].Module.Token}); err != nil {
		t.Fatal(err)
	}
}

func TestExportModuleBundleRejectsInvalidIDs(t *testing.T) {
	tooMany := make([]string, moduleBundleItems+1)
	for i := range tooMany {
		tooMany[i] = fmt.Sprintf("bundle-%03d", i)
	}
	cases := [][]string{
		nil, {}, {""}, {"../escape"}, {"UPPER"}, {"a/b"}, {`a\b`},
		{strings.Repeat("x", 33)}, {"duplicate", "duplicate"}, tooMany,
	}
	for i, ids := range cases {
		t.Run(fmt.Sprint(i), func(t *testing.T) {
			engine := backupEngine(t)
			file, err := engine.exportModuleBundle(t.Context(), ids)
			if err == nil || file != "" {
				t.Fatalf("接受了无效列表：%v %q %v", ids, file, err)
			}
			assertNoModuleBundleExports(t, engine)
		})
	}
}

func TestExportModuleBundleCleansUpInvalidModules(t *testing.T) {
	manifest, code := moduleBundleFixture(t)
	cases := []struct {
		name   string
		mutate func(string) error
	}{
		{"missing-module", os.RemoveAll},
		{"missing-manifest", func(dir string) error { return os.Remove(filepath.Join(dir, moduleManifest)) }},
		{"missing-script", func(dir string) error { return os.Remove(filepath.Join(dir, moduleEntry)) }},
		{"broken-manifest", func(dir string) error {
			return os.WriteFile(filepath.Join(dir, moduleManifest), []byte("{"), 0o600)
		}},
		{"mismatched-id", func(dir string) error {
			return os.WriteFile(filepath.Join(dir, moduleManifest), []byte(manifest), 0o600)
		}},
		{"invalid-manifest", func(dir string) error {
			raw := strings.ReplaceAll(strings.ReplaceAll(manifest, "jsexample", "z-broken"), `"api": 1`, `"api": 999`)
			return os.WriteFile(filepath.Join(dir, moduleManifest), []byte(raw), 0o600)
		}},
		{"python-runtime", func(dir string) error {
			raw := strings.ReplaceAll(strings.ReplaceAll(manifest, "jsexample", "z-broken"), `"js"`, `"python"`)
			return os.WriteFile(filepath.Join(dir, moduleManifest), []byte(raw), 0o600)
		}},
		{"broken-script", func(dir string) error {
			return os.WriteFile(filepath.Join(dir, moduleEntry), []byte("function ("), 0o600)
		}},
		{"oversized-manifest", func(dir string) error {
			return os.Truncate(filepath.Join(dir, moduleManifest), moduleManifestBytes+1)
		}},
		{"oversized-script", func(dir string) error {
			return os.Truncate(filepath.Join(dir, moduleEntry), moduleEntryBytes+1)
		}},
		{"nonregular-script", func(dir string) error {
			file := filepath.Join(dir, moduleEntry)
			if err := os.Remove(file); err != nil {
				return err
			}
			return os.Mkdir(file, 0o700)
		}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			engine := backupEngine(t)
			ids := []string{"a-valid", "z-broken"}
			for _, id := range ids {
				raw := strings.ReplaceAll(manifest, "jsexample", id)
				if err := engine.downloader.writeModuleLocked(id, []byte(raw), []byte(code)); err != nil {
					t.Fatal(err)
				}
			}
			if err := tc.mutate(filepath.Join(engine.downloader.moduleRoot(), "z-broken")); err != nil {
				t.Fatal(err)
			}
			file, err := engine.exportModuleBundle(t.Context(), ids)
			if err == nil || file != "" {
				t.Fatalf("导出了损坏的站源：%q %v", file, err)
			}
			if strings.Contains(err.Error(), "备份压缩包") {
				t.Fatalf("导出错误使用了备份文案：%v", err)
			}
			switch tc.name {
			case "invalid-manifest", "python-runtime", "broken-script":
			default:
				if want := "z-broken：站源文件不完整或已损坏"; err.Error() != want {
					t.Fatalf("导出错误 = %q，期望 %q", err, want)
				}
			}
			assertNoModuleBundleExports(t, engine)
		})
	}
}

func TestExportModuleBundleRejectsLinks(t *testing.T) {
	manifest, code := moduleBundleFixture(t)
	for _, name := range []string{".", moduleManifest, moduleEntry} {
		t.Run(name, func(t *testing.T) {
			engine, outside := backupEngine(t), backupEngine(t)
			const id = "bundle-export-link"
			raw := []byte(strings.ReplaceAll(manifest, "jsexample", id))
			for _, item := range []*nativeEngine{engine, outside} {
				if err := item.downloader.writeModuleLocked(id, raw, []byte(code)); err != nil {
					t.Fatal(err)
				}
			}
			link := filepath.Join(engine.downloader.moduleRoot(), id, name)
			if err := os.RemoveAll(link); err != nil {
				t.Fatal(err)
			}
			if err := os.Symlink(filepath.Join(outside.downloader.moduleRoot(), id, name), link); err != nil {
				t.Skip(err)
			}
			file, err := engine.exportModuleBundle(t.Context(), []string{id})
			if want := id + "：站源文件不完整或已损坏"; err == nil || err.Error() != want || file != "" {
				t.Fatalf("符号链接导出 = %q %v，期望错误 %q", file, err, want)
			}
			assertNoModuleBundleExports(t, engine)
		})
	}
}

func TestExportModuleBundleCancellationAndCacheFailure(t *testing.T) {
	engine := backupEngine(t)
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if file, err := engine.exportModuleBundle(ctx, []string{"cancelled"}); !errors.Is(err, context.Canceled) || file != "" {
		t.Fatalf("未取消导出：%q %v", file, err)
	}
	assertNoModuleBundleExports(t, engine)
	manifest, code := moduleBundleFixture(t)
	if err := engine.downloader.writeModuleLocked("jsexample", []byte(manifest), []byte(code)); err != nil {
		t.Fatal(err)
	}
	engine.cacheDirectory = filepath.Join(engine.cacheDirectory, "missing")
	if file, err := engine.exportModuleBundle(t.Context(), []string{"jsexample"}); err == nil || file != "" {
		t.Fatalf("忽略了临时文件创建失败：%q %v", file, err)
	}
	assertNoModuleBundleExports(t, engine)
}

func TestExportModuleBundlePrunesExpiredArchives(t *testing.T) {
	manifest, code := moduleBundleFixture(t)
	for _, broken := range []bool{false, true} {
		t.Run(fmt.Sprintf("broken-%t", broken), func(t *testing.T) {
			engine := backupEngine(t)
			entry := code
			if broken {
				entry = "function ("
			}
			if err := engine.downloader.writeModuleLocked("jsexample", []byte(manifest), []byte(entry)); err != nil {
				t.Fatal(err)
			}
			cases := []struct {
				name   string
				age    time.Duration
				remove bool
			}{
				{"module-bundle-expired.zip", 2 * modulePackageTTL, true},
				{"module-bundle-recent.zip", modulePackageTTL / 2, false},
				{"module-bundle-future.zip", -modulePackageTTL, false},
				{"module-bundle-expired.tmp", 2 * modulePackageTTL, false},
				{"backup-expired.zip", 2 * modulePackageTTL, false},
			}
			for _, tc := range cases {
				name := filepath.Join(engine.cacheDirectory, tc.name)
				if err := os.WriteFile(name, []byte("keep"), 0o600); err != nil {
					t.Fatal(err)
				}
				modified := time.Now().Add(-tc.age)
				if err := os.Chtimes(name, modified, modified); err != nil {
					t.Fatal(err)
				}
			}
			directory := filepath.Join(engine.cacheDirectory, "module-bundle-directory.zip")
			if err := os.Mkdir(directory, 0o700); err != nil {
				t.Fatal(err)
			}
			modified := time.Now().Add(-2 * modulePackageTTL)
			if err := os.Chtimes(directory, modified, modified); err != nil {
				t.Fatal(err)
			}
			file, err := engine.exportModuleBundle(t.Context(), []string{"jsexample"})
			if broken {
				if err == nil || file != "" {
					t.Fatalf("导出损坏脚本：%q %v", file, err)
				}
			} else {
				if err != nil {
					t.Fatal(err)
				}
				if _, err := os.Stat(file); err != nil {
					t.Fatal("清理删除了本次导出", err)
				}
				if err := os.Remove(file); err != nil {
					t.Fatal(err)
				}
			}
			for _, tc := range cases {
				_, err := os.Stat(filepath.Join(engine.cacheDirectory, tc.name))
				if tc.remove && !os.IsNotExist(err) || !tc.remove && err != nil {
					t.Fatalf("残留清理结果异常：%s %v", tc.name, err)
				}
			}
			if _, err := os.Stat(directory); err != nil {
				t.Fatal("清理不应删除同名目录", err)
			}
			files, err := os.ReadDir(engine.cacheDirectory)
			if err != nil || len(files) != len(cases) {
				t.Fatalf("清理后仍有额外文件：%v %v", files, err)
			}
		})
	}
}

func TestExportModuleBundlePruneKeepsSymbolicLinks(t *testing.T) {
	engine := backupEngine(t)
	outside := filepath.Join(t.TempDir(), "private.zip")
	if err := os.WriteFile(outside, []byte("private"), 0o600); err != nil {
		t.Fatal(err)
	}
	modified := time.Now().Add(-2 * modulePackageTTL)
	if err := os.Chtimes(outside, modified, modified); err != nil {
		t.Fatal(err)
	}
	link := filepath.Join(engine.cacheDirectory, "module-bundle-linked.zip")
	if err := os.Symlink(outside, link); err != nil {
		t.Skip(err)
	}
	engine.pruneModuleBundleExports()
	if _, err := os.Lstat(link); err != nil {
		t.Fatal("清理不应处理符号链接", err)
	}
	if raw, err := os.ReadFile(outside); err != nil || string(raw) != "private" {
		t.Fatal("清理影响了缓存外文件", err)
	}
}

func TestExportModuleBundleHidesStoragePaths(t *testing.T) {
	manifest, code := moduleBundleFixture(t)
	for _, missingRoot := range []bool{true, false} {
		t.Run(fmt.Sprintf("missing-root-%t", missingRoot), func(t *testing.T) {
			engine := backupEngine(t)
			want := "无法读取已安装站源文件，请检查存储权限"
			if !missingRoot {
				if err := engine.downloader.writeModuleLocked("jsexample", []byte(manifest), []byte(code)); err != nil {
					t.Fatal(err)
				}
				engine.cacheDirectory = filepath.Join(engine.cacheDirectory, "missing")
				want = "无法创建站源导出文件，请检查缓存目录与剩余空间"
			}
			file, err := engine.exportModuleBundle(t.Context(), []string{"jsexample"})
			if err == nil || err.Error() != want || file != "" {
				t.Fatalf("存储错误 = %q %v，期望 %q", file, err, want)
			}
			for _, directory := range []string{engine.downloader.moduleRoot(), engine.cacheDirectory} {
				if strings.Contains(err.Error(), directory) {
					t.Fatalf("存储错误泄露本机路径：%v", err)
				}
			}
			assertNoModuleBundleExports(t, engine)
		})
	}
}

func TestExportModuleBundleAllows400Sources(t *testing.T) {
	engine := backupEngine(t)
	manifest, code := moduleBundleFixture(t)
	ids := make([]string, moduleBundleItems)
	for i := range ids {
		id := fmt.Sprintf("bundle-export-%03d", i)
		ids[i] = id
		raw := strings.ReplaceAll(manifest, "jsexample", id)
		if err := engine.downloader.writeModuleLocked(id, []byte(raw), []byte(code)); err != nil {
			t.Fatal(err)
		}
	}
	file, err := engine.exportModuleBundle(t.Context(), ids)
	if err != nil {
		t.Fatal(err)
	}
	archive, err := zip.OpenReader(file)
	if err != nil {
		t.Fatal(err)
	}
	defer archive.Close()
	if len(archive.File) != 2*moduleBundleItems {
		t.Fatalf("ZIP 文件数 = %d", len(archive.File))
	}
}

func TestExportModuleBundleSizeLimits(t *testing.T) {
	manifest, _ := moduleBundleFixture(t)
	for _, compressed := range []bool{false, true} {
		t.Run(fmt.Sprintf("compressed-%t", compressed), func(t *testing.T) {
			engine := backupEngine(t)
			code := bytes.Repeat([]byte("x"), moduleEntryBytes)
			count, want := 32, "导出的站源文件合计超过 128 MiB"
			if compressed {
				count, want = 24, "导出压缩包超过 64 MiB"
				random := rand.New(rand.NewSource(1))
				const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
				for i := range code {
					code[i] = alphabet[random.Intn(len(alphabet))]
				}
			}
			copy(code, "/*")
			copy(code[len(code)-2:], "*/")
			ids := make([]string, count)
			for i := range ids {
				id := fmt.Sprintf("bundle-size-%02d", i)
				ids[i] = id
				raw := strings.ReplaceAll(manifest, "jsexample", id)
				if err := engine.downloader.writeModuleLocked(id, []byte(raw), code); err != nil {
					t.Fatal(err)
				}
			}
			if !compressed {
				file, err := engine.exportModuleBundle(t.Context(), ids[:count-1])
				if err != nil {
					t.Fatal("未达到大小上限时导出失败", err)
				}
				if err := os.Remove(file); err != nil {
					t.Fatal(err)
				}
			}
			file, err := engine.exportModuleBundle(t.Context(), ids)
			if err == nil || err.Error() != want || file != "" {
				t.Fatalf("未正确限制产物大小：%q %v", file, err)
			}
			assertNoModuleBundleExports(t, engine)
		})
	}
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
