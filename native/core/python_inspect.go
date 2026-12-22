package core

import (
	"context"
	"fmt"
	"strings"
)

type pythonPreview struct {
	Name   string `json:"name"`
	Search bool   `json:"search"`
}

type pythonInspector struct {
	pythonPreview
	found            bool
	methods          map[string]bool
	searchStatements int
}

type pythonBlock struct {
	indent   int
	role     string
	previous string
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

func inspectPython(script []byte) (pythonPreview, error) {
	code := strings.TrimPrefix(string(script), "\ufeff")
	if strings.ContainsRune(code, '\r') {
		code = strings.ReplaceAll(strings.ReplaceAll(code, "\r\n", "\n"), "\r", "\n")
	}
	lex := pythonLexer{rest: code}
	spider := pythonInspector{methods: make(map[string]bool)}
	blocks := []pythonBlock{{role: "module"}}
	decorated := false
	for {
		indent, line, err := lex.next()
		if err != nil {
			return pythonPreview{}, err
		}
		if len(line) == 0 {
			break
		}
		if !line.plausible() {
			return pythonPreview{}, errPythonInspect
		}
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
			if !line[1:].expression() {
				return pythonPreview{}, errPythonInspect
			}
			decorated = true
			continue
		}
		if decorated && line[0].text != "def" && line[0].text != "class" &&
			!(len(line) > 1 && line[0].text == "async" && line[1].text == "def") {
			return pythonPreview{}, errPythonInspect
		}
		decorated = false
		role, body, err := spider.statement(block.role, line)
		if err != nil {
			return pythonPreview{}, err
		}
		if len(body) == 0 {
			if len(blocks) >= 100 {
				return pythonPreview{}, errPythonInspect
			}
			blocks = append(blocks, pythonBlock{indent: -1, role: role})
		} else if err := spider.simpleStatements(role, body); err != nil {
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
	if !spider.found {
		return pythonPreview{}, fmt.Errorf("Python 站源：ValueError: 未找到 Spider 类")
	}
	for _, name := range []string{"homeContent", "categoryContent", "detailContent", "playerContent"} {
		if !spider.methods[name] {
			return pythonPreview{}, fmt.Errorf("Python 站源：ValueError: 缺少 Spider.%s", name)
		}
	}
	return spider.pythonPreview, nil
}

func pythonWord(s string) bool {
	switch s {
	case "def", "class", "async", "await", "for", "in", "if", "else", "elif", "while", "with", "as", "from", "import", "try", "except", "finally", "is", "not", "or", "and", "del", "global", "nonlocal", "return", "yield", "raise", "assert", "lambda", "break", "continue", "pass", "True", "False", "None":
		return false
	}
	return pythonIdentifierLength(s) == len(s)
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
				return false
			}
			if pythonAssignment(current) || pythonBinary(current) && current != "+" && current != "-" {
				return false
			}
		}
	}
	return true
}

func pythonFormatField(s string) bool {
	lex := pythonLexer{rest: strings.TrimSpace(s)}
	_, field, err := lex.next()
	return err == nil && field.plausible() && field.expression()
}

func (ts pythonTokens) cut(sep string) (pythonTokens, pythonTokens) {
	if i := ts.index(sep); i >= 0 {
		return ts[:i], ts[i+1:]
	}
	return ts, nil
}

