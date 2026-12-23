package core

import (
	"context"
	"fmt"
	"strings"
	"unicode/utf8"
)

type pythonPreview struct {
	Name         string              `json:"name"`
	Search       bool                `json:"search"`
	Requirements *pythonRequirements `json:"requirements"`
}

type pythonInspector struct {
	pythonPreview
	found            bool
	methods          map[string]bool
	searchStatements int
	trackNames       bool
	nonlocals        []*pythonScope
}

type pythonBlock struct {
	indent   int
	role     string
	previous string
	scope    *pythonScope
	inLoop   bool
}

type pythonScope struct {
	kind         string
	parent       *pythonScope
	bound        map[string]bool
	mentioned    map[string]bool
	declarations map[string]string
	fString      bool
	yields       bool
	returnsValue bool
}

func (s *pythonScope) isFunction() bool {
	return s.kind == "def" || s.kind == "async"
}

func (s *pythonScope) bind(name string) {
	if s.bound == nil {
		s.bound = make(map[string]bool)
	}
	s.bound[name] = true
}

func (s *pythonScope) hasEnclosingBinding(name string) bool {
	for parent := s.parent; parent != nil; parent = parent.parent {
		if !parent.isFunction() {
			continue
		}
		switch parent.declarations[name] {
		case "global":
			return false
		case "nonlocal":
			continue
		}
		if parent.bound[name] {
			return true
		}
	}
	return false
}

func (s *pythonScope) acceptsExpressions(ts pythonTokens, allowYield bool) bool {
	for i, token := range ts {
		switch token.text {
		case "await":
			if s.kind != "async" || ts.hasToken("lambda") {
				return false
			}
		case "yield":
			if !allowYield || !s.isFunction() || ts.hasToken("for", "lambda") ||
				s.kind == "async" && (s.returnsValue || i+1 < len(ts) && ts[i+1].text == "from") {
				return false
			}
			s.yields = true
		case ":=":
			if s.kind == "class" && ts.hasToken("for") {
				return false
			}
		}
	}
	return true
}

func (p *pythonInspector) mention(scope *pythonScope, ts pythonTokens) {
	if !p.trackNames {
		return
	}
	for _, token := range ts {
		text := token.text
		if pythonWord(text) {
			if scope.mentioned == nil {
				scope.mentioned = make(map[string]bool)
			}
			scope.mentioned[text] = true
		} else if quote := strings.IndexAny(text, "'\""); quote > 0 && strings.ContainsAny(text[:quote], "fF") {
			scope.fString = true
		}
	}
}

func (p *pythonInspector) declare(scope *pythonScope, kind string, names pythonTokens) bool {
	if kind == "nonlocal" && !scope.isFunction() || scope.fString {
		return false
	}
	if scope.declarations == nil {
		scope.declarations = make(map[string]string)
	}
	for i := 0; i < len(names); i += 2 {
		name := names[i].text
		if previous := scope.declarations[name]; scope.mentioned[name] || scope.bound[name] || previous != "" && previous != kind {
			return false
		}
		scope.declarations[name] = kind
	}
	if kind == "nonlocal" {
		p.nonlocals = append(p.nonlocals, scope)
	}
	return true
}

func (b *pythonBlock) accept(line pythonTokens) bool {
	kind := line[0].text
	if kind == "async" && len(line) > 1 {
		kind = line[1].text
	}
	prev := b.previous
	b.previous = ""
	switch kind {
	case "if", "while", "for", "try":
		b.previous = kind
	case "elif":
		b.previous = kind
		return prev == "if" || prev == "elif"
	case "else":
		if prev == "except" || prev == "bareExcept" {
			b.previous = "tryElse"
			return true
		}
		return prev == "if" || prev == "elif" || prev == "for" || prev == "while"
	case "except":
		b.previous = kind
		if len(line) > 1 && line[1].text == ":" {
			b.previous = "bareExcept"
		}
		return prev == "try" || prev == "except"
	case "finally":
		return prev == "try" || prev == "except" || prev == "bareExcept" || prev == "tryElse"
	}
	return prev != "try"
}

func pythonSourceText(script []byte) string {
	code := strings.TrimPrefix(string(script), "\ufeff")
	if strings.ContainsRune(code, '\r') {
		code = strings.ReplaceAll(strings.ReplaceAll(code, "\r\n", "\n"), "\r", "\n")
	}
	return code
}

