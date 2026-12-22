//go:build !ios

package core

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

const minimalPythonSpider = `class Spider:
    def homeContent(self): pass
    def categoryContent(self): pass
    def detailContent(self): pass
    def playerContent(self): pass
`

func TestPythonInspectStructure(t *testing.T) {
	for _, tc := range []struct {
		name, code string
		want       pythonPreview
	}{
		{"fixture", testPythonSpider, pythonPreview{"离线测试", true}},
		{"minimal", minimalPythonSpider, pythonPreview{}},
		{"comments and blocks", `# class Spider(Fake):
s = "class Spider: # fake"
text = '''
class Spider:
    def searchContent(self): return True
'''
if True:
    class Spider: pass
@register('test')
class Spider(
    Base, # )
    metaclass=Meta,
):
    @staticmethod
    def homeContent(
        value = (1, 2),
    ) -> dict[str, list]: return {}
    def categoryContent(self): ...
    def detailContent(self): pass
    def playerContent(self): pass
    class Nested:
        def getName(self): return 'fake'
    def getName(self):
        def inner(): return 'fake'
        if True: return 'fake'
        return "real#" \
               'name'
    async def searchContent(self): return response
class Spider: pass
`, pythonPreview{"real#name", false}},
		{"last method wins", testPythonSpider + `    def getName(self): return 'first'; return 'second'; return self.name
    def searchContent(self): pass
`, pythonPreview{"second", false}},
		{"tabs and BOM", "\ufeff" + strings.ReplaceAll(strings.ReplaceAll(testPythonSpider, "    ", "\t"), "\n", "\r\n"), pythonPreview{"离线测试", true}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			got, err := inspectPython([]byte(tc.code))
			if err != nil || got != tc.want {
				t.Fatalf("got %+v, %v, want %+v", got, err, tc.want)
			}
		})
	}
}

func TestPythonInspectMissing(t *testing.T) {
	for _, method := range []string{"homeContent", "categoryContent", "detailContent", "playerContent"} {
		for _, replacement := range []string{"async def " + method, "def fake", "def outer(self):\n        def " + method, "# def " + method} {
			script := strings.Replace(minimalPythonSpider, "def "+method, replacement, 1)
			if _, err := inspectPython([]byte(script)); err == nil || !strings.Contains(err.Error(), "缺少 Spider."+method) {
				t.Errorf("%s: %v", script, err)
			}
		}
	}
	for _, script := range []string{"", `# class Spider:`, `x='class Spider:'`, `"""class Spider:
    def homeContent(self): pass
"""`, "if True:\n    class Spider: pass", `class SpiderX: pass`, `class Outer:
    class Spider: pass`} {
		if _, err := inspectPython([]byte(script)); err == nil || !strings.Contains(err.Error(), "未找到 Spider") {
			t.Errorf("%s: %v", script, err)
		}
	}
}

func TestPythonInspectName(t *testing.T) {
	for expr, want := range map[string]string{
		`"\777"`: "\u01ff", `"\400"`: "\u0100", `"\377"`: "\u00ff",
		`'单引号'`: "单引号", `"双引号"`: "双引号", `'''三'引号'''`: "三'引号", `"""三"引号"""`: `三"引号`,
		`'''a
#b'''`: "a\n#b", `('前' # text
                "后" u'!')`: "前后!", `r"raw\n"`: `raw\n`, `R'\''`: `\'`, `"a\"b\\c\t"`: "a\"b\\c\t",
		`'\x41\101\u679c\U0001f34e\z'`: "AA果🍎\\z", `("a\
b")`: "ab", `b'byte'`: "", `f"{self.name}"`: "", `self.name`: "", `'a' + 'b'`: "", `('a',)`: "", `None`: "",
	} {
		got, err := inspectPython([]byte(minimalPythonSpider + "    def getName(self): return " + expr))
		if err != nil || got.Name != want {
			t.Errorf("%s: %q, %v, want %q", expr, got.Name, err, want)
		}
	}
}

