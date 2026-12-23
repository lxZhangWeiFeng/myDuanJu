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
		{"fixture", testPythonSpider, pythonPreview{Name: "离线测试", Search: true}},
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
`, pythonPreview{Name: "real#name"}},
		{"last method wins", testPythonSpider + `    def getName(self): return 'first'; return 'second'; return self.name
    def searchContent(self): pass
`, pythonPreview{Name: "second"}},
		{"tabs and BOM", "\ufeff" + strings.ReplaceAll(strings.ReplaceAll(testPythonSpider, "    ", "\t"), "\n", "\r\n"), pythonPreview{Name: "离线测试", Search: true}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			got, err := inspectPython([]byte(tc.code))
			if err != nil || got.Name != tc.want.Name || got.Search != tc.want.Search || !validPythonRequirements(got.Requirements) {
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
	for _, uncertain := range []string{`    def getName(self): return '\N{SNOWMAN}'`, `    def getName(self): return (a.b := 'value')`, `    def getName(self): return f"{name["a"]}"`, `    def getName(self): return f"{name:{width}}"`, `    def typed[T](self): pass`, `    x =`, `    def searchContent(self): return {'list':}`, `    def getName(self): return ???`, `    def method(,self): pass`, `    def method(self): return broken code`, `    def method(self, a=): pass`, `    def method(self, 42): pass`, `    def getName(self): return 'a' b'b'`, "\tdef method(self): pass"} {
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
		`x = (a :=)`, `x = (self.a := 42)`, `x = a := 42`, `if m := : pass`, `if x := y := 1: pass`,
		`from a import ()`, `from a import (x,,)`, `from a import (*)`, `from a import (x as,)`, `raise X from`,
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

const pythonCommonSyntax = `    def getName(self): return (name := 'dynamic')
    def searchContent(self, key): return (result := {'list': []})
    def read(self, link):
        from urllib.parse import (quote, unquote as decode,)
        if m := self.find(link): return decode(m)
        if (text := self.fetch(link)) is None: raise ValueError('empty') from None
`

const pythonExtendedSyntax = `    def parse(self, rows, /, transform=lambda a, b=1, *args, **kwargs: a+b, *, limit: int = 1):
        global cache, last
        cache = last = {}
        结果: list = []
        total: int
        from .helpers import normalize
        assert limit > 0, "limit"
        assert rows
        for i, (k, v) in enumerate(rows):
            [a, *rest] = v
            a, *b, (c, *d) = v
            结果 += [transform(i, a)]
            del cache[k], (b, [c, d])
        with open("a") as x, open("b") as y:
            结果.append(normalize(x, y))
        with (a() as [x, *others], b() as y,): pass
        labels = [y := f(x) for row in rows for x in row if x if x > 0]
        scores = {(z := f(x)): z for x in labels if (ok := x > 0)}
        filtered = set(x for row in rows if row for x in row if x)
        key = call(lambda a, b: a+b, value := filtered)
        last = f"{{{key!r}}} {key!s:>10} {key!a} {key != limit!r}"
        return (lambda: 0)()
    def pages(self, seed, /):
        def next_page():
            nonlocal seed, total, page
            seed += 1
            total += seed
        total, page = 0, 1
        yield
        yield next_page()
        previous = yield seed, total
        yield from previous
    async def fetch(self, session, *, retries):
        result = await session.get(retries)
        async with session as client, client.open() as response:
            async for item in response:
                yield await response.read(item)
        return