func inspectPython(script []byte) (pythonPreview, error) {
	source := pythonSourceText(script)
	if !utf8.ValidString(source) || strings.ContainsRune(source, 0) {
		return pythonPreview{}, pythonSyntax("源文件编码无效")
	}
	lex := pythonLexer{rest: source}
	spider := pythonInspector{
		methods:    make(map[string]bool),
		trackNames: strings.Contains(source, "global") || strings.Contains(source, "nonlocal"),
	}
	var imports pythonImportCollector
	blocks := []pythonBlock{{role: "module", scope: &pythonScope{kind: "module"}}}
	decorated := false
	for {
		indent, line, err := lex.next()
		if err != nil {
			return pythonPreview{}, err
		}
		if len(line) == 0 {
			break
		}
		if len(line) > 1024 || !line.plausible() {
			return pythonPreview{}, errPythonInspect
		}
		imports.collect(indent, line)
		if last := len(blocks) - 1; blocks[last].indent < 0 {
			if indent <= blocks[last-1].indent {
				return pythonPreview{}, pythonSyntax("缺少缩进的代码块")
			}
			blocks[last].indent = indent
		}
		if decorated && indent != blocks[len(blocks)-1].indent {
			return pythonPreview{}, errPythonInspect
		}
		for blocks[len(blocks)-1].indent > indent {
			if blocks[len(blocks)-1].previous == "try" {
				return pythonPreview{}, errPythonInspect
			}
			blocks = blocks[:len(blocks)-1]
		}
		block := &blocks[len(blocks)-1]
		if block.indent != indent {
			return pythonPreview{}, pythonSyntax("代码缩进不匹配")
		}
		if !block.accept(line) {
			return pythonPreview{}, errPythonInspect
		}
		if line[0].text == "@" {
			if !line[1:].expression() || !block.scope.acceptsExpressions(line[1:], false) {
				return pythonPreview{}, errPythonInspect
			}
			spider.mention(block.scope, line[1:])
			decorated = true
			continue
		}
		if decorated && line[0].text != "def" && line[0].text != "class" &&
			!(len(line) > 1 && line[0].text == "async" && line[1].text == "def") {
			return pythonPreview{}, errPythonInspect
		}
		decorated = false
		suite, body, err := spider.statement(*block, line)
		if err != nil {
			return pythonPreview{}, err
		}
		if len(body) == 0 {
			if len(blocks) >= 100 {
				return pythonPreview{}, errPythonInspect
			}
			blocks = append(blocks, suite)
		} else if err := spider.simpleStatements(suite, body); err != nil {
			return pythonPreview{}, err
		}
	}
	if decorated || blocks[len(blocks)-1].indent < 0 {
		return pythonPreview{}, pythonSyntax("代码块不完整")
	}
	for _, block := range blocks {
		if block.previous == "try" {
			return pythonPreview{}, errPythonInspect
		}
	}
	for _, scope := range spider.nonlocals {
		for name, kind := range scope.declarations {
			if kind == "nonlocal" && !scope.hasEnclosingBinding(name) {
				return pythonPreview{}, errPythonInspect
			}
		}
	}
	if !spider.found {
		return pythonPreview{}, fmt.Errorf("Python 站源：ValueError: 未找到 Spider 类")
	}
	for _, name := range []string{"homeContent", "categoryContent", "detailContent", "playerContent"} {
		if !spider.methods[name] {
			return pythonPreview{}, fmt.Errorf("Python 站源：ValueError: 缺少 Spider.%s", name)
		}
	}
	spider.Requirements = imports.result()
	return spider.pythonPreview, nil
}

func pythonWord(s string) bool {
	switch s {
	case "def", "class", "async", "await", "for", "in", "if", "else", "elif", "while", "with", "as", "from", "import", "try", "except", "finally", "is", "not", "or", "and", "del", "global", "nonlocal", "return", "yield", "raise", "assert", "lambda", "break", "continue", "pass", "True", "False", "None":
		return false
	}
	return s != "" && pythonIdentifierLength(s) == len(s)
}

func pythonBindingName(s string) bool {
	return s != "__debug__" && pythonWord(s)
}

func pythonAtom(s string) bool {
	return pythonQuote(s[len(s)-1]) || s[0] >= '0' && s[0] <= '9' || s[0] == '.' && len(s) > 1 ||
		s == "True" || s == "False" || s == "None" || pythonWord(s)
}

