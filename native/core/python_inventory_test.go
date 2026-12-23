//go:build !ios

package core

import (
	"os"
	"testing"
)

func TestPythonInventoryInvalidation(t *testing.T) {
	e := pythonTestEngine(t)
	d, ctx := e.downloader, t.Context()
	check := func(want pythonImportStatus) {
		t.Helper()
		inventory := d.pythonImportInventory(ctx)
		if inventory["json"] != pythonImportProvided || inventory["sample"] != want {
			t.Fatalf("json=%s, sample=%s, want=%s", inventory["json"], inventory["sample"], want)
		}
	}
	check("")
	files := d.python.inventory.files
	check("")
	if len(files) == 0 || &files[0] != &d.python.inventory.files[0] {
		t.Fatal("重复预检未命中清单缓存")
	}
	raw, name, digest := makePythonWheel(t, "sample", "1.0", "py3-none-any", "", map[string]string{"sample.py": "value = 1"})
	installTestPythonDependency(t, e, prepareTestPythonDependency(t, e, raw, name, digest))
	check(pythonImportShared)
	if d.python.inventory.revision != 1 {
		t.Fatal("安装未更新依赖版本")
	}
	path := d.pythonDependencyPath("sample")
	before, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	record := pythonWheelRecord(raw, digest)
	record[len(record)-1] ^= 1
	if err := os.WriteFile(path+".tmp", record, 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(path+".tmp", before.ModTime(), before.ModTime()); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(path+".tmp", path); err != nil {
		t.Fatal(err)
	}
	check("")
	if d.python.inventory.imports != nil {
		t.Fatal("损坏的依赖清单被缓存")
	}
	if err := os.WriteFile(path, pythonWheelRecord(raw, digest), 0600); err != nil {
		t.Fatal(err)
	}
	check(pythonImportShared)
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	check("")
	d.python.releaseMemory()
	if d.python.inventory.imports != nil {
		t.Fatal("内存压力后保留了清单缓存")
	}
	check("")
	if err := os.Truncate(d.pythonPath(), 0); err != nil {
		t.Fatal(err)
	}
	if d.pythonImportInventory(ctx) != nil {
		t.Fatal("运行包失效后仍复用清单")
	}
}
