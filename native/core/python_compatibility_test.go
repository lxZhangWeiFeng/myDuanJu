//go:build !ios

package core

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

func TestPythonRequirementsFast(t *testing.T) {
	script := []byte(`# import comment_only
message = "import string_only"
import json, urllib.parse as parser
from base.spider import Spider as Base
import lxml
try: import lxml; import safe_fallback
except ImportError: pass
if False:
    from late.path import symbol

def later(package):
    import deferred
    return __import__(package)

helper = importlib.import_module("lazy.module")
` + minimalPythonSpider)
	preview, err := inspectPython(script)
	if err != nil {
		t.Fatal(err)
	}
	want := []pythonImport{
		{Name: "base.spider"},
		{Name: "deferred", Conditional: true},
		{Name: "json"},
		{Name: "late.path", Conditional: true},
		{Name: "lazy.module", Conditional: true},
		{Name: "lxml"},
		{Name: "safe_fallback", Conditional: true},
		{Name: "urllib.parse"},
	}
	got := preview.Requirements
	if !validPythonRequirements(got) || !got.Dynamic || got.Incomplete || !slices.Equal(got.Imports, want) {
		t.Fatalf("导入声明不符：%+v", got)
	}
	rescanned, err := scanPythonRequirements(t.Context(), script)
	if err != nil || !slices.Equal(rescanned.Imports, want) {
		t.Fatalf("批量检查对同一脚本识别不一致：%+v, %v", rescanned, err)
	}
	var oversized strings.Builder
	for i := 0; i <= pythonImportCount; i++ {
		fmt.Fprintf(&oversized, "import dep_%03d\n", i)
	}
	bounded, err := scanPythonRequirements(t.Context(), []byte(oversized.String()))
	if err != nil || !bounded.Incomplete || len(bounded.Imports) != pythonImportCount {
		t.Fatalf("扫描结果未限制或未报告截断：%+v, %v", bounded, err)
	}
}