func pythonBinary(s string) bool {
	switch s {
	case "+", "-", "*", "/", "//", "%", "**", "@", "<<", ">>", "|", "&", "^", "<", ">", "==", "!=", "<=", ">=", "in", "is", "and", "or":
		return true
	}
	return false
}

func pythonAssignment(s string) bool {
	return s == "=" || len(s) > 1 && s[len(s)-1] == '=' && !pythonBinary(s) && s != ":="
}

func (ts pythonTokens) plausible() bool {
	if len(ts) == 0 {
		return false
	}
	last := ts[len(ts)-1].text
	starImport := last == "*" && len(ts) >= 4 && ts[0].text == "from" && ts[len(ts)-2].text == "import"
	if pythonBinary(last) && !starImport || pythonAssignment(last) || last == "." || last == "->" || last == ":=" || last == "~" {
		return false
	}
	for i := 1; i < len(ts); i++ {
		prev, current := ts[i-1].text, ts[i].text
		if prev == ":" && (current == "}" || current == ")" || current == ";") {
			return false
		}
		if pythonQuote(prev[len(prev)-1]) && pythonQuote(current[len(current)-1]) {
			if (pythonLiteral(ts[i-1:i]) == "bytes") != (pythonLiteral(ts[i:i+1]) == "bytes") {
				return false
			}
			continue
		}
		if (pythonAtom(prev) || prev == ")" || prev == "]" || prev == "}") && (pythonAtom(current) || current == "{") {
			return false
		}
		if pythonBinary(prev) || pythonAssignment(prev) || prev == "->" || prev == ":=" || prev == "~" {
			switch current {
			case ",", ")", "]", "}", ";", ":":
				if !(current == "," && (prev == "*" || prev == "/") || current == ")" && prev == "/") {
					return false
				}
			}
			if pythonAssignment(current) || pythonBinary(current) && current != "+" && current != "-" {
				return false
			}
		}
	}
	return true
}

func pythonFormatField(s string) bool {
	lex := pythonLexer{rest: strings.Trim(s, " \t\f")}
	_, field, err := lex.next()
	return err == nil && field.plausible() && !field.hasToken("await", "yield", ":=") && field.expression()
}

func (ts pythonTokens) cut(sep string) (pythonTokens, pythonTokens) {
	if i := ts.index(sep); i >= 0 {
		return ts[:i], ts[i+1:]
	}
	return ts, nil
}

func (ts pythonTokens) cutExpression(sep string) (pythonTokens, pythonTokens) {
	if i := ts.expressionSeparator(sep); i >= 0 {
		return ts[:i], ts[i+1:]
	}
	return ts, nil
}

func (ts pythonTokens) hasToken(words ...string) bool {
	for _, token := range ts {
		for _, word := range words {
			if token.text == word {
				return true
			}
		}
	}
	return false
}

// 只确认常用表达式的语法结构。遇到无法确定的组合时，让 Python 解析整份脚本。
func (ts pythonTokens) expression() bool {
	if len(ts) > 0 && ts[0].text == "lambda" {
		params, body := ts[1:].cutExpression(":")
		_, valid := params.parameters(false)
		return valid && body.expression()
	}
	operand, needsElse := false, false
	for i := 0; i < len(ts); {
		t := ts[i]
		i += t.span
		if t.span > 1 {
			kind := t.text
			if operand {
				switch kind {
				case "(":
					kind = "call"
				case "[":
					kind = "slice"
				default:
					return false
				}
			}
			if !ts[i-t.span+1 : i-1].arguments(kind) {
				return false
			}
			operand = true
			continue
		}
		if !operand {
			switch t.text {
			case "+", "-", "~":
				continue
			case "not":
				if i > 1 {
					switch ts[i-2].text {
					case "if", "else", "and", "or", ":":
					default:
						return false
					}
				}
				continue
			case "await":
				if i == len(ts) || ts[i].span == 1 && !pythonAtom(ts[i].text) {
					return false
				}
				continue
			}
			if !pythonAtom(t.text) {
				return false
			}
			operand = true
			continue
		}
		switch t.text {
		case ".":
			if i >= len(ts) || !pythonWord(ts[i].text) {
				return false
			}
			i++
			continue
		case "if":
			if needsElse {
				return false
			}
			needsElse = true
		case "else":
			if !needsElse {
				return false
			}
			needsElse = false
		case "not":
			if i >= len(ts) || ts[i].text != "in" {
				return false
			}
			i++
		case "is":
			if i < len(ts) && ts[i].text == "not" {
				i++
			}
		default:
			if pythonQuote(t.text[len(t.text)-1]) && i >= 2 && pythonQuote(ts[i-2].text[len(ts[i-2].text)-1]) {
				continue
			}
			if !pythonBinary(t.text) {
				return false
			}
		}
		operand = false
	}
	return operand && !needsElse
}