`

func TestPythonInspectExtendedSyntax(t *testing.T) {
	got, err := inspectPython([]byte(minimalPythonSpider + pythonExtendedSyntax))
	if err != nil {
		t.Fatalf("常见语法未通过静态检查：%v", err)
	}
	if got.Requirements == nil || !slices.Equal(got.Requirements.Imports, []pythonImport{{Name: ".helpers", Conditional: true}}) {
		t.Fatalf("相对导入未正确登记：%+v", got.Requirements)
	}
}

func TestPythonInspectRejectsInvalidExtendedSyntax(t *testing.T) {
	for _, body := range []string{
		`del 1`, `del [a, *b]`, `del`,
		`global a,`, `global self`, "x = 1\n        global x", "x = f'{value}'\n        global value",
		`nonlocal missing`, "global x\n        nonlocal x", "global x\n        x: int",
		`assert`, `assert a,`, `assert a, b, c`,
		`yield from`, `yield from a, b`, `x = await fetch()`, `async for x in y: pass`,
		`a = b += 1`, `a += b = 1`, `a, b += 1`, `[a] += 1`, `a, b: int = seq`, `x: = 1`, `x: int = y = 1`,
		`*a, *b = x`, `[*a, (*b, *c)] = x`, `[a, *1] = x`, `*a = x`, `(*a) = x`, `for x, (*a, *b) in rows: pass`,
		strings.Repeat("a, ", 256) + "*rest = rows",
		`fn = lambda a, b=: b`, `fn = lambda a=1, b: b`, `fn = lambda a, a: a`, `fn = lambda *, **kw: kw`, `fn = lambda *args=1: args`,
		`def f(*, ): pass`, `def f(a, /, /): pass`, `def f(a=1, /, b): pass`, `def f(*args, /): pass`,
		`def f(*args, *, name): pass`, `def f(*, **kw): pass`, `def f(a, /, *, a): pass`, `def f(/, a): pass`,
		`def f(K, K): pass`, `ⸯ = 1`,
		`with a() as x, b() as 1: pass`, `with ((a() as x, b() as y)): pass`, `with a(), b(),: pass`, `with (a() as *x): pass`,
		`res = [x for row in rows for x in if x]`, `res = [x for row in rows for x in row if x if]`,
		`res = f"{x!q}"`, `res = f"{x!r!s}"`, `res = f"{x!r >10}"`, `res = f"{!r}"`, `res = f"{x + !r}"`,
		`a := 1`, `f(x := 1, arg=2, arg=3)`, `f(arg=x := 1)`, `f(*x := 1)`,
		`res = [x := 1 for x in xs]`, `res = [y := 1 for x in xs for y in x]`, `res = [x for x, (y, z) in xs if (z := 1)]`,
		`res = [x for x in (y := xs)]`, `res = [[x := 1 for y in ys] for x in xs]`, `res = [x for x in xs if y := x]`,
	} {
		t.Run(body, func(t *testing.T) {
			script := strings.Replace(minimalPythonSpider, "homeContent(self): pass", "homeContent(self):\n        "+body, 1)
			if _, err := inspectPython([]byte(script)); err == nil {
				t.Fatal("非法语法通过静态检查")
			}
		})
	}
	for _, statement := range []string{
		"yield 1", "return 1", "await f()", "nonlocal x",
		"class C:\n    result = [y := x for x in xs]",
		"async def f():\n    yield from xs",
		"async def f():\n    yield 1\n    return 2",
		"async def f():\n    return 2\n    yield 1",
		"async def f():\n    return await -f()",
		"async def f():\n    return lambda: await f()",
		"def f():\n    x = 1\n    def g():\n        global x\n        def h():\n            nonlocal x",
	} {
		t.Run(statement, func(t *testing.T) {
			if _, err := inspectPython([]byte(minimalPythonSpider + statement)); err == nil {
				t.Fatal("非法作用域通过静态检查")
			}
		})
	}
}

func TestPythonInspectAgainstCPython(t *testing.T) {
	engine := pythonTestEngine(t)
	d := engine.downloader
	examples := []string{
		pythonCommonSyntax,
		pythonExtendedSyntax,
		`    def getName(self): return "\777"`,
		`    def getName(self): return ("\u679c" '🍎')
    def searchContent(self): "doc"; return {"li" "st": ([]), "p": 1}`,
		`    def getName(self): return self.name
    def searchContent(self): return {'list': [] for k in items}`,
		`    def getName(self): return "alpha"; return 1
    def searchContent(self): pass; return None`,
	}
	for _, extra := range examples {
		script := []byte(minimalPythonSpider + extra)
		got, err := inspectPython(script)
		if err != nil {
			t.Fatal(err)
		}
		var want pythonPreview
		if err := d.callPython(t.Context(), nil, script, "inspect", nil, &want); err != nil {
			t.Fatal(err)
		}
		if got.Name != want.Name || got.Search != want.Search ||
			!validPythonRequirements(want.Requirements) || !slices.Equal(got.Requirements.Imports, want.Requirements.Imports) ||
			got.Requirements.Dynamic != want.Requirements.Dynamic || got.Requirements.Incomplete != want.Requirements.Incomplete {
			t.Errorf("%s: got %+v, CPython %+v", extra, got, want)
		}
	}
	program := d.python.program
	inspector := d.python.inspector
	if program == nil || d.python.session != nil || d.python.idle == nil || inspector.session == nil || inspector.idle == nil || inspector.checks != len(examples) || d.python.dependenciesLoaded {
		t.Fatal("预检应复用独立会话，不加载共享依赖")
	}
	for _, extra := range []string{`    def getName(self): return (x := 'dynamic')`, `    def searchContent(self):
        match query:
            case _: return []