func TestPythonInspectSearch(t *testing.T) {
	for want, bodies := range map[bool][]string{
		false: {`pass`, `return`, `...`, `"""docs"""`, `1; None; 'x'; pass`, `return None`, `return False`, `return True`, `return ...`, `return 0`, `return (0xAB)`, `return .1e+3`, `return 42j`, `return b'x'`, `return 'a' "b"`, `return {}`, `return (({}))`, `return {"list": []}`, `"doc"; return {'page': 1, 'list': ( [ ] ), 'total': 42}`, `return {('li' 'st'): [], **other}`, `return {"l\x69st": [], "list": [1]}`, `return {"list": [ # test
        ]}`},
		true: {`pass; pass`, `pass; return {}`, `x = 0; return None`, `if key: return None`, `return self.fetch(key)`, `return []`, `return ()`, `return -1`, `return f''`, `return {'page': 1}`, `return {'list': None}`, `return {'list': [1]}`, `return {'list': get_list()}`, `return {'list': [x for x in items]}`, `return {'list': [] for x in items}`, `return {**kwargs}`, `return {b'list': []}`, `return {key: []}`, `return {'list': [1], 'list': []}`, `return {} or {}`, `return {},`, `return {'list': []} if key else {}`, `return {'list': {}}`, `raise NotImplementedError()`, `return (None,)`, `return {'list': [], 'page': 1}, 2`},
	} {
		for _, body := range bodies {
			script := minimalPythonSpider + "    def searchContent(self, key):\n        " + body
			got, err := inspectPython([]byte(script))
			if err != nil || got.Search != want {
				t.Errorf("%s: %+v, %v, want %v", body, got, err, want)
			}
		}
	}
}

func TestPythonInspectSyntax(t *testing.T) {
	for _, invalid := range []string{"'open", `x = """`, "x = ([)]", "x = {", "x = ]", `x = '\xGG'`, `def test(self)`, `def foo():`, "if x:\npass", "   pass", `class : pass`} {
		_, err := inspectPython([]byte(minimalPythonSpider + invalid))
		if err == nil || !strings.Contains(err.Error(), "SyntaxError") {
			t.Errorf("%s: %v", invalid, err)
		}
	}
	for _, uncertain := range []string{`    def getName(self): return '\N{SNOWMAN}'`, `    def getName(self): return (name := 'value')`, `    def searchContent(self): return lambda: {}`, `    def getName(self): return f"{name["a"]}"`, `    def typed[T](self): pass`, `    x =`, `    def searchContent(self): return {'list':}`, `    def getName(self): return ???`, `    def method(,self): pass`, `    def method(self): return broken code`, `    def method(self, a=): pass`, `    def method(self, 42): pass`, `    def getName(self): return 'a' b'b'`, "\tdef method(self): pass"} {
		if _, err := inspectPython([]byte(minimalPythonSpider + uncertain)); !errors.Is(err, errPythonInspect) {
			t.Errorf("%s: %v", uncertain, err)
		}
	}
}