func (ts pythonTokens) namedExpression() bool {
	return len(ts) >= 3 && pythonBindingName(ts[0].text) && ts[1].text == ":=" && ts[2:].expression()
}

func (ts pythonTokens) arguments(kind string) bool {
	if len(ts) == 0 {
		return kind != "slice" && kind != ""
	}
	if kind == "(" && ts[0].text == "yield" {
		return ts.yieldExpression()
	}
	if at := ts.index("for"); at >= 0 {
		return ts.comprehension(kind, at)
	}
	if kind == "slice" {
		return ts.subscripts()
	}
	if kind == "call" || kind == "class" {
		return ts.callArguments(kind == "call")
	}
	var dictionary, set bool
	for len(ts) > 0 {
		var item pythonTokens
		item, ts = ts.cutExpression(",")
		if len(item) == 0 {
			return false
		}
		if kind == "{" {
			switch {
			case item[0].text == "**":
				dictionary = true
				item = item[1:]
				if !item.bitwiseExpression() {
					return false
				}
			default:
				if key, value := item.cutExpression(":"); value != nil {
					if !key.expression() {
						return false
					}
					dictionary = true
					item = value
				} else {
					set = true
				}
			}
		}
		if dictionary && set || !item.expression() && !((kind == "(" || kind == "[" || set && !dictionary) && item.namedExpression()) {
			return false
		}
	}
	return true
}

func (ts pythonTokens) bitwiseExpression() bool {
	for i := 0; i < len(ts); i += ts[i].span {
		switch ts[i].text {
		case "<", ">", "==", "!=", "<=", ">=", "in", "is", "not", "and", "or", "lambda", "if":
			return false
		}
	}
	return ts.expression()
}

func (ts pythonTokens) subscripts() bool {
	for len(ts) > 0 {
		var item pythonTokens
		item, ts = ts.cutExpression(",")
		if len(item) == 0 {
			return false
		}
		for parts := 1; ; parts++ {
			part, rest := item.cutExpression(":")
			if parts > 3 || len(part) > 0 && !part.expression() {
				return false
			}
			if rest == nil {
				break
			}
			item = rest
		}
	}
	return true
}

func (ts pythonTokens) callArguments(allowNamedExpression bool) bool {
	var keyword, unpacked bool
	var names map[string]bool
	for len(ts) > 0 {
		var item pythonTokens
		item, ts = ts.cutExpression(",")
		if len(item) == 0 {
			return false
		}
		switch {
		case item[0].text == "**":
			unpacked = true
			item = item[1:]
		case item[0].text == "*" && !unpacked:
			item = item[1:]
		case len(item) > 1 && pythonBindingName(item[0].text) && item[1].text == "=":
			keyword = true
			if names == nil {
				names = make(map[string]bool)
			}
			if names[item[0].text] {
				return false
			}
			names[item[0].text] = true
			item = item[2:]
		case keyword || unpacked:
			return false
		case allowNamedExpression && item.namedExpression():
			continue
		}
		if !item.expression() {
			return false
		}
	}
	return true
}

func (ts pythonTokens) comprehension(kind string, at int) bool {
	if kind != "(" && kind != "[" && kind != "{" && kind != "call" {
		return false
	}
	head, tail := ts[:at], ts[at:]
	if key, value := head.cutExpression(":"); kind == "{" && value != nil {
		if !key.expression() || !value.expression() {
			return false
		}
	} else if !head.expression() && !head.namedExpression() {
		return false
	}
	var bindings map[string]bool
	if ts.hasToken(":=") {
		bindings = make(map[string]bool)
		if head.hasToken("for", "lambda") {
			return false
		}
	}
	for len(tail) > 0 {
		target, rest := tail[1:].cut("in")
		if bindings != nil && target.hasToken(":=", "for") || !target.targets(true, bindings) {
			return false
		}
		iterable, next := rest.comprehensionClause()
		if iterable.hasToken(":=") || !iterable.disjunction() {
			return false
		}
		tail = next
		for len(tail) > 0 && tail[0].text == "if" {
			condition, next := tail[1:].comprehensionClause()
			if !condition.disjunction() || bindings != nil && condition.hasToken("for", "lambda") {
				return false
			}
			tail = next
		}
	}
	if bindings != nil {
		for i := 1; i < len(ts); i++ {
			if ts[i].text == ":=" && bindings[ts[i-1].text] {
				return false
			}
		}
	}
	return true
}