func TestPythonCompatibilityLegacyModulesWithoutRuntime(t *testing.T) {
	d := &Downloader{cfg: Config{dataDir: t.TempDir()}}
	engine := &nativeEngine{downloader: d}
	stage := func(name, script string) string {
		t.Helper()
		code := []byte(script)
		manifest := pythonManifest(name, code, false)
		raw, err := json.Marshal(manifest)
		if err != nil {
			t.Fatal(err)
		}
		if err := d.writeModuleEntryLocked(manifest.ID, pythonEntry, raw, code); err != nil {
			t.Fatal(err)
		}
		return manifest.ID
	}
	id := stage("Legacy compatibility", "import json\nfrom .package import module\nraise RuntimeError('must not run')\n"+minimalPythonSpider)
	changed := stage("Changed script", minimalPythonSpider)
	if err := os.WriteFile(filepath.Join(d.moduleRoot(), changed, pythonEntry), []byte("import surprise"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := d.writeModuleLocked("js-for-compatibility", []byte(`{"id":"js-for-compatibility","name":"JS","runtime":"js","api":1,"adult":false}`), []byte("not valid JS")); err != nil {
		t.Fatal(err)
	}
	items, err := engine.checkPythonCompatibility(t.Context())
	if err != nil || len(items) != 2 || d.python.gate != nil {
		t.Fatalf("批量检查不应编译或执行站源：%+v %v", items, err)
	}
	for _, item := range items {
		switch item.ID {
		case id:
			if item.Error != "" || item.Compatibility == nil || item.Compatibility.InventoryReady ||
				!slices.Equal(item.Compatibility.Imports, []pythonRequirementStatus{
					{pythonImport: pythonImport{Name: ".package"}, Status: pythonImportRelative},
					{pythonImport: pythonImport{Name: "json"}, Status: pythonImportUnchecked},
				}) {
				t.Fatalf("离线检查旧脚本的结果不符：%+v", item)
			}
		case changed:
			if item.Error != errPythonScript.Error() || item.Compatibility != nil {
				t.Fatalf("脚本校验失败仍生成兼容性报告：%+v", item)
			}
		default:
			t.Fatalf("JS 站源不应出现在 Python 兼容性报告中：%+v", item)
		}
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if _, err := engine.checkPythonCompatibility(ctx); !errors.Is(err, context.Canceled) {
		t.Fatalf("批量扫描未响应取消：%v", err)
	}
}

func TestPythonCompatibilityWithVerifiedWASI(t *testing.T) {
	engine := pythonTestEngine(t)
	d := engine.downloader
	d.python.lowMemory.Store(true)
	const spider = `import sys
from base.spider import Spider as Base
try:
    import lxml
except ImportError:
    lxml = None
class Spider(Base):
    def homeContent(self, flag):
        return {'class': [{'type_id': mod, 'type_name': mod} for mod in sys.builtin_module_names]}
    def categoryContent(self, tid, pg, flag, extend): return {'list': []}
    def detailContent(self, ids): return {'list': []}
    def playerContent(self, flag, token, vip): return {}
    def searchContent(self, key, quick, page):
        if key == 'interface':
            from requests import adapters
        elif key == 'extension':
            raise ImportError('dynamic loading not supported', name='sample_native')
        else:
            __import__(key)
        return {'list': []}
`
	prepare := func(name, script string) nativeModuleInfo {
		t.Helper()
		item, err := engine.stagePythonScript(t.Context(), []byte(script), name, nil)
		if err != nil || item.Token == "" || item.PythonCheck == nil || !item.PythonCheck.InventoryReady {
			t.Fatalf("未返回基于已验证 WASI 包的预检：%+v %v", item, err)
		}
		return item
	}
	has := func(info nativeModuleInfo, name string, status pythonImportStatus, conditional bool) bool {
		return slices.Contains(info.PythonCheck.Imports, pythonRequirementStatus{
			pythonImport: pythonImport{Name: name, Conditional: conditional}, Status: status,
		})
	}
	blocked := prepare("Required lxml", "from lxml import etree\n"+spider)
	if !has(blocked, "lxml", pythonImportMissing, false) || d.python.gate != nil {
		t.Fatalf("顶层 lxml 缺失未被发现或预检启动了解释器：%+v", blocked.PythonCheck)
	}
	fallbackScript := "from urllib.parse import (quote, unquote)\nfrom .helpers import value\n" + spider + `match None:
    case _:
        pass
`
	if _, err := inspectPython([]byte(fallbackScript)); !errors.Is(err, errPythonInspect) {
		t.Fatalf("样本没有走 WASI AST 回退：%v", err)
	}
	fallback := prepare("Syntax fallback", fallbackScript)
	if !has(fallback, ".helpers", pythonImportRelative, false) || !has(fallback, "urllib.parse", pythonImportProvided, false) ||
		!has(fallback, "lxml", pythonImportMissing, true) || !fallback.PythonCheck.Dynamic {
		t.Fatalf("WASI AST 路径未声明相对、可选或动态导入：%+v", fallback.PythonCheck)
	}
	optional := prepare("Optional lxml", spider)
	if !has(optional, "lxml", pythonImportMissing, true) || !has(optional, "base.spider", pythonImportBridge, false) || !optional.PythonCheck.Dynamic {
		t.Fatalf("可选导入与内置桥接的识别不符：%+v", optional.PythonCheck)
	}
	if _, err := engine.installModule(optional.Token); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _, _ = engine.uninstallModule(optional.ID) })
	installed, err := readModuleManifest(filepath.Join(d.moduleRoot(), optional.ID))
	if err != nil || !validPythonRequirements(installed.manifest.PythonRequires) || !installed.manifest.PythonRequires.Dynamic {
		t.Fatalf("依赖声明未保存到清单：%v", err)
	}
	provider, ok := d.provider(optional.ID)
	if !ok {
		t.Fatal("安装的站源不可用")
	}
	p := provider.(*jsProvider)
	categories, err := p.Categories(t.Context(), false)
	if err != nil || len(categories) == 0 {
		t.Fatalf("缺少可选 lxml 不应阻止站源打开：%+v %v", categories, err)
	}
	inventory := d.pythonImportInventory(t.Context())
	for _, category := range categories {
		if inventory[category.ID] == "" {
			t.Errorf("预检清单遗漏当前 WASI 内建模块：%s", category.ID)
		}
	}
	session := d.python.session
	checkFailure := func(ctx context.Context, keyword, code, name string) {
		t.Helper()
		var result any
		failure := p.callSpider(ctx, "search", &result, []any{1, keyword})
		diagnostic := pythonErrorDiagnostic(failure)
		if diagnostic == nil || diagnostic.Code != code || diagnostic.Dependency != name || d.python.session != session {
			t.Fatalf("运行错误分类不符或销毁了健康会话：%v (%+v)", failure, diagnostic)
		}
	}
	private := context.WithValue(t.Context(), nativeIncognitoKey{}, "all")
	checkFailure(private, "lxml", pythonMissingDependency, "lxml")
	if p.module.pythonIssue.Load() != nil {
		t.Fatal("无痕运行异常不应进入批量报告")
	}
	checkFailure(t.Context(), "interface", pythonImportFailed, "requests")
	checkFailure(t.Context(), "extension", pythonNativeExtension, "sample_native")
	checkFailure(t.Context(), "lxml", pythonMissingDependency, "lxml")
	checks, err := engine.checkPythonCompatibility(t.Context())
	if err != nil || len(checks) != 1 || checks[0].LastIssue == nil || checks[0].LastIssue.Dependency != "lxml" || d.python.session != session {
		t.Fatalf("批量检查未纳入运行诊断或打断了当前会话：%+v %v", checks, err)
	}
	privateChecks, err := engine.checkPythonCompatibility(private)
	if err != nil || len(privateChecks) != 1 || privateChecks[0].LastIssue != nil {
		t.Fatalf("无痕检查不应显示运行记录：%+v %v", privateChecks, err)
	}
	if _, err := engine.stagePythonScript(t.Context(), []byte(minimalPythonSpider+"x ="), "Invalid syntax", nil); pythonErrorDiagnostic(err) == nil || pythonErrorDiagnostic(err).Code != pythonInvalidSyntax {
		t.Fatalf("语法回退未返回语法错误分类：%v", err)
	}
	if _, err := engine.installModule(blocked.Token); err != nil {
		t.Fatalf("预检警告不应阻止确认安装：%v", err)
	}
	t.Cleanup(func() { _, _ = engine.uninstallModule(blocked.ID) })
	nativeState.Lock()
	previous := nativeState.engine
	nativeState.engine = engine
	nativeState.Unlock()
	t.Cleanup(func() {
		nativeState.Lock()
		nativeState.engine = previous
		nativeState.Unlock()
	})

	type nativeResponse struct {
		OK         bool   `json:"ok"`
		Code       string `json:"code"`
		Dependency string `json:"pythonDependency"`
		Error      string `json:"error"`
		Data       struct {
			Items []nativePythonSourceCheck `json:"items"`
		} `json:"data"`
	}
	request := func(action, source string) nativeResponse {
		t.Helper()
		var response nativeResponse
		raw := NativeRequest(fmt.Sprintf(`{"action":%q,"source":%q}`, action, source))
		if err := json.Unmarshal([]byte(raw), &response); err != nil {
			t.Fatalf("桥接返回格式无效：%s (%v)", raw, err)
		}
		return response
	}
	for range 2 {
		if got := request("categories", blocked.ID); got.OK || got.Code != pythonMissingDependency || got.Dependency != "lxml" || !strings.Contains(got.Error, "ModuleNotFoundError") {
			t.Fatalf("首次打开和重试都应返回明确的依赖错误：%+v", got)
		}
	}
	if got := request("checkPythonCompatibility", ""); !got.OK || len(got.Data.Items) != 2 || !slices.ContainsFunc(got.Data.Items, func(item nativePythonSourceCheck) bool {
		return item.ID == blocked.ID && item.LastIssue != nil && item.LastIssue.Dependency == "lxml"
	}) {
		t.Fatalf("桥接未返回已安装站源的预检和运行异常：%+v", got)
	}
	if _, err := engine.managePythonRuntime(t.Context(), "remove"); err != nil {
		t.Fatal(err)
	}
	if got := request("categories", blocked.ID); got.OK || got.Code != pythonRuntimeMissing {
		t.Fatalf("缺少运行环境与缺少依赖应分别提示：%+v", got)
	}
}