`} {
		got, err := d.previewPython(t.Context(), []byte(minimalPythonSpider+extra))
		if err != nil || got.Name != "" || got.Search != strings.Contains(extra, "searchContent") {
			t.Fatalf("fallback: %+v %v", got, err)
		}
	}
	if d.python.inspector.session != inspector.session || d.python.inspector.checks != len(examples)+1 {
		t.Fatal("常见赋值表达式应走静态路径，复杂表达式应复用预检会话")
	}
	for _, invalid := range []string{"x =", "return {'list':}", "x = 1 2", "if a == == b: pass", "else: pass", "for x in: pass"} {
		script := strings.Replace(minimalPythonSpider, "homeContent(self): pass", "homeContent(self):\n        "+invalid, 1)
		if info, err := engine.stagePythonScript(t.Context(), []byte(script), "测试", nil); err == nil || !strings.Contains(err.Error(), "SyntaxError") || info.Token != "" {
			t.Fatalf("语法回退失败：%s，%v", invalid, err)
		}
	}
	if d.python.program != program || d.python.session != nil || d.python.idle == nil || d.python.inspector.session != inspector.session {
		t.Fatal("语法错误后未复用编译结果或预检会话")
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
		{minimalPythonSpider + pythonCommonSyntax, "fixture", "", true},
		{minimalPythonSpider + pythonExtendedSyntax, "fixture", "", false},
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

func TestPythonPreviewOnlyCachesInspection(t *testing.T) {
	e := pythonFastEngine(t)
	d, ctx := e.downloader, t.Context()
	script := []byte(minimalPythonSpider)
	first, err := e.stagePythonScript(ctx, script, "first", nil)
	if err != nil {
		t.Fatal(err)
	}
	second, err := e.stagePythonScript(ctx, script, "second", nil)
	if err != nil || first.Name != "first" || second.Name != "second" || first.Token == second.Token || first.ID == second.ID || len(d.python.previews.order) != 1 {
		t.Fatalf("重复导入时复用了文件名或安装令牌：%+v %+v %v", first, second, err)
	}
	if err := e.discardModulePackages([]string{first.Token, second.Token}); err != nil {
		t.Fatal(err)
	}
	if err := os.Truncate(d.pythonPath(), 0); err != nil {
		t.Fatal(err)
	}
	if info, err := e.stagePythonScript(ctx, script, "third", nil); !errors.Is(err, errPythonInvalid) || info.Token != "" {
		t.Fatal("预检缓存绕过了运行包校验", info, err)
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
	for _, fixture := range []struct{ name, code string }{
		{"small", testPythonSpider},
		{"large", strings.Repeat(testPythonSpider, 50)},
		{"extended", minimalPythonSpider + pythonExtendedSyntax},
	} {
		script := []byte(fixture.code)
		b.Run(fixture.name, func(b *testing.B) {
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
