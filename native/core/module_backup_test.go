package core

import (
	"archive/zip"
	"encoding/json"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func backupEngine(t *testing.T) *nativeEngine {
	t.Helper()
	return &nativeEngine{downloader: &Downloader{cfg: Config{dataDir: t.TempDir()}}, cacheDirectory: t.TempDir()}
}

type backupReadProbe struct {
	fs.FS
	t *testing.T
}

func (files backupReadProbe) Open(name string) (fs.File, error) {
	if loadedModules.TryLock() {
		loadedModules.Unlock()
		files.t.Fatalf("读取 %s 时允许并发替换站源", name)
	}
	return files.FS.Open(name)
}

func TestBackupArchiveLocksOnlyWhileReadingInstalledFiles(t *testing.T) {
	engine := backupEngine(t)
	manifest, code := moduleBundleFixture(t)
	if err := engine.downloader.writeModuleLocked("jsexample", []byte(manifest), []byte(code)); err != nil {
		t.Fatal(err)
	}
	files := backupReadProbe{FS: os.DirFS(engine.downloader.moduleRoot()), t: t}
	err := visitBackupModules(t.Context(), files, []string{"jsexample"}, true, func(module bundledModule) error {
		if !loadedModules.TryLock() {
			t.Fatal("压缩站源时仍持有安装锁")
		}
		loadedModules.Unlock()
		if string(module.raw) != manifest || string(module.code) != code {
			t.Fatal("备份清单或脚本与本机不一致")
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
}

func TestBackupArchiveOfflineInstall(t *testing.T) {
	src, dst := backupEngine(t), backupEngine(t)
	manifest, code := moduleBundleFixture(t)
	const id = "backup-local"
	manifest = strings.ReplaceAll(manifest, "jsexample", id)
	if err := src.downloader.writeModuleLocked(id, []byte(manifest), []byte(code)); err != nil {
		t.Fatal(err)
	}
	extra := filepath.Join(src.downloader.moduleRoot(), id, "state.json")
	if err := os.WriteFile(extra, []byte("private"), 0o600); err != nil {
		t.Fatal(err)
	}
	const config = `{"schema":1,"app":"zhenguojian","modules":["backup-local"],"sourceSwitches":{"backup-local":false}}`
	file, err := src.exportBackupArchive(t.Context(), []byte(config))
	if err != nil {
		t.Fatal(err)
	}
	archive, err := zip.OpenReader(file)
	if err != nil {
		t.Fatal(err)
	}
	defer archive.Close()
	if len(archive.File) != 3 {
		t.Fatal("备份应只包含配置、清单和脚本")
	}
	body, items, err := dst.prepareBackupArchive(t.Context(), file)
	if err != nil || body != config || len(items) != 1 || items[0].ID != id || items[0].Token == "" {
		t.Fatalf("站源预览失败：%+v %v", items, err)
	}
	if _, err := os.Stat(dst.downloader.moduleRoot()); !os.IsNotExist(err) {
		t.Fatal("预览时不应安装站源")
	}
	t.Cleanup(func() { _, _ = dst.uninstallModule(id) })
	if _, err := dst.installModulePackage(items[0].Token, id); err != nil {
		t.Fatal(err)
	}
	installed, err := os.ReadFile(filepath.Join(dst.downloader.moduleRoot(), id, moduleEntry))
	if err != nil || string(installed) != code {
		t.Fatal("恢复后的脚本不一致", err)
	}
	_, items, err = dst.prepareBackupArchive(t.Context(), file)
	if err != nil || len(items) != 0 {
		t.Fatal("不应重复安装本机已有站源", err)
	}
}

func TestBackupArchiveKeepsConcurrentInstall(t *testing.T) {
	manifest, code := moduleBundleFixture(t)
	id := "backup-concurrent"
	raw := []byte(strings.ReplaceAll(manifest, "jsexample", id))
	engine := backupEngine(t)
	packed, err := zipModuleFiles(raw, []byte(code))
	if err != nil {
		t.Fatal(err)
	}
	item, err := engine.stageValidatedModule(packed, ModuleManifest{ID: id, Adult: new(bool)})
	if err != nil {
		t.Fatal(err)
	}
	if err := engine.downloader.writeModuleLocked(id, raw, []byte("local")); err != nil {
		t.Fatal(err)
	}
	if _, err := engine.installModulePackage(item.Token, id); err == nil {
		t.Fatal("覆盖了确认期间安装的站源")
	}
	local, err := os.ReadFile(filepath.Join(engine.downloader.moduleRoot(), id, moduleEntry))
	if err != nil || string(local) != "local" {
		t.Fatal("未保留已安装脚本", err)
	}
}

func TestBackupArchiveSkipsLegacyScripts(t *testing.T) {
	manifest, code := moduleBundleFixture(t)
	const legacy = `{"id":"legacy","name":"旧站源","runtime":"python"}`
	engine := backupEngine(t)
	if err := engine.downloader.writeModuleEntryLocked("legacy", "main.py", []byte(legacy), []byte("pass")); err != nil {
		t.Fatal(err)
	}
	modules, err := engine.modules()
	if err != nil || len(modules) != 1 || modules[0].Runtime != "python" || modules[0].Error == "" {
		t.Fatalf("未识别本机遗留站源：%+v %v", modules, err)
	}
	for _, mixed := range []bool{false, true} {
		files := map[string]string{
			backupConfigFile:               `{"schema":1,"app":"zhenguojian","modules":["legacy"],"profiles":[{"name":"用户"}]}`,
			"modules/legacy/manifest.json": legacy,
			"modules/legacy/main.py":       "pass",
		}
		want := 0
		if mixed {
			files[backupConfigFile] = strings.Replace(files[backupConfigFile], `["legacy"]`, `["legacy","jsexample"]`, 1)
			files["modules/jsexample/manifest.json"] = manifest
			files["modules/jsexample/main.js"] = code
			want = 1
		}
		body, items, err := backupEngine(t).prepareBackupArchive(t.Context(), testModulePackage(t, "", files))
		var config struct {
			Modules  []string
			Profiles []struct{ Name string }
		}
		if err != nil || json.Unmarshal([]byte(body), &config) != nil || len(config.Profiles) != 1 || config.Profiles[0].Name != "用户" ||
			len(config.Modules) != want || len(items) != want || mixed && (config.Modules[0] != "jsexample" || items[0].ID != "jsexample") {
			t.Fatalf("恢复结果异常：%s %+v %v", body, items, err)
		}
	}
}

func TestBackupArchiveRejectsBrokenLegacyScripts(t *testing.T) {
	for _, code := range []string{"", "a\x00b", strings.Repeat("x", 512<<10+1)} {
		file := testModulePackage(t, "", map[string]string{
			backupConfigFile:               `{"schema":1,"app":"zhenguojian","modules":["legacy"]}`,
			"modules/legacy/manifest.json": `{"id":"legacy","runtime":"python"}`,
			"modules/legacy/main.py":       code,
		})
		if _, _, err := backupEngine(t).prepareBackupArchive(t.Context(), file); err == nil {
			t.Fatal("接受了无效的旧站源脚本")
		}
	}
}

func TestBackupArchiveInvalidFiles(t *testing.T) {
	engine := backupEngine(t)
	manifest, code := moduleBundleFixture(t)
	const config = `{"schema":1,"app":"zhenguojian","modules":["jsexample","second"]}`
	for _, name := range []string{"../main.js", "modules/second/main.js", "modules/second/main.py", "modules/second/main.txt"} {
		file := testModulePackage(t, "", map[string]string{
			backupConfigFile:                  config,
			"modules/jsexample/manifest.json": manifest,
			"modules/jsexample/main.js":       code,
			"modules/second/manifest.json":    strings.ReplaceAll(manifest, "jsexample", "second"),
			name:                              "function (",
		})
		if _, _, err := engine.prepareBackupArchive(t.Context(), file); err == nil {
			t.Fatal("接受了非法备份文件", name)
		}
		staged, err := os.ReadDir(filepath.Join(engine.cacheDirectory, modulePackageFolder))
		if (err != nil && !os.IsNotExist(err)) || len(staged) != 0 {
			t.Fatalf("校验失败后仍有暂存文件：%v %v", staged, err)
		}
	}
}

func TestBackupArchiveRejectsInvalidManifestAndLinks(t *testing.T) {
	for _, ids := range []string{`["../bad"]`, `["same","same"]`, `[]`} {
		if _, err := backupModuleIDs([]byte(`{"schema":1,"app":"zhenguojian","modules":` + ids + `}`)); err == nil {
			t.Fatal("接受了无效站源列表", ids)
		}
	}
	engine := backupEngine(t)
	manifest, code := moduleBundleFixture(t)
	root := filepath.Join(engine.downloader.moduleRoot(), "jsexample")
	if err := os.MkdirAll(root, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, moduleManifest), []byte(manifest), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "other.js"), []byte(code), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("other.js", filepath.Join(root, moduleEntry)); err != nil {
		t.Skip(err)
	}
	const config = `{"schema":1,"app":"zhenguojian","modules":["jsexample"]}`
	if _, err := engine.exportBackupArchive(t.Context(), []byte(config)); err == nil {
		t.Fatal("不应通过符号链接读取站源文件")
	}
	if files, err := os.ReadDir(engine.cacheDirectory); err != nil || len(files) != 0 {
		t.Fatal("导出失败后仍有临时文件", files, err)
	}
}
