//go:build !ios

package core

import (
	"archive/zip"
	"bytes"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

func makePythonWheel(t *testing.T, name, version, tag, requires string, entries map[string]string) ([]byte, string, string) {
	t.Helper()
	dist := strings.ReplaceAll(name, "-", "_") + "-" + version
	var buffer bytes.Buffer
	archive := zip.NewWriter(&buffer)
	write := func(file, body string) {
		t.Helper()
		entry, err := archive.Create(file)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := io.WriteString(entry, body); err != nil {
			t.Fatal(err)
		}
	}
	write(dist+".dist-info/WHEEL", "Wheel-Version: 1.0\nRoot-Is-Purelib: true\nTag: "+tag+"\n\n")
	write(dist+".dist-info/METADATA", fmt.Sprintf("Metadata-Version: 2.1\nName: %s\nVersion: %s\nRequires-Python: >=3.8\n%s\n", name, version, requires))
	write(dist+".dist-info/RECORD", "")
	for file, body := range entries {
		write(file, body)
	}
	if err := archive.Close(); err != nil {
		t.Fatal(err)
	}
	raw := buffer.Bytes()
	return raw, dist + "-" + tag + ".whl", fmt.Sprintf("%x", sha256.Sum256(raw))
}

func TestPythonWheelValidation(t *testing.T) {
	raw, name, digest := makePythonWheel(t, "fixture-tools", "1.1", "py3-none-any", "Requires-Dist: other-wheel>=1.0\n", map[string]string{
		"fixture_tools/__init__.py": "raise RuntimeError('must not execute at install')\n",
		"fixture_tools/utils.py":    "result = 1\n",
		"fixture_tools/payload.txt": "package data",
	})
	wheel, err := inspectPythonWheel(raw, digest)
	if err != nil || wheel.verifyContents(t.Context()) != nil || !slices.Equal(wheel.info.Imports, []string{"fixture_tools"}) ||
		!wheel.imports["fixture_tools.utils"] || !slices.Equal(wheel.info.Requires, []string{"other-wheel>=1.0"}) {
		t.Fatalf("纯 Python wheel 未被正确识别：%+v / %v", wheel, err)
	}
	if id, version := pythonWheelFilename(name); id != "fixture-tools" || version != "1.1" {
		t.Fatalf("包名没有按 wheel 规范识别：%q %q", id, version)
	}
	if id, _ := pythonWheelFilename("sample-1.0-py2.py3-none-any.whl"); id != "sample" {
		t.Fatal("兼容 Python 3 的通用 wheel 标签被拒绝")
	}
	for _, tc := range []struct {
		label, tag, path string
		want             error
	}{
		{"平台专用 wheel", "cp315-cp315-macosx_12_0_arm64", "fixture.py", errPythonWheelTag},
		{"只支持未来版本", "py399-none-any", "fixture.py", errPythonWheelTag},
		{"原生对象", "py3-none-any", "fixture/addon.so", errPythonWheelTag},
		{"启动钩子", "py3-none-any", "setup.pth", errPythonWheelLayout},
		{"需要外部安装布局", "py3-none-any", "fixture_tools-1.1.data/scripts/example", errPythonWheelLayout},
		{"非规范路径", "py3-none-any", "fixture/../sample.py", errPythonWheelLayout},
	} {
		t.Run(tc.label, func(t *testing.T) {
			archive, _, sha := makePythonWheel(t, "fixture-tools", "1.1", tc.tag, "", map[string]string{tc.path: ""})
			if _, err := inspectPythonWheel(archive, sha); !errors.Is(err, tc.want) {
				t.Fatalf("不合格的包未被拒绝：%v", err)
			}
		})
	}
	file := filepath.Join(t.TempDir(), "dependency.wheel")
	record := pythonWheelRecord(raw, digest)
	record[len(record)-1] ^= 1
	if err := os.WriteFile(file, record, 0o600); err != nil {
		t.Fatal(err)
	}
	if _, _, err := readPythonWheelRecord(file, ""); !errors.Is(err, errPythonWheelIntegrity) {
		t.Fatalf("已装依赖损坏未被报告：%v", err)
	}
}

func TestPythonPyPIWheelSelection(t *testing.T) {
	raw, name, digest := makePythonWheel(t, "fixture-tools", "1.1", "py3-none-any", "", map[string]string{"fixture.py": "pass\n"})
	cdn := "https://files.pythonhosted.org/packages/aa/bb/" + name
	artifact := func(name, url string, yanked bool) map[string]any {
		return map[string]any{"filename": name, "url": url, "yanked": yanked, "packagetype": "bdist_wheel",
			"size": len(raw), "digests": map[string]string{"sha256": digest}}
	}
	release, err := json.Marshal(map[string]any{
		"info": map[string]string{"name": "fixture-tools", "version": "1.1"},
		"urls": []any{
			artifact(name, "https://example.invalid/packages/"+name, false),
			artifact(name, cdn, true),
			artifact("fixture_tools-1.1-cp315-cp315-macosx_12_0_arm64.whl", cdn, false),
			artifact(name, cdn, false),
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	var requests []string
	d := &Downloader{client: &http.Client{Transport: roundTripFunc(func(request *http.Request) (*http.Response, error) {
		address := request.URL.String()
		requests = append(requests, address)
		var body []byte
		switch address {
		case "https://pypi.org/pypi/fixture-tools/1.1/json":
			body = release
		case cdn:
			body = raw
		default:
			return nil, errors.New("unexpected request")
		}
		return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(bytes.NewReader(body)), ContentLength: int64(len(body))}, nil
	})}}
	got, filename, sha, err := d.downloadPythonWheel(t.Context(), "Fixture_Tools", "1.1")
	if err != nil || !bytes.Equal(got, raw) || filename != name || sha != digest || len(requests) != 2 || requests[1] != cdn {
		t.Fatalf("未使用指定版本的已校验纯 wheel：%s %s %v %+v", filename, sha, err, requests)
	}
	if _, _, _, err := d.downloadPythonWheel(t.Context(), "fixture-tools", "latest"); err == nil || len(requests) != 2 {
		t.Fatal("无明确版本的请求不应进入下载")
	}
}

func prepareTestPythonDependency(t *testing.T, engine *nativeEngine, raw []byte, filename, digest string) pythonDependencyPreview {
	t.Helper()
	file := filepath.Join(t.TempDir(), filename)
	if err := os.WriteFile(file, raw, 0600); err != nil {
		t.Fatal(err)
	}
	result, err := engine.managePythonDependencies(t.Context(), nativeInput{Command: "prepare", File: file, Filename: filename, SHA256: digest})
	if err != nil {
		t.Fatal(err)
	}
	return result.(pythonDependencyPreview)
}

func installTestPythonDependency(t *testing.T, engine *nativeEngine, preview pythonDependencyPreview) {
	t.Helper()
	if _, err := engine.managePythonDependencies(t.Context(), nativeInput{Command: "install", Token: preview.Token, SHA256: preview.SHA256}); err != nil {
		t.Fatal(err)
	}
}

func installedDependencyTestSource(t *testing.T, engine *nativeEngine, name, imports, result string) (nativeModuleInfo, *jsProvider) {
	t.Helper()
	script := imports + "\n" + `class Spider:
    def homeContent(self, flag):
        return {'class': [{'type_id': 'result', 'type_name': ` + result + `}]}
    def categoryContent(self, tid, pg, flag, extend): return {'list': []}
    def detailContent(self, ids): return {'list': []}
    def playerContent(self, flag, token, vip): return {}
`
	staged, err := engine.stagePythonScript(t.Context(), []byte(script), name, nil)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := engine.installModule(staged.Token); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _, _ = engine.uninstallModule(staged.ID) })
	provider, ok := engine.downloader.provider(staged.ID)
	if !ok {
		t.Fatal("已安装站源未注册")
	}
	return staged, provider.(*jsProvider)
}

func requireDependencyCategory(t *testing.T, p *jsProvider, want string) {
	t.Helper()
	rows, err := p.Categories(t.Context(), false)
	if err != nil || len(rows) != 1 || rows[0].Name != want {
		t.Fatalf("站源未能使用共享依赖：%+v, %v，预期 %q", rows, err, want)
	}
}

func TestPythonDependenciesSharedWASI(t *testing.T) {
	engine := pythonTestEngine(t)
	d := engine.downloader
	d.python.lowMemory.Store(true)
	sourceA, a := installedDependencyTestSource(t, engine, "Shared dependency source A", "from sample_numbers import label", "label")
	sourceB, b := installedDependencyTestSource(t, engine, "Shared dependency source B", "from sample_words.tool import decorated", "decorated")
	for _, pair := range []struct {
		info nativeModuleInfo
		name string
		p    *jsProvider
	}{{sourceA, "sample_numbers", a}, {sourceB, "sample_words.tool", b}} {
		if !slices.Contains(pair.info.PythonCheck.Imports, pythonRequirementStatus{pythonImport: pythonImport{Name: pair.name}, Status: pythonImportMissing}) {
			t.Fatalf("装依赖前应报告缺失：%+v", pair.info.PythonCheck)
		}
		_, err := pair.p.Categories(t.Context(), false)
		if got := pythonErrorDiagnostic(err); got == nil || got.Code != pythonMissingDependency {
			t.Fatalf("装依赖前运行失败未分类：%v", err)
		}
	}

	wheelWithData := func(version, text string) pythonDependencyPreview {
		raw, filename, digest := makePythonWheel(t, "sample-numbers", version, "py3-none-any", "", map[string]string{
			"sample_numbers/__init__.py": `from pathlib import Path
resource = Path(__file__).with_name('data.txt')
label = resource.read_text()
try:
    resource.write_text('should not be writable')
except OSError:
    pass
else:
    raise AssertionError('dependency filesystem is not read-only')
`,
			"sample_numbers/data.txt": text,
		})
		return prepareTestPythonDependency(t, engine, raw, filename, digest)
	}
	first := wheelWithData("1.0", "one")
	raw, filename, digest := makePythonWheel(t, "sample-words", "1.0", "py3-none-any", "Requires-Dist: sample-numbers>=1.0\n", map[string]string{
		"sample_words/__init__.py": "",
		"sample_words/tool.py":     "from sample_numbers import label\ndecorated = label + ' word'\n",
	})
	second := prepareTestPythonDependency(t, engine, raw, filename, digest)
	if _, items, err := d.readPythonDependencies(t.Context(), nil, ""); err != nil || len(items) != 0 {
		t.Fatalf("预览不应安装依赖：%+v %v", items, err)
	}
	if _, err := engine.managePythonDependencies(t.Context(), nativeInput{Command: "install", Token: first.Token, SHA256: second.SHA256}); !errors.Is(err, errPythonWheelIntegrity) {
		t.Fatalf("确认时必须核对同一份 wheel：%v", err)
	}
	installTestPythonDependency(t, engine, second)
	installTestPythonDependency(t, engine, first)
	checks, err := engine.checkPythonCompatibility(t.Context())
	if err != nil || len(checks) != 2 {
		t.Fatalf("无法检查已装站源：%+v %v", checks, err)
	}
	for _, check := range checks {
		if check.LastIssue != nil || len(check.Compatibility.Imports) != 1 || check.Compatibility.Imports[0].Status != pythonImportShared {
			t.Fatalf("预检未更新共享依赖状态或仍显示旧错误：%+v", check)
		}
	}
	requireDependencyCategory(t, a, "one")
	requireDependencyCategory(t, b, "one word")

	for _, module := range []string{"sample_numbers.py", "json.py", "requests.py"} {
		conflict, filename, sha := makePythonWheel(t, "sample-conflict", "1.0", "py3-none-any", "", map[string]string{module: "pass\n"})
		if _, err := engine.stagePythonDependency(t.Context(), conflict, filename, sha, "local"); err == nil || !strings.Contains(err.Error(), "导入名 ") {
			t.Fatalf("未拒绝覆盖现有导入：%s %v", module, err)
		}
	}
	upgrade := wheelWithData("2.0", "two")
	if upgrade.Previous != "1.0" {
		t.Fatalf("替换未返回当前共享版本：%+v", upgrade)
	}
	installTestPythonDependency(t, engine, upgrade)
	requireDependencyCategory(t, b, "two word")
	requireDependencyCategory(t, a, "two")

	if _, err := engine.managePythonDependencies(t.Context(), nativeInput{Command: "remove", PackageName: "sample-numbers"}); err != nil {
		t.Fatal(err)
	}
	if _, err := a.Categories(t.Context(), false); pythonErrorDiagnostic(err) == nil || pythonErrorDiagnostic(err).Dependency != "sample_numbers" {
		t.Fatalf("删除后仍使用了旧会话的依赖：%v", err)
	}
	if _, err := b.Categories(t.Context(), false); pythonErrorDiagnostic(err) == nil || pythonErrorDiagnostic(err).Dependency != "sample_numbers" {
		t.Fatalf("传递依赖缺失未被正确报告：%v", err)
	}
	if _, err := engine.managePythonRuntime(t.Context(), "remove"); err != nil {
		t.Fatal(err)
	}
	if _, items, err := d.readPythonDependencies(t.Context(), nil, ""); err != nil || len(items) != 1 || items[0].ID != "sample-words" {
		t.Fatalf("删除运行环境不应清除共享依赖：%+v %v", items, err)
	}
}

func TestPythonThirdPartyWheelFixtures(t *testing.T) {
	directory := os.Getenv("GUO_PYTHON_TEST_WHEEL_DIR")
	if directory == "" {
		t.Skip("GUO_PYTHON_TEST_WHEEL_DIR 未指定")
	}
	engine := pythonTestEngine(t)
	engine.downloader.python.lowMemory.Store(true)
	for _, fixture := range []struct{ file, digest string }{
		{"idna-3.10-py3-none-any.whl", "946d195a0d259cbba61165e88e65941f16e9b36ea6ddb97f00452bae8b1287d3"},
		{"mdurl-0.1.2-py3-none-any.whl", "84008a41e51615a49fc9966191ff91509e3c40b939176e643fd50a5c2196b8f8"},
		{"markdown_it_py-3.0.0-py3-none-any.whl", "355216845c60bd96232cd8d8c40e8f9765cc86f46880e43a8fd22dc1a1a8cab1"},
	} {
		raw, err := os.ReadFile(filepath.Join(directory, fixture.file))
		if err != nil {
			t.Fatal(err)
		}
		preview := prepareTestPythonDependency(t, engine, raw, fixture.file, fixture.digest)
		installTestPythonDependency(t, engine, preview)
	}
	_, a := installedDependencyTestSource(t, engine, "IDNA example", "import idna", `idna.encode("bücher.example").decode()`)
	_, b := installedDependencyTestSource(t, engine, "Markdown example", "from markdown_it import MarkdownIt", `MarkdownIt().render("**works**").strip()`)
	requireDependencyCategory(t, a, "xn--bcher-kva.example")
	requireDependencyCategory(t, b, "<p><strong>works</strong></p>")
}
