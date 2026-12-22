package core

import (
	"errors"
	"fmt"
	"regexp"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"
)

var errPythonInspect = errors.New("需要 Python 语法检查")

var pythonNumber = regexp.MustCompile(`^(?:0[xX](?:_?[0-9a-fA-F])+|0[oO](?:_?[0-7])+|0[bB](?:_?[01])+|(?:[0-9](?:_?[0-9])*(?:\.(?:[0-9](?:_?[0-9])*)?)?|\.[0-9](?:_?[0-9])*)(?:[eE][+-]?[0-9](?:_?[0-9])*)?[jJ]?)`)

func pythonSyntax(message string) error {
	return fmt.Errorf("Python 站源：SyntaxError: %s", message)
}

type pythonToken struct {
	text string
	// 左括号记录到配对右括号为止的词法单元总数，其他位置为 1。
	span int
}

type pythonTokens []pythonToken

func (ts pythonTokens) index(text string) int {
	for i := 0; i < len(ts); i += ts[i].span {
		if ts[i].text == text {
			return i
		}
	}
	return -1
}

func (ts pythonTokens) unwrap() pythonTokens {
	for len(ts) > 1 && ts[0].text == "(" && ts[0].span == len(ts) {
		ts = ts[1 : len(ts)-1]
	}
	return ts
}

type pythonLexer struct {
	rest       string
	line       pythonTokens
	brackets   []int
	indentChar byte
}

func pythonIdentifierLength(s string) int {
	for i := 0; i < len(s); {
		c := s[i]
		if c == '_' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || i > 0 && c >= '0' && c <= '9' {
			i++
		} else if c >= utf8.RuneSelf {
			r, n := utf8.DecodeRuneInString(s[i:])
			if !unicode.IsLetter(r) && (i == 0 || !unicode.IsDigit(r) && !unicode.IsMark(r)) {
				return i
			}
			i += n
		} else {
			return i
		}
	}
	return len(s)
}

func pythonQuote(c byte) bool { return c == '\'' || c == '"' }

func pythonOperatorLength(s string) int {
	if len(s) >= 2 {
		switch s[:2] {
		case "**", "//", "<<", ">>":
			if len(s) >= 3 && s[2] == '=' {
				return 3
			}
			return 2
		case "==", "!=", "<=", ">=", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "@=", "->", ":=":
			return 2
		}
	}
	return 1
}

func pythonOpening(close byte) byte {
	return "([{"[strings.IndexByte(")]}", close)]
}

func pythonStringEnd(s string, prefix int) (int, error) {
	flags := strings.ToLower(s[:prefix])
	switch flags {
	case "", "r", "u", "b", "br", "rb", "f", "fr", "rf":
	default:
		return 0, errPythonInspect
	}
	formatted := strings.Contains(flags, "f")
	raw := strings.Contains(flags, "r")
	binary := strings.Contains(flags, "b")
	quote := s[prefix : prefix+1]
	if len(s) >= prefix+3 && s[prefix+1] == quote[0] && s[prefix+2] == quote[0] {
		quote = s[prefix : prefix+3]
	}
	var brackets []byte
	fieldStart, formatStart := -1, -1
	for i := prefix + len(quote); i < len(s); i++ {
		c := s[i]
		if binary && c >= utf8.RuneSelf {
			return 0, errPythonInspect
		}
		if fieldStart >= 0 {
			switch {
			case c == quote[0] || c == '#' || c == '\\' || c == '\n':
				return 0, errPythonInspect
			case pythonQuote(c):
				n, err := pythonStringEnd(s[i:], 0)
				if err != nil {
					return 0, errPythonInspect
				}
				i += n - 1
			case c == ':' && len(brackets) == 0 && formatStart < 0:
				formatStart = i
			case c == '}' && len(brackets) == 0:
				end := i
				if formatStart >= 0 {
					end = formatStart
				}
				if !pythonFormatField(s[fieldStart:end]) {
					return 0, errPythonInspect
				}
				fieldStart, formatStart = -1, -1
			case c == '(' || c == '[' || c == '{':
				if formatStart >= 0 {
					return 0, errPythonInspect
				}
				brackets = append(brackets, c)
			case c == ')' || c == ']' || c == '}':
				if len(brackets) == 0 || brackets[len(brackets)-1] != pythonOpening(c) {
					return 0, errPythonInspect
				}
				brackets = brackets[:len(brackets)-1]
			}
			continue
		}
		if formatted && (c == '{' || c == '}') {
			if i+1 < len(s) && s[i+1] == c {
				i++
			} else if c == '{' {
				fieldStart = i + 1
			} else {
				return 0, errPythonInspect
			}
			continue
		}
		if c == quote[0] && strings.HasPrefix(s[i:], quote) {
			return i + len(quote), nil
		}
		if c == '\n' && len(quote) == 1 {
			if formatted {
				return 0, errPythonInspect
			}
			break
		}
		if c == '\\' && i+1 < len(s) {
			i++
			// 格式化字符串中的反斜杠不能转义花括号，交给 Python 判断。
			if formatted && (s[i] == '{' || s[i] == '}') {
				return 0, errPythonInspect
			}
			if raw {
				continue
			}
			if s[i] == 'x' || !binary && strings.ContainsRune("uUN", rune(s[i])) {
				_, n, err := pythonEscape(s[i:])
				if err != nil {
					return 0, err
				}
				i += n - 1
			}
		}
	}
	if formatted {
		return 0, errPythonInspect
	}
	return 0, pythonSyntax("字符串未闭合")
}