func (ts pythonTokens) disjunction() bool {
	return ts.index("lambda") < 0 && ts.index("else") < 0 && ts.expression()
}

func (ts pythonTokens) comprehensionClause() (pythonTokens, pythonTokens) {
	for i := 0; i < len(ts); i += ts[i].span {
		if ts[i].text == "for" || ts[i].text == "if" {
			return ts[:i], ts[i:]
		}
	}
	return ts, nil
}

func (ts pythonTokens) targets(starred bool, bindings map[string]bool) bool {
	return len(ts) > 0 && ts.targetList(starred, false, bindings)
}

func (ts pythonTokens) targetList(starred, list bool, bindings map[string]bool) bool {
	tuple := ts.index(",") >= 0
	var seenStar bool
	for i := 0; len(ts) > 0; i++ {
		var target pythonTokens
		target, ts = ts.cut(",")
		if len(target) == 0 {
			return false
		}
		if target[0].text == "*" {
			if !starred || seenStar || i >= 256 || !tuple && !list {
				return false
			}
			seenStar = true
			target = target[1:]
		}
		if !target.target(starred, bindings) {
			return false
		}
	}
	return true
}

func (ts pythonTokens) target(starred bool, bindings map[string]bool) bool {
	if len(ts) == 0 {
		return false
	}
	if ts[0].span == len(ts) && (ts[0].text == "(" || ts[0].text == "[") {
		return ts[1:len(ts)-1].targetList(starred, ts[0].text == "[", bindings)
	}
	if !ts.singleTarget() {
		return false
	}
	if bindings != nil && len(ts) == 1 {
		bindings[ts[0].text] = true
	}
	return true
}

func (ts pythonTokens) singleTarget() bool {
	ts = ts.unwrap()
	if len(ts) == 0 || !pythonBindingName(ts[0].text) {
		return false
	}
	for i := 1; i < len(ts); {
		switch ts[i].text {
		case ".":
			if i+1 >= len(ts) || !pythonBindingName(ts[i+1].text) {
				return false
			}
			i += 2
		case "[":
			end := i + ts[i].span
			if !ts[i+1 : end-1].arguments("slice") {
				return false
			}
			i = end
		default:
			return false
		}
	}
	return true
}

func (ts pythonTokens) parameters(annotations bool) (map[string]bool, bool) {
	var names map[string]bool
	var optional, positionalOnly, starred, needsKeyword bool
	for len(ts) > 0 {
		var param pythonTokens
		param, ts = ts.cutExpression(",")
		if len(param) == 0 {
			return nil, false
		}
		prefix := param[0].text
		if prefix == "/" {
			if len(param) != 1 || len(names) == 0 || positionalOnly || starred {
				return nil, false
			}
			positionalOnly = true
			continue
		}
		varargs := prefix == "*" || prefix == "**"
		if varargs {
			if prefix == "*" && starred || prefix == "**" && (len(ts) != 0 || needsKeyword) {
				return nil, false
			}
			starred = true
			param = param[1:]
			if prefix == "*" && len(param) == 0 {
				needsKeyword = true
				continue
			}
		} else if starred {
			needsKeyword = false
		}
		if len(param) == 0 || !pythonBindingName(param[0].text) || names[param[0].text] {
			return nil, false
		}
		if names == nil {
			names = make(map[string]bool)
		}
		names[param[0].text] = true
		annotation, value := param[1:].cutExpression("=")
		if len(annotation) > 0 && (!annotations || annotation[0].text != ":" || !annotation[1:].annotation()) {
			return nil, false
		}
		if value != nil {
			if varargs || !value.expression() {
				return nil, false
			}
			optional = true
		} else if optional && !starred {
			return nil, false
		}
	}
	return names, !needsKeyword
}

func (ts pythonTokens) annotation() bool {
	return !ts.hasToken("await", "yield", ":=") && ts.expression()
}