func TestPythonInspectStatementBoundaries(t *testing.T) {
	for _, invalid := range []string{
		`return {'list':}`, `return {'list':, 'page': 1}`, `return (1:)`, `x = 1:; pass`,
		`x = 1 2`, `x = a 1`, `return (1 2)`, `x = f() 'bad'`, `return (1) {}`, `return 1.0.2`, `x = 0123`,
		`if a == == b: pass`, `x = 1 + * 2`, `x = 1 ! 2`, `x = (1 //)`, `x = 2 **`, `x = 1 <<=`, `if a >=: pass`,
		`else: pass`, `elif x: pass`, `except: pass`, `finally: pass`, `try: pass`, `for x in: pass`, `for in items: pass`, `for x: pass`,
		"if a: pass\n        x = 1\n        else: pass", "if a:\n            if b: pass\n        elif: pass",
		`return f"{x + * 1}"`, `return f"{a 1}"`, `return {1:2, 3}`, `x = a[1:2:3:4]`,
		`x = 1 + not 2`, `x = a == not b`, `f(**kwargs, x)`, `return {**row for row in rows}`, `from a import b.c`,
		`class X(x for x in xs): pass`, `x = [x for x in lambda: a]`, `x = {**a if b else c}`, `x = {**not a}`,
		`with a as a,: pass`, `x = f"{lambda: a:02}"`, `x = f"\{"`, `x = rf"\}"`,
		"bareExcept = 1\n        finally: pass", "if ok: pass\n        else: pass\n        elif more: pass",
	} {
		script := strings.Replace(minimalPythonSpider, "homeContent(self): pass", "homeContent(self):\n        "+invalid, 1)
		_, err := inspectPython([]byte(script))
		if !errors.Is(err, errPythonInspect) && (err == nil || !strings.Contains(err.Error(), "SyntaxError")) {
			t.Errorf("错误语句未回退：%s，结果为 %v", invalid, err)
		}
	}
	for _, op := range strings.Fields("== != <= >= ** // << >> += -= *= /= %= &= |= ^= @= **= //= <<= >>=") {
		lex := pythonLexer{rest: "a " + op + " -1"}
		_, line, err := lex.next()
		if err != nil || len(line) != 4 || line[1].text != op || !line.plausible() || !line.simple() {
			t.Errorf("运算符识别失败：%s，%v %v", op, line, err)
		}
		if _, err := inspectPython([]byte(minimalPythonSpider + "a " + op)); !errors.Is(err, errPythonInspect) {
			t.Errorf("未识别行尾运算符：%s，%v", op, err)
		}
	}
	script := "from base.spider import *\n" + minimalPythonSpider + `    def helper(self, a, **kwargs):
        if a != 0:
            for x in a[1:]:
                if x: pass
                else: pass
            else: pass
        elif a is not None: return a[:, 1]
        else: return a[::-1]
        try: return self.fetch("a" 'b', **kwargs)[0]
        except ValueError as err: raise err
        else: pass
        finally: pass
`
	if _, err := inspectPython([]byte(script)); err != nil {
		t.Fatalf("合法的代码块和切片应使用静态检查：%v", err)
	}
}

func TestPythonInspectAgainstCPython(t *testing.T) {
	engine := pythonTestEngine(t)
	d := engine.downloader
	for _, extra := range []string{
		`    def getName(self): return "\777"`,
		`    def getName(self): return ("\u679c" '🍎')
    def searchContent(self): "doc"; return {"li" "st": ([]), "p": 1}`,
		`    def getName(self): return self.name
    def searchContent(self): return {'list': [] for k in items}`,
		`    def getName(self): return "alpha"; return 1
    def searchContent(self): pass; return None`,
	} {
		script := []byte(minimalPythonSpider + extra)
		got, err := inspectPython(script)
		if err != nil {
			t.Fatal(err)
		}
		var want pythonPreview
		if err := d.callPython(t.Context(), nil, script, "inspect", nil, &want); err != nil {
			t.Fatal(err)
		}
		if got != want {
			t.Errorf("%s: got %+v, CPython %+v", extra, got, want)
		}
	}
	program := d.python.program
	if program == nil || d.python.session != nil || d.python.idle == nil {
		t.Fatal("预览应回收临时会话，保留编译缓存并进入空闲计时")
	}
	for _, extra := range []string{`    def getName(self): return (x := 'dynamic')`, `    def searchContent(self): return lambda: {}`} {
		got, err := d.previewPython(t.Context(), []byte(minimalPythonSpider+extra))
		if err != nil || got.Name != "" || got.Search != strings.Contains(extra, "searchContent") {
			t.Fatalf("fallback: %+v %v", got, err)
		}
	}
	for _, invalid := range []string{"x =", "return {'list':}", "x = 1 2", "if a == == b: pass", "else: pass", "for x in: pass"} {
		script := strings.Replace(minimalPythonSpider, "homeContent(self): pass", "homeContent(self):\n        "+invalid, 1)
		if info, err := engine.stagePythonScript(t.Context(), []byte(script), "测试", nil); err == nil || !strings.Contains(err.Error(), "SyntaxError") || info.Token != "" {
			t.Fatalf("语法回退失败：%s，%v", invalid, err)
		}
	}
	if d.python.program != program || d.python.session != nil || d.python.idle == nil {
		t.Fatal("静态回退未复用编译结果或未关闭临时会话")
	}
}