func pythonEscape(s string) (rune, int, error) {
	if s[0] == 'N' {
		return 0, 0, errPythonInspect
	}
	if s[0] >= '0' && s[0] <= '7' {
		n := 1
		for n < min(3, len(s)) && s[n] >= '0' && s[n] <= '7' {
			n++
		}
		v, _ := strconv.ParseUint(s[:n], 8, 16)
		return rune(v), n, nil
	}
	n := 3
	switch s[0] {
	case 'u':
		n = 5
	case 'U':
		n = 9
	}
	if len(s) < n {
		return 0, 0, pythonSyntax("字符串转义不完整")
	}
	v, err := strconv.ParseUint(s[1:n], 16, 32)
	if err != nil || v > utf8.MaxRune {
		return 0, 0, pythonSyntax("字符串转义无效")
	}
	if !utf8.ValidRune(rune(v)) {
		return 0, 0, errPythonInspect
	}
	return rune(v), n, nil
}

func pythonStringValue(s string) string {
	i := strings.IndexAny(s, `"'`)
	raw := i > 0 && (s[0] == 'r' || s[0] == 'R')
	s = s[i:]
	if len(s) >= 6 && s[1] == s[0] && s[2] == s[0] {
		s = s[3 : len(s)-3]
	} else {
		s = s[1 : len(s)-1]
	}
	if raw || !strings.Contains(s, `\`) {
		return s
	}
	var out strings.Builder
	for i := 0; i < len(s); i++ {
		if s[i] != '\\' {
			out.WriteByte(s[i])
			continue
		}
		i++
		if s[i] == '\n' {
			continue
		}
		if index := strings.IndexByte(`\"'abfnrtv`, s[i]); index >= 0 {
			out.WriteByte("\\\"'\a\b\f\n\r\t\v"[index])
		} else if strings.ContainsRune("01234567xuU", rune(s[i])) {
			value, n, _ := pythonEscape(s[i:])
			out.WriteRune(value)
			i += n - 1
		} else {
			out.WriteByte('\\')
			out.WriteByte(s[i])
		}
	}
	return out.String()
}

func (lex *pythonLexer) next() (int, pythonTokens, error) {
	lex.line = lex.line[:0]
	indent := 0
	continued := false
	var whitespace byte
	for len(lex.rest) > 0 {
		s := lex.rest
		lex.rest = s[1:]
		c := s[0]
		switch c {
		case ' ', '\t', '\f':
			if len(lex.line) == 0 && !continued {
				whitespace |= c
				switch c {
				case ' ':
					indent++
				case '\t':
					indent += 8 - indent%8
				case '\f':
					indent, whitespace = 0, 0
				}
			}
			continue
		case '#':
			i := strings.IndexByte(s, '\n')
			if i < 0 {
				lex.rest = ""
			} else {
				lex.rest = s[i:]
			}
			continue
		case '\n':
			if len(lex.brackets) != 0 {
				continue
			}
			if len(lex.line) > 0 {
				return indent, lex.line, nil
			}
			indent, continued, whitespace = 0, false, 0
			continue
		case '\\':
			if !strings.HasPrefix(lex.rest, "\n") || len(lex.rest) == 1 {
				return 0, nil, pythonSyntax("续行符无效")
			}
			continued = true
			lex.rest = lex.rest[1:]
			continue
		}
		if len(lex.line) == 0 && whitespace != 0 {
			lex.indentChar |= whitespace
			if lex.indentChar != ' ' && lex.indentChar != '\t' {
				return 0, nil, errPythonInspect
			}
		}
		n := 1
		switch c {
		case '(', '[', '{':
			if len(lex.brackets) >= 200 {
				return 0, nil, pythonSyntax("括号嵌套过深")
			}
			lex.brackets = append(lex.brackets, len(lex.line))
		case ')', ']', '}':
			if len(lex.brackets) == 0 {
				return 0, nil, pythonSyntax("括号不匹配")
			}
			open := lex.brackets[len(lex.brackets)-1]
			lex.brackets = lex.brackets[:len(lex.brackets)-1]
			if lex.line[open].text[0] != pythonOpening(c) {
				return 0, nil, pythonSyntax("括号不匹配")
			}
			lex.line[open].span = len(lex.line) - open + 1
		default:
			id := pythonIdentifierLength(s)
			switch {
			case id < len(s) && pythonQuote(s[id]):
				end, err := pythonStringEnd(s, id)
				if err != nil {
					return 0, nil, err
				}
				n = end
			case id > 0:
				n = id
			case strings.HasPrefix(s, "..."):
				n = 3
			case c >= '0' && c <= '9' || c == '.' && len(s) > 1 && s[1] >= '0' && s[1] <= '9':
				n = len(pythonNumber.FindString(s))
				if n < len(s) && pythonIdentifierLength(s[n:]) > 0 {
					return 0, nil, errPythonInspect
				}
				if c == '0' && n > 1 && !strings.ContainsAny(s[:n], "xXoObB.eEjJ") && strings.Trim(s[:n], "0_") != "" {
					return 0, nil, errPythonInspect
				}
			case !strings.ContainsRune("+-*/%@&|^~<>=!.,:;", rune(c)):
				return 0, nil, errPythonInspect
			default:
				n = pythonOperatorLength(s)
				if c == '!' && n == 1 {
					return 0, nil, errPythonInspect
				}
			}
		}
		lex.line = append(lex.line, pythonToken{text: s[:n], span: 1})
		lex.rest = s[n:]
	}
	if len(lex.brackets) != 0 {
		return 0, nil, pythonSyntax("括号未闭合")
	}
	return indent, lex.line, nil
}