func (ts pythonTokens) withItems() bool {
	items := ts
	parenthesized := len(ts) > 1 && ts[0].text == "(" && ts[0].span == len(ts)
	if parenthesized {
		items = ts[1 : len(ts)-1]
	}
	if len(items) == 0 {
		return ts.expression()
	}
	for len(items) > 0 {
		item, rest := items.cutExpression(",")
		resource, alias := item.cut("as")
		if !resource.expression() || alias != nil && !alias.target(true, nil) {
			return false
		}
		if len(rest) == 0 && rest != nil && !parenthesized {
			return false
		}
		items = rest
	}
	return true
}

func (ts pythonTokens) yieldExpression() bool {
	if len(ts) == 1 {
		return true
	}
	if ts[1].text == "from" {
		return ts[2:].expression()
	}
	return ts[1:].arguments("")
}

func (p *pythonInspector) statement(parent pythonBlock, line pythonTokens) (pythonBlock, pythonTokens, error) {
	async := line[0].text == "async"
	if async {
		line = line[1:]
		if len(line) == 0 || line[0].text != "def" && line[0].text != "for" && line[0].text != "with" {
			return pythonBlock{}, nil, errPythonInspect
		}
		if line[0].text != "def" && parent.scope.kind != "async" {
			return pythonBlock{}, nil, errPythonInspect
		}
	}
	kind := line[0].text
	switch kind {
	case "class", "def", "if", "elif", "else", "try", "except", "finally", "for", "while", "with":
	case "match", "case":
		if line.index(":") >= 0 {
			return pythonBlock{}, nil, errPythonInspect
		}
		return parent, line, nil
	default:
		return parent, line, nil
	}
	colon := line.expressionSeparator(":")
	if colon < 1 {
		if line.index(":") >= 0 {
			return pythonBlock{}, nil, errPythonInspect
		}
		return pythonBlock{}, nil, pythonSyntax("代码块缺少冒号")
	}
	if !parent.scope.acceptsExpressions(line[1:colon], false) {
		return pythonBlock{}, nil, errPythonInspect
	}
	p.mention(parent.scope, line[1:colon])
	if parent.role == "searchContent" {
		p.searchStatements++
		p.Search = true
	}
	suite := pythonBlock{indent: -1, scope: parent.scope, inLoop: parent.inLoop}
	switch kind {
	case "class", "def":
		if colon < 2 || pythonIdentifierLength(line[1].text) != len(line[1].text) {
			return pythonBlock{}, nil, pythonSyntax("定义名称无效")
		}
		name := line[1].text
		if !pythonBindingName(name) {
			return pythonBlock{}, nil, errPythonInspect
		}
		suite.inLoop = false
		suite.scope = &pythonScope{kind: kind, parent: parent.scope}
		if async {
			suite.scope.kind = "async"
		}
		end := 2
		if line[end].text == "(" {
			end += line[end].span
			if kind == "def" {
				parameters, valid := line[3 : end-1].parameters(true)
				if !valid {
					return pythonBlock{}, nil, errPythonInspect
				}
				suite.scope.bound = parameters
			} else if !line[3 : end-1].arguments("class") {
				return pythonBlock{}, nil, errPythonInspect
			}
		} else if kind == "def" {
			return pythonBlock{}, nil, errPythonInspect
		}
		if end != colon && !(kind == "def" && line[end].text == "->" && line[end+1:colon].annotation()) {
			return pythonBlock{}, nil, errPythonInspect
		}
		if p.trackNames {
			parent.scope.bind(name)
		}
		if kind == "class" && name == "Spider" && parent.role == "module" && !p.found {
			p.found = true
			suite.role = "Spider"
		}
		if kind == "def" && !async && parent.role == "Spider" {
			p.methods[name] = true
			switch name {
			case "getName":
				p.Name, suite.role = "", name
			case "searchContent":
				p.Search, p.searchStatements, suite.role = false, 0, name
			}
		}
	case "else", "try", "finally":
		if colon != 1 {
			return pythonBlock{}, nil, errPythonInspect
		}
	case "except":
		if colon > 1 {
			exception, alias := line[1:colon].cut("as")
			if !exception.expression() || alias != nil && (len(alias) != 1 || !pythonBindingName(alias[0].text)) {
				return pythonBlock{}, nil, errPythonInspect
			}
		}
	case "for":
		targets, iterable := line[1:colon].cut("in")
		if !targets.targets(true, nil) || !iterable.arguments("") {
			return pythonBlock{}, nil, errPythonInspect
		}
		if p.trackNames {
			parent.scope.bindTargets(targets)
		}
		suite.inLoop = true
	case "with":
		if !line[1:colon].withItems() {
			return pythonBlock{}, nil, errPythonInspect
		}
	default:
		condition := line[1:colon]
		if !condition.expression() && !condition.namedExpression() {
			return pythonBlock{}, nil, errPythonInspect
		}
		suite.inLoop = suite.inLoop || kind == "while"
	}
	return suite, line[colon+1:], nil
}