func pythonFastEngine(t testing.TB) *nativeEngine {
	t.Helper()
	d := &Downloader{cfg: Config{dataDir: t.TempDir(), cacheDir: t.TempDir()}}
	file, err := os.Create(d.pythonPath())
	if err != nil {
		t.Fatal(err)
	}
	defer file.Close()
	if err := file.Truncate(pythonBytes); err != nil {
		t.Fatal(err)
	}
	info, err := file.Stat()
	if err != nil {
		t.Fatal(err)
	}
	d.python.verifiedFingerprint = &pythonFileFingerprint{path: d.pythonPath(), size: info.Size(), modTime: info.ModTime(), info: info}
	return &nativeEngine{downloader: d, cacheDirectory: d.cfg.cacheDir}
}

func TestPreparePythonWithoutVM(t *testing.T) {
	e := pythonFastEngine(t)
	d := e.downloader
	file := filepath.Join(t.TempDir(), "fixture.py")
	for _, tc := range []struct {
		code, name, failure string
		search              bool
	}{
		{testPythonSpider, "离线测试", "", true},
		{minimalPythonSpider, "fixture", "", false},
		{"# class Spider:", "", "未找到 Spider", false},
		{"class Spider: pass", "", "缺少 Spider.homeContent", false},
		{minimalPythonSpider + "s='", "", "SyntaxError", false},
	} {
		if err := os.WriteFile(file, []byte(tc.code), 0600); err != nil {
			t.Fatal(err)
		}
		got, err := e.preparePythonModule(t.Context(), file, "")
		if tc.failure != "" {
			if err == nil || !strings.Contains(err.Error(), tc.failure) {
				t.Errorf("%v, want %q", err, tc.failure)
			}
		} else if err != nil || got.Name != tc.name || slices.Contains(got.Capabilities, "search") != tc.search || got.Token == "" {
			t.Errorf("%+v: %v", got, err)
		}
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if _, err := d.previewPython(ctx, []byte(testPythonSpider)); !errors.Is(err, context.Canceled) {
		t.Errorf("cancel: %v", err)
	}
	if d.python.gate != nil || d.python.program != nil || d.python.session != nil {
		t.Fatal("fast path entered the VM")
	}
}

func TestPythonInspectDesktopFixtures(t *testing.T) {
	dir := os.Getenv("GUO_PYTHON_TEST_SCRIPTS")
	if dir == "" {
		t.Skip("GUO_PYTHON_TEST_SCRIPTS 未指定")
	}
	for _, name := range []string{"瓜子视频", "牛牛视频"} {
		script, err := os.ReadFile(filepath.Join(dir, name+".py"))
		if err != nil {
			t.Fatal(err)
		}
		preview, err := inspectPython(script)
		if err != nil || !preview.Search {
			t.Errorf("%s: %+v %v", name, preview, err)
		}
	}
}

func BenchmarkPythonInspect(b *testing.B) {
	for _, size := range []int{1, 50} {
		script := []byte(strings.Repeat(testPythonSpider, size))
		b.Run(map[int]string{1: "small", 50: "large"}[size], func(b *testing.B) {
			b.ReportAllocs()
			b.SetBytes(int64(len(script)))
			for b.Loop() {
				if _, err := inspectPython(script); err != nil {
					b.Fatal(err)
				}
			}
		})
	}
}

func BenchmarkPreparePythonModule(b *testing.B) {
	e := pythonFastEngine(b)
	file := filepath.Join(b.TempDir(), "fixture.py")
	if err := os.WriteFile(file, []byte(strings.Repeat(testPythonSpider, 50)), 0600); err != nil {
		b.Fatal(err)
	}
	b.ReportAllocs()
	for b.Loop() {
		info, err := e.preparePythonModule(b.Context(), file, "")
		if err != nil {
			b.Fatal(err)
		}
		if err := e.discardModulePackages([]string{info.Token}); err != nil {
			b.Fatal(err)
		}
	}
}