// 只确认常用表达式的语法结构。遇到无法确定的组合时，让 Python 解析整份脚本。
func (ts pythonTokens) expression() bool {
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
			case "lambda":
				if i != 1 {
					return false
				}
				if i < len(ts) && pythonWord(ts[i].text) {
					i++
				}
				if i >= len(ts) || ts[i].text != ":" {
					return false
				}
				i++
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

func (ts pythonTokens) arguments(kind string) bool {
	if len(ts) == 0 {
		return kind != "slice" && kind != ""
	}
	if at := ts.index("for"); at >= 0 {
		target, rest := ts[at+1:].cut("in")
		iter, filter := rest.cut("if")
		if kind == "" || kind == "slice" || kind == "class" || !target.targets() {
			return false
		}
		if iter.index("lambda") >= 0 || !iter.expression() {
			return false
		}
		if filter != nil && (filter.index("lambda") >= 0 || filter.index("if") >= 0 || !filter.expression()) {
			return false
		}
		ts = ts[:at]
		if len(ts) == 0 || ts.index(",") >= 0 || ts.index("=") >= 0 || ts[0].text == "**" || ts[0].text == "*" {
			return false
		}
	}
	var keyword, unpacked, dictionary, set bool
	for len(ts) > 0 {
		var item pythonTokens
		item, ts = ts.cut(",")
		if len(item) == 0 {
			return false
		}
		switch kind {
		case "slice":
			for parts := 1; ; parts++ {
				part, rest := item.cut(":")
				if parts > 3 || len(part) > 0 && !part.expression() {
					return false
				}
				if rest == nil {
					break
				}
				item = rest
			}
			continue
		case "call", "class":
			if item[0].text == "**" {
				unpacked = true
				item = item[1:]
			} else if item[0].text == "*" && !unpacked {
				item = item[1:]
			} else if len(item) > 1 && pythonWord(item[0].text) && item[1].text == "=" {
				keyword = true
				item = item[2:]
			} else if keyword || unpacked {
				return false
			}
		case "{":
			if item[0].text == "**" {
				dictionary = true
				item = item[1:]
				for i := 0; i < len(item); i += item[i].span {
					switch item[i].text {
					case "<", ">", "==", "!=", "<=", ">=", "in", "is", "not", "and", "or", "lambda", "if":
						return false
					}
				}
			} else if key, value := item.cut(":"); value != nil {
				if !key.expression() {
					return false
				}
				dictionary = true
				item = value
			} else {
				set = true
			}
		}
		if dictionary && set || !item.expression() {
			return false
		}
	}
	return true
}

func (ts pythonTokens) targets() bool {
	ts = ts.unwrap()
	if len(ts) == 0 {
		return false
	}
	for len(ts) > 0 {
		var target pythonTokens
		target, ts = ts.cut(",")
		if len(target) == 0 || !pythonWord(target[0].text) {
			return false
		}
		for i := 1; i < len(target); {
			switch target[i].text {
			case ".":
				if i+1 >= len(target) || !pythonWord(target[i+1].text) {
					return false
				}
				i += 2
			case "[":
				end := i + target[i].span
				if !target[i+1 : end-1].arguments("slice") {
					return false
				}
				i = end
			default:
				return false
			}
		}
	}
	return true
}

func (ts pythonTokens) parameters() bool {
	var optional, starred bool
	for len(ts) > 0 {
		var param pythonTokens
		param, ts = ts.cut(",")
		if len(param) == 0 {
			return false
		}
		prefix := param[0].text
		if prefix == "*" || prefix == "**" {
			if prefix == "*" && starred || prefix == "**" && len(ts) != 0 {
				return false
			}
			starred = true
			param = param[1:]
		}
		if len(param) == 0 || !pythonWord(param[0].text) {
			return false
		}
		annotation, value := param[1:].cut("=")
		if len(annotation) > 0 && (annotation[0].text != ":" || !annotation[1:].expression()) {
			return false
		}
		if value != nil {
			if prefix == "*" || prefix == "**" || !value.expression() {
				return false
			}
			optional = true
		} else if optional && !starred {
			return false
		}
	}
	return true
}

func (p *pythonInspector) statement(parent string, line pythonTokens) (string, pythonTokens, error) {
	async := line[0].text == "async"
	if async {
		line = line[1:]
		if len(line) == 0 || line[0].text != "def" && line[0].text != "for" && line[0].text != "with" {
			return "", nil, errPythonInspect
		}
	}
	kind := line[0].text
	switch kind {
	case "class", "def", "if", "elif", "else", "try", "except", "finally", "for", "while", "with":
	case "match", "case":
		if line.index(":") >= 0 {
			return "", nil, errPythonInspect
		}
		return parent, line, nil
	default:
		return parent, line, nil
	}
	colon := line.index(":")
	if colon < 1 {
		return "", nil, pythonSyntax("代码块缺少冒号")
	}
	if parent == "searchContent" {
		p.searchStatements++
		p.Search = true
	}
	role := ""
	switch kind {
	case "class", "def":
		if colon < 2 || pythonIdentifierLength(line[1].text) != len(line[1].text) {
			return "", nil, pythonSyntax("定义名称无效")
		}
		name := line[1].text
		if !pythonWord(name) || strings.IndexFunc(name, func(r rune) bool { return r > 127 }) >= 0 {
			return "", nil, errPythonInspect
		}
		end := 2
		if line[end].text == "(" {
			end += line[end].span
			if kind == "def" && !line[3:end-1].parameters() {
				return "", nil, errPythonInspect
			}
		} else if kind == "def" {
			return "", nil, errPythonInspect
		}
		if kind == "class" && end > 2 && !line[3:end-1].arguments("class") {
			return "", nil, errPythonInspect
		}
		if end != colon && !(kind == "def" && line[end].text == "->" && line[end+1:colon].expression()) {
			return "", nil, errPythonInspect
		}
		if kind == "class" && name == "Spider" && parent == "module" && !p.found {
			p.found = true
			role = "Spider"
		}
		if kind == "def" && !async && parent == "Spider" {
			p.methods[name] = true
			switch name {
			case "getName":
				p.Name, role = "", name
			case "searchContent":
				p.Search, p.searchStatements, role = false, 0, name
			}
		}
	case "else", "try", "finally":
		if colon != 1 {
			return "", nil, errPythonInspect
		}
	case "except":
		if colon > 1 {
			exception, alias := line[1:colon].cut("as")
			if !exception.expression() || alias != nil && (len(alias) != 1 || !pythonWord(alias[0].text)) {
				return "", nil, errPythonInspect
			}
		}
	case "for":
		targets, iterable := line[1:colon].cut("in")
		if !targets.targets() || !iterable.arguments("") {
			return "", nil, errPythonInspect
		}
	case "with":
		resource, alias := line[1:colon].cut("as")
		if !resource.expression() || alias != nil && (alias.index(",") >= 0 || !alias.targets()) {
			return "", nil, errPythonInspect
		}
	default:
		if !line[1:colon].expression() {
			return "", nil, errPythonInspect
		}
	}
	return role, line[colon+1:], nil
}

func (ts pythonTokens) simple() bool {
	switch ts[0].text {
	case "pass", "continue", "break":
		return len(ts) == 1
	case "return":
		return len(ts) == 1 || ts[1:].arguments("")
	case "raise":
		return len(ts) == 1 || ts[1:].expression()
	case "import", "from":
		names := ts[1:]
		if ts[0].text == "from" {
			var source pythonTokens
			source, names = names.cut("import")
			if !source.dottedName() {
				return false
			}
			if len(names) == 1 && names[0].text == "*" {
				return true
			}
		}
		for len(names) > 0 {
			name, rest := names.cut(",")
			path, alias := name.cut("as")
			if !path.dottedName() || ts[0].text == "from" && len(path) != 1 || alias != nil && (len(alias) != 1 || !pythonWord(alias[0].text)) {
				return false
			}
			if rest == nil {
				return true
			}
			names = rest
		}
		return false
	}
	for i := 0; i < len(ts); i += ts[i].span {
		if pythonAssignment(ts[i].text) {
			return ts[:i].targets() && (ts[i].text == "=" || ts[:i].unwrap().index(",") < 0) && ts[i+1:].arguments("")
		}
	}
	return ts.arguments("")
}

func (ts pythonTokens) dottedName() bool {
	if len(ts)%2 == 0 {
		return false
	}
	for i, t := range ts {
		if i%2 == 0 && !pythonWord(t.text) || i%2 == 1 && t.text != "." {
			return false
		}
	}
	return true
}

func (p *pythonInspector) simpleStatements(role string, line pythonTokens) error {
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
		if !statement.simple() {
			return errPythonInspect
		}
		first := statement[0].text
		switch role {
		case "getName":
			if first == "return" {
				value := statement[1:].unwrap()
				if value.index("lambda") >= 0 || value.index(":=") >= 0 {
					return errPythonInspect
				}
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
	if ts.index("lambda") >= 0 || ts.index(":=") >= 0 {
		return false, errPythonInspect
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
	if fields.index("lambda") >= 0 {
		return false, errPythonInspect
	}
	for len(fields) > 0 {
		end := fields.index(",")
		if end < 0 {
			end = len(fields)
		}
		field := fields[:end]
		fields = fields[min(end+1, len(fields)):]
		colon := field.index(":")
		if colon < 0 {
			continue
		}
		if colon == 0 || colon == len(field)-1 {
			return false, errPythonInspect
		}
		key := field[:colon].unwrap()
		if pythonLiteral(key) == "str" && pythonJoinedString(key) == "list" {
			value := field[colon+1:].unwrap()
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
	if err != nil {
		return pythonPreview{}, err
	}
	file.Close()
	preview, err := inspectPython(script)
	if err == errPythonInspect {
		err = d.callPython(ctx, nil, script, "inspect", nil, &preview)
	}
	if ctx.Err() != nil {
		return pythonPreview{}, ctx.Err()
	}
	return preview, err
}