func (ts pythonTokens) simple() bool {
	switch ts[0].text {
	case "pass", "continue", "break":
		return len(ts) == 1
	case "del":
		return ts[1:].targets(false, nil)
	case "global", "nonlocal":
		if len(ts)%2 != 0 {
			return false
		}
		for i, token := range ts[1:] {
			if i%2 == 0 && !pythonBindingName(token.text) || i%2 == 1 && token.text != "," {
				return false
			}
		}
		return true
	case "assert":
		test, message := ts[1:].cutExpression(",")
		return test.expression() && (message == nil || message.expression())
	case "yield":
		return ts.yieldExpression()
	case "return":
		return len(ts) == 1 || ts[1:].arguments("")
	case "raise":
		if len(ts) == 1 {
			return true
		}
		cause, from := ts[1:].cut("from")
		return cause.expression() && (from == nil || from.expression())
	case "import", "from":
		return ts.importStatement()
	}
	at := ts.assignmentIndex()
	if at < 0 {
		return ts.arguments("")
	}
	left, right := ts[:at], ts[at+1:]
	switch ts[at].text {
	case ":":
		hint, value := right.cutExpression("=")
		return left.singleTarget() && hint.annotation() && (value == nil || value.assignmentValue())
	case "=":
		if !left.targets(true, nil) {
			return false
		}
		for at := right.assignmentIndex(); at >= 0; at = right.assignmentIndex() {
			if right[at].text != "=" || !right[:at].targets(true, nil) {
				return false
			}
			right = right[at+1:]
		}
		return right.assignmentValue()
	default:
		return left.singleTarget() && right.assignmentValue()
	}
}

func (ts pythonTokens) assignmentIndex() int {
	for i := 0; i < len(ts); i += ts[i].span {
		if ts[i].text == "lambda" {
			break
		}
		if ts[i].text == ":" || pythonAssignment(ts[i].text) {
			return i
		}
	}
	return -1
}

func (ts pythonTokens) assignmentValue() bool {
	if len(ts) > 0 && ts[0].text == "yield" {
		return ts.yieldExpression()
	}
	return ts.arguments("")
}

func (p *pythonInspector) simpleStatements(block pythonBlock, line pythonTokens) error {
	for len(line) > 0 {
		end := line.index(";")
		if end == -1 {
			end = len(line)
		}
		if end == 0 {
			return pythonSyntax("空语句")
		}
		statement := line[:end]
		line = line[min(end+1, len(line)):]
		if !statement.simple() || !p.acceptSimple(block, statement) {
			return errPythonInspect
		}
		first := statement[0].text
		switch block.role {
		case "getName":
			if first == "return" {
				value := statement[1:].unwrap()
				if pythonLiteral(value) == "str" {
					p.Name = pythonJoinedString(value)
				}
			}
		case "searchContent":
			if pythonLiteral(statement.unwrap()) != "" {
				continue
			}
			p.searchStatements++
			switch {
			case p.searchStatements > 1:
				p.Search = true
			case first == "pass":
				p.Search = false
			case first == "return":
				search, err := pythonSearchReturn(statement[1:])
				if err != nil {
					return err
				}
				p.Search = search
			default:
				p.Search = true
			}
		}
	}
	return nil
}

func (p *pythonInspector) acceptSimple(block pythonBlock, ts pythonTokens) bool {
	scope := block.scope
	switch ts[0].text {
	case "global", "nonlocal":
		return p.declare(scope, ts[0].text, ts[1:])
	case "break", "continue":
		return block.inLoop
	case "return":
		if !scope.isFunction() || len(ts) > 1 && scope.kind == "async" && scope.yields {
			return false
		}
		scope.returnsValue = scope.returnsValue || len(ts) > 1
	case "from":
		if scope.kind != "module" && ts[len(ts)-1].text == "*" {
			return false
		}
	default:
		if p.trackNames && !scope.acceptsAssignment(ts) {
			return false
		}
	}
	p.mention(scope, ts)
	return scope.acceptsExpressions(ts, true)
}

func (s *pythonScope) acceptsAssignment(ts pythonTokens) bool {
	for at := ts.assignmentIndex(); at > 0; at = ts.assignmentIndex() {
		left := ts[:at].unwrap()
		op := ts[at].text
		if op == ":" {
			if len(left) == 1 && pythonBindingName(left[0].text) {
				name := left[0].text
				if s.kind != "module" && s.declarations[name] != "" {
					return false
				}
				if at == 1 || ts[at+1:].expressionSeparator("=") >= 0 {
					s.bind(name)
				}
			}
			break
		}
		s.bindTargets(ts[:at])
		if op != "=" {
			break
		}
		ts = ts[at+1:]
	}
	return true
}

func (s *pythonScope) bindTargets(targets pythonTokens) {
	if s.bound == nil {
		s.bound = make(map[string]bool)
	}
	targets.targets(true, s.bound)
}

func pythonLiteral(ts pythonTokens) string {
	if len(ts) == 1 {
		s := ts[0].text
		if s == "True" || s == "False" || s == "None" || s == "..." || s[0] >= '0' && s[0] <= '9' || s[0] == '.' && len(s) > 1 {
			return "constant"
		}
	}
	kind := ""
	for _, t := range ts {
		quote := strings.IndexAny(t.text, `"'`)
		if quote < 0 {
			return ""
		}
		switch strings.ToLower(t.text[:quote]) {
		case "", "r", "u":
			if kind == "bytes" {
				return ""
			}
			kind = "str"
		case "b", "rb", "br":
			if kind == "str" {
				return ""
			}
			kind = "bytes"
		default:
			return ""
		}
	}
	return kind
}

func pythonJoinedString(ts pythonTokens) string {
	if len(ts) == 1 {
		return pythonStringValue(ts[0].text)
	}
	var b strings.Builder
	for _, t := range ts {
		b.WriteString(pythonStringValue(t.text))
	}
	return b.String()
}

func pythonSearchReturn(ts pythonTokens) (bool, error) {
	if len(ts) == 0 {
		return false, nil
	}
	ts = ts.unwrap()
	if pythonLiteral(ts) != "" {
		return false, nil
	}
	if len(ts) == 0 || ts[0].text != "{" || ts[0].span != len(ts) {
		return true, nil
	}
	fields := ts[1 : len(ts)-1]
	if len(fields) == 0 {
		return false, nil
	}
	if fields.index("for") >= 0 {
		return true, nil
	}
	for len(fields) > 0 {
		var field pythonTokens
		field, fields = fields.cutExpression(",")
		key, value := field.cutExpression(":")
		if value == nil {
			continue
		}
		if len(key) == 0 || len(value) == 0 {
			return false, errPythonInspect
		}
		key = key.unwrap()
		if pythonLiteral(key) == "str" && pythonJoinedString(key) == "list" {
			value = value.unwrap()
			return !(len(value) == 2 && value[0].text == "["), nil
		}
	}
	return true, nil
}

func (d *Downloader) previewPython(ctx context.Context, script []byte) (pythonPreview, error) {
	if err := ctx.Err(); err != nil {
		return pythonPreview{}, err
	}
	if !d.pythonRuntime().ready.Load() {
		return pythonPreview{}, errPythonMissing
	}
	file, err := d.openPython()
	markPythonImport(ctx, "verify")
	if err != nil {
		return pythonPreview{}, err
	}
	file.Close()
	return d.python.previews.inspect(ctx, script, d.inspectPythonScript)
}

func (d *Downloader) inspectPythonScript(ctx context.Context, script []byte) (pythonPreview, error) {
	preview, err := inspectPython(script)
	markPythonImport(ctx, "static")
	if err == errPythonInspect {
		err = d.callPython(ctx, nil, script, "inspect", nil, &preview)
	}
	if err == nil && !validPythonRequirements(preview.Requirements) {
		preview.Requirements, err = scanPythonRequirements(ctx, script)
	}
	if ctx.Err() != nil {
		return pythonPreview{}, ctx.Err()
	}
	return preview, err
}
